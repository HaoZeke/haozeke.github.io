"""Extract and run named examples in Bridging Fortran & Python (parts 1–10, 12)."""

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


def listings(source):
    blocks = {}
    pattern = re.compile(
        r"^#\+name: ([a-z-]+)\n(?:#\+\w+:[^\n]*\n)*"
        r"#\+begin_src [^\n]+\n(.*?)^#\+end_src",
        re.I | re.M | re.S,
    )
    for name in ("all-posts.org", "f2py-inheritance-operators.org"):
        text = (source / name).read_text(encoding="utf-8")
        for key, code in pattern.findall(text):
            blocks.setdefault(key, []).append(code)

    def get(*names):
        def one(name):
            matches = blocks.get(name, [])
            if len(matches) != 1:
                raise ValueError(f"Expected one listing called {name}, got {len(matches)}")
            return matches[0]

        return "\n".join(one(name) for name in names)

    return get


class Example:
    def __init__(self, root, name, files):
        self.path = root / name
        self.path.mkdir()
        for filename, code in files.items():
            (self.path / filename).write_text(code, encoding="utf-8")

    def run(self, *argv, contains=(), expected_lines=None):
        print(self.path.name, *argv, flush=True)
        result = subprocess.run(argv, cwd=self.path, stdout=subprocess.PIPE, text=True)
        print(result.stdout, flush=True)
        result.check_returncode()
        for line in contains:
            if line not in result.stdout:
                raise AssertionError(f"{argv[0]} did not print {line!r}")
        if expected_lines is not None and result.stdout.splitlines() != expected_lines:
            raise AssertionError(f"{argv[0]} printed {result.stdout!r}, expected {expected_lines!r}")
        return result.stdout

    def meson(self):
        self.run("meson", "setup", "build")
        jobs = os.environ.get("SLURM_CPUS_PER_TASK", "2")
        self.run("meson", "compile", "-C", "build", "-j", jobs)

    def fortranobject(self):
        from numpy.f2py import get_include

        for filename in ("fortranobject.c", "fortranobject.h"):
            shutil.copyfile(Path(get_include()) / filename, self.path / filename)

    def derived_type(self, filename):
        import numpy.f2py

        tests = Path(numpy.f2py.__file__).parent / "tests/src/derived_types"
        shutil.copyfile(tests / filename, self.path / filename)

    def f2py(self, source, name, *flags):
        self.run(sys.executable, "-m", "numpy.f2py", "-c", source,
                 "-m", name, "--backend", "meson", *flags)

    def session(self, code):
        (self.path / "session.txt").write_text(code, encoding="utf-8")
        self.run(sys.executable, "-m", "doctest", "session.txt")

    def python(self, code):
        test = self.path / "check.py"
        test.write_text('import sys\nsys.path.insert(0, "build")\n' + code, encoding="utf-8")
        self.run(sys.executable, test.name)


def fibonacci(root, get):
    expected = [0, 1, 1, 2, 3, 5, 8]
    for form, ext in (("fixed", "f"), ("free", "f90")):
        f = Example(root, form, {
            f"fib1.{ext}": get(f"fib-{form}-source"),
            f"main.{ext}": get(f"fib-{form}-test"),
        })
        f.run("gfortran", f"fib1.{ext}", f"main.{ext}", "-o", "fib")
        assert list(map(float, f.run("./fib").split())) == expected

    f = Example(root, "f2py", {
        "fib1.f": get("fib-fixed-source"),
        "meson.build": get("fib-meson"),
    })
    f.run(sys.executable, "-m", "numpy.f2py", "--lower", "-m", "fib", "fib1.f")
    f.fortranobject()
    f.meson()
    f.python("""import fib
import numpy as np
a = np.zeros(7)
fib.fib(a)
np.testing.assert_array_equal(a, [0, 1, 1, 2, 3, 5, 8])
""")

    c = Example(root, "ctypes", {
        "fib1.f90": get("fib-bind-source"),
        "fibby.c": get("fib-c-test"),
    })
    c.run("gfortran", "-fPIC", "-shared", "fib1.f90", "-o", "libfib.so")
    c.run("gcc", "fibby.c", "-L.", "-lfib", "-Wl,-rpath,$ORIGIN", "-o", "fib")
    assert list(map(float, c.run("./fib").splitlines()[-1].split())) == expected
    c.python(get("fib-ctypes") + f"np.testing.assert_array_equal(a, {expected})\n")

    for variant, filename in (("cython", "fibby.pyx"), ("extension", "fibbyhand.c")):
        ext = Example(root, variant, {
            "fib1.f90": get("fib-bind-source"),
            filename: get(f"fib-{variant}"),
            "meson.build": get(f"fib-{variant}-meson"),
        })
        ext.meson()
        ext.python("""import fibby
import numpy as np
for n in range(8):
    a = np.empty(n)
    np.testing.assert_array_equal(fibby.fib(a), [0, 1, 1, 2, 3, 5, 8][:n])
""")


