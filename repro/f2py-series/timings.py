"""Time the examples from parts 1 and 4 of Bridging Fortran & Python."""

import argparse
import csv
import hashlib
import math
import os
import platform
import subprocess
import sys
from collections import defaultdict
from importlib.metadata import version
from pathlib import Path
from statistics import median, quantiles
from time import perf_counter_ns
from timeit import Timer

from manual import Example, listings

WARMUP = 5
RUNS = 25
CALLS = 100_000
HERE = Path(__file__).resolve().parent


def order(cases, trial):
    """Rotate the first case and reverse the order within successive pairs."""
    start = 0 if len(cases) == 2 else trial // 2 % len(cases)
    row = cases[start:] + cases[:start]
    return row[::-1] if trial % 2 else row


def build_fib(root, get):
    # Import the two modules named fib and the two named fibby in separate processes.
    for form, suffix in (("fixed", "f"), ("free", "f90")):
        source = f"fib1.{suffix}"
        ex = Example(root, form, {source: get(f"fib-{form}-source")})
        ex.f2py(source, "fib")
    lib = Example(root, "ctypes", {"fib1.f90": get("fib-bind-source")})
    lib.run("gfortran", "-fPIC", "-shared", "fib1.f90", "-o", "libfib.so")
    for name, filename in (("cython", "fibby.pyx"), ("extension", "fibbyhand.c")):
        ex = Example(root, name, {
            "fib1.f90": get("fib-bind-source"),
            filename: get(f"fib-{name}"),
            "meson.build": get(f"fib-{name}-meson"),
        })
        ex.meson()


def fib_cases(root, get):
    # Use the declarations and the conversion of the ndarray in the post.
    ctypes, call = get("fib-ctypes").split("a = np.zeros(7)\n")
    call = call.removesuffix("print(a)\n").strip()
    if not call.startswith("fibby.c_fib("):
        raise ValueError(call)
    for name, imports, stmt, result in [
        ("fixed", "import fib", "fib.fib(a)", "a"),
        ("free", "import fib", "fib.fib1.fib(a)", "a"),
        ("ctypes", ctypes, call, "a"),
        ("cython", "import fibby", "b = fibby.fib(a)", "b"),
        ("extension", "import fibby", "b = fibby.fib(a)", "b"),
    ]:
        path = root / name
        if result == "b":
            path /= "build"
        setup = f"{imports}\nimport numpy as np\na = np.empty(7)\n"
        yield name, path, setup, stmt, result
    # Control for the conversion of the input on each call.
    yield ("pointer", root / "ctypes",
           ctypes + "a = np.empty(7)\np = a.ctypes.data_as(POINTER(c_double))\nn = c_int(a.size)\n",
           "fibby.c_fib(p, n)", "a")


def command(path, script):
    return subprocess.run(
        [sys.executable, "-c", script], cwd=path, stdout=subprocess.PIPE, check=True
    ).stdout


def fib_trials(root, get):
    cases = list(fib_cases(root, get))
    for trial in range(-WARMUP, RUNS):
        for i, (name, path, setup, stmt, result) in enumerate(order(cases, trial)):
            if name != "pointer":
                script = f"{setup}{stmt}\nprint({result})"
                start = perf_counter_ns()
                seq = command(path, script)
                elapsed = perf_counter_ns() - start
                if list(map(float, seq.strip().strip(b"[]").split())) != [0, 1, 1, 2, 3, 5, 8]:
                    raise AssertionError((name, seq))
                yield trial, i, "process", name, 1, elapsed

            # The child reports only the timed loop. Check a poisoned buffer on
            # both sides of the timer, including the last result of the loop.
            inner = f"""{setup}
from time import perf_counter_ns
expected = [0, 1, 1, 2, 3, 5, 8]
a.fill(np.nan)
{stmt}
np.testing.assert_array_equal({result}, expected)
a.fill(np.nan)
def measure(a):
    start = perf_counter_ns()
    for _ in range({CALLS}):
        {stmt}
    return perf_counter_ns() - start, {result}

elapsed, last = measure(a)
np.testing.assert_array_equal(last, expected)
print(elapsed)
"""
            yield trial, i, "call", name, CALLS, int(command(path, inner))