def cartesian(root, get):
    for prefix, source in (("cart", "cart-source"), ("bind", "bind-fortran")):
        v = Example(root, prefix, {
            "vec.f90": get(source),
            "vecfc.h": get(prefix + "-header"),
            "vecfc.c": get(prefix + "-c"),
        })
        v.run("gcc", "-I.", "-c", "vecfc.c")
        v.run("gfortran", "vec.f90", "vecfc.o", "-o", "move")
        v.run("./move", contains=["4.000000 3.500000 7.200000"])

    method = Example(root, "type-bound", {
        "vec_typeb.f90": get("bind-method"),
        "vecfc.h": get("bind-header"),
        "vecfc.c": get("bind-c"),
    })
    method.run("gcc", "-std=c11", "-c", "vecfc.c")
    method.run("gfortran", "-c", "vec_typeb.f90")
    method.run("gfortran", "vec_typeb.o", "vecfc.o", "-o", "gf_vec")
    method.run("./gf_vec", expected_lines=[
        "3.000000 2.500000 6.200000",
        "4.000000 3.500000 7.200000",
    ])

    v = Example(root, "cartesian", {
        "vec.f90": get("cart-source"),
        "main.f90": get("cart-fortran"),
        "vecfc.h": get("cart-header"),
        "veccyf.pyx": get("cart-cython"),
        "eucli.c": get("cart-extension"),
        "meson.build": get("cart-meson", "cart-capi-meson"),
    })
    v.run("gfortran", "vec.f90", "main.f90", "-o", "cart")
    v.run("./cart", contains=["Modifying the derived type"])
    v.meson()
    v.python(get("cart-test") + """
import eucli
assert opoint == {'x': 5.3, 'y': 3.6, 'z': 7.4}
assert eucli.unitinc(point) == opoint
assert point == {'x': 4.3, 'y': 2.6, 'z': 6.4}
""" + get("cart-reordered") + """
for move in (veccyf.unitmv, eucli.unitinc):
    assert move(coords) == {'x': 4.3, 'y': 6.2, 'z': 3.6}
    assert coords == {'z': 2.6, 'x': 3.3, 'y': 5.2}
    assert move({'y': -1, 'z': -2, 'x': -3}) == {'x': -2, 'y': 0, 'z': -1}
for bad, error in (({'x': 0, 'z': 1}, KeyError), ({**coords, 'y': None}, TypeError)):
    try:
        eucli.unitinc(bad)
    except error:
        pass
    else:
        raise AssertionError(f"expected {error.__name__} for {bad}")
""")


def objects(root, get):
    cart = Example(root, "class", {
        "vec.f90": get("class-source"),
        "vecf.h": get("class-header"),
        "pyclassderived.c": get("class-c"),
        "meson.build": get("class-meson"),
    })
    cart.meson()
    cart.python("""from pycart import pycart
p = pycart(1, 2, 3)
p.unitstep()
assert (p.x, p.y, p.z) == (2, 3, 4)
print(p)
""")
    point = Example(root, "point", {
        "point.f90": get("point-source"),
        "ftest.f90": get("point-fortran"),
        "cwrappers.f90": get("point-wrapper"),
        "testc.c": get("point-c"),
        "point.h": get("point-header"),
        "pointcapsule.c": get("point-extension"),
        "meson.build": get("point-meson", "point-meson-c", "point-meson-python"),
    })
    point.meson()
    point.run("./build/ftest", contains=[
        "Point values updated correctly.", "Point destroyed successfully."
    ])
    point.run("./build/ctestf", contains=["x = 5.000000, y = 6.000000"])
    point.python(get("point-test") + "\ntest_point()\n")