def points(root, get):
    cart = Example(root, "class", {
        "vec.f90": get("class-source"),
        "vecf.h": get("class-header"),
        "pyclassderived.c": get("class-c"),
        "meson.build": get("class-meson"),
    })
    cart.meson()
    (cart.path / "fakecart.py").write_text(get("fakecart"), encoding="utf-8")
    sys.path[:0] = [str(cart.path / "build"), str(cart.path)]
    from fakecart import fakecart
    from pycart import pycart

    cases = [("fakecart", fakecart), ("pycart", pycart)]
    sizes = (1000, 5000, 10000, 25000, 50000, 75000, CALLS)
    loops = [("list", "[p.unitstep() for _ in range(n)]"),
             ("loop", "for _ in range(n): p.unitstep()")]
    for trial in range(-WARMUP, RUNS):
        for kind, stmt in order(loops, trial):
            for n in order(sizes, trial):
                for i, (name, cls) in enumerate(order(cases, trial)):
                    p = cls(1, 10, 2)
                    timer = Timer(stmt, timer=perf_counter_ns, globals={"p": p, "n": n})
                    elapsed = timer.timeit(1)
                    xyz = p.x, p.y, p.z
                    if xyz != (1 + n, 10 + n, 2 + n):
                        raise AssertionError((name, n, xyz))
                    yield trial, i, kind, name, n, elapsed


def summary(rows):
    groups = defaultdict(dict)
    for trial, _, kind, name, n, elapsed in rows:
        if trial >= 0:
            groups[kind, n, name][trial] = elapsed
    for (kind, n, name), values in sorted(groups.items()):
        if set(values) != set(range(RUNS)):
            raise ValueError((kind, n, name))
        q1, mid, q3 = quantiles(values.values(), n=4, method="inclusive")
        print(f"{kind:8} {n:6} {name:10} {mid:10.0f} [{q1:.0f}, {q3:.0f}] ns")

    def compare(a, b):
        x, y = groups[a], groups[b]
        ratios = [x[t] / y[t] for t in range(RUNS)]
        wins = sum(r > 1 for r in ratios)
        losses = sum(r < 1 for r in ratios)
        n = wins + losses
        tail = sum(math.comb(n, k) for k in range(min(wins, losses) + 1))
        print(a, "/", b, median(ratios), wins, losses, "sign test", min(1, 2 * tail / 2**n))

    if ("call", CALLS, "ctypes") in groups:
        compare(("call", CALLS, "ctypes"), ("call", CALLS, "pointer"))
    else:
        for kind in ("list", "loop"):
            compare((kind, CALLS, "fakecart"), (kind, CALLS, "pycart"))
        for name in ("fakecart", "pycart"):
            compare(("list", CALLS, name), ("loop", CALLS, name))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("example", choices=["fibonacci", "points"])
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    root = args.output.resolve()
    root.mkdir(parents=True)
    print(platform.machine(), platform.python_implementation(), platform.python_version())
    for package in ("numpy", "Cython", "meson", "ninja", "packaging"):
        print(package, version(package))
    for compiler in ("gcc", "gfortran"):
        print(subprocess.check_output([compiler, "--version"], text=True).splitlines()[0])
    if hasattr(os, "sched_getaffinity"):
        print("Allowed CPUs", sorted(os.sched_getaffinity(0)))
    get = listings(HERE.parents[1] / "content-org")
    if args.example == "fibonacci":
        build_fib(root, get)
        rows = list(fib_trials(root, get))
    else:
        rows = list(points(root, get))
    for lib in sorted(root.rglob("*.so")):
        print(lib.relative_to(root), hashlib.sha256(lib.read_bytes()).hexdigest())
    summary(rows)
    with (root / "times.csv").open("x", encoding="ascii", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["trial", "order", "case", "wrapper", "n", "elapsed_ns"])
        writer.writerows(rows)


if __name__ == "__main__":
    main()