# Pair each Meson target with the listings it consumes and the output it promises.
programs = {
    "data": ([
        ("data", "datavec_mod.f90", "datavec_wrappers.f90", "test_c.c"),
    ], {
        "ftest": ["Destroyed."],
        "ctest": ["Values: 1.0 2.0 3.0", "Values: 10.0 20.0", "After dealloc - Allocated: 0"],
    }),
    "view": ([
        ("view", "pointer_member_mod.f90", "dataview_wrappers.f90", "test_ptr.c"),
        ("label", "deferred_char_mod.f90", "nameditem_wrappers.f90", "test_char.c"),
    ], {
        "test_ptr": ["Values: 10.0 20.0 30.0 40.0 50.0", "After detach - Associated: 0"],
        "test_char": ["Label: hello", "Label: world!", "After dealloc - Allocated: 0"],
    }),
    "final": ([
        ("final", "finalizer_mod.f90", "tracked_wrappers.f90", "test_finalizer.c"),
        ("scale", "generic_tbp_mod.f90", "scaler_wrappers.f90", "test_generic.c"),
    ], {
        "test_finalizer": ["After destroying t1: 1", "After destroying t2: 2"],
        "test_generic": ["After scale_int(3): 30.0", "After scale_real(0.5): 15.0"],
    }),
    "pdt": ([
        ("pdt", "pdt_mod.f90", "realvec_wrappers.f90", "test_pdt.c"),
    ], {
        "test_pdt": ["k=8: x=1.0 length=42", "k=4: x=1.0"],
    }),
    "inherit": ([
        ("inherit", "inheritance_mod.f90", "particle_wrappers.f90", "test_inherit.c"),
        ("operator", "operator_mod.f90", "vec2_wrappers.f90", "test_operator.c"),
    ], {
        "test_inherit": ["Particle: mass=1.5 charge=-1", "ChargedParticle: mass=0.511 spin=0.5"],
        "test_operator": ["v1 + v2 = (4.0, 6.0)", "v1 == v2: 0", "v1 == v1: 1"],
    }),
    "dio": ([
        ("dio", "defined_io_mod.f90", "fpoint_wrappers.f90", "test_dio.c"),
    ], {
        "test_dio": ['str(p) = "point(  1.50,   2.50,   3.50)"'],
    }),
}


def wrappers(root, get):
    for project, (targets, tests) in programs.items():
        files = {"meson.build": get(f"{project}-meson")}
        if project == "data":
            files["test_wrappers.f90"] = get("data-fortran")
        for key, module, wrapper, test in targets:
            files[module] = get(f"{key}-source")
            files[wrapper] = get(f"{key}-wrapper")
            files[test] = get(f"{key}-c")
        example = Example(root, project, files)
        example.meson()
        for target, lines in tests.items():
            example.run(f"./build/{target}", contains=lines)


def fork(root, get):
    modules = {
        "data": "datavec", "matrix": "matrix_mod", "mixed": "mixedalloc_mod",
        "view": "ptrmod", "label": "charmod", "final": "fini", "scale": "factors",
    }
    checks = {
        "data": "assert d.values is None",
        "matrix": "assert mat.data.shape == (5, 5)",
        "mixed": """np.testing.assert_array_equal(mixed.vector, [1, 2, 3])
np.testing.assert_array_equal(mixed.matrix, [[10, 20], [30, 40]])
assert mixed.tag == 99""",
        "view": """import numpy as np
np.testing.assert_array_equal(a, [10, 20, 30, 40, 50])
assert v.view is None and d.label is None""",
        "final": "assert counter.get_finalize_count() == 1",
        "scale": "assert s.value == 15",
    }
    example = Example(root, "generated", {
        f"{key}.f90": get(f"{key}-source") for key in modules
    })
    for key, name in modules.items():
        example.f2py(f"{key}.f90", name)
    for key, test in checks.items():
        example.python(get(f"{key}-python") + "\n" + test + "\n")

    for key, name in (("dio", "defined_io"), ("any", "unlimited_poly")):
        example = Example(root, name, {})
        example.derived_type(f"{name}.f90")
        example.f2py(f"{name}.f90", name)
        example.session(get(f"{key}-session"))

    grid = Example(root, "grid_store", {
        "grid_store.f90": get("grid-source"),
        "check_grid.f90": get("grid-fortran"),
    })
    grid.f2py("grid_store.f90", "grid_store", "--f90flags=-fcoarray=single")
    grid.session(get("grid-session"))
    grid.run("gfortran", "-fcoarray=single", "grid_store.f90", "check_grid.f90", "-o", "single")
    grid.run("./single", contains=["image 1 of 1: 1.0 1.0 1.0"])
    # gfortran prints the full path when libcaf_shmem (GCC 16) exists, or the bare name.
    library = grid.run("gfortran", "-print-file-name=libcaf_shmem.a").strip()
    if not Path(library).is_absolute():
        print("skipping two-image coarray test: libcaf_shmem not found", flush=True)
        return
    grid.run("gfortran", "-fcoarray=lib", "grid_store.f90", "check_grid.f90",
             "-lcaf_shmem", "-o", "shared")
    grid.run("env", "GFORTRAN_NUM_IMAGES=2", "./shared",
             contains=["image 1 of 2: 2.0 2.0 2.0", "image 2 of 2: 2.0 2.0 2.0"])


groups = (fibonacci, cartesian, objects, wrappers, fork)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path,
                        default=Path(__file__).resolve().parents[2] / "content-org")
    parser.add_argument("--output", type=Path, required=True, help="New directory for the examples")
    parser.add_argument("--only", choices=[group.__name__ for group in groups])
    args = parser.parse_args()
    if not __debug__:
        parser.error("These examples require Python assertions")
    get = listings(args.source)
    root = args.output.resolve()
    root.mkdir(parents=True)
    for group in groups:
        if not args.only or args.only == group.__name__:
            group(root, get)
            print("Checked", group.__name__, flush=True)


if __name__ == "__main__":
    main()
