"""Replot the two sets of timings in parts 1 and 4."""

import argparse
import csv
from collections import defaultdict
from pathlib import Path
from statistics import median, quantiles

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import NullFormatter

HERE = Path(__file__).resolve().parent
LABELS = {
    "fixed": "F2PY, fixed",
    "free": "F2PY, free",
    "extension": "C extension",
    "cython": "Cython",
    "ctypes": "ctypes",
    "pointer": "ctypes, reuse",
}
SIZES = (1000, 5000, 10000, 25000, 50000, 75000, 100000)
PALETTES = {
    "": ("#ffffff", "#142c3d", "#466274", "#d5e1e5", "#00685d", "#bf4719"),
    "-dark": ("#11212e", "#eef7fb", "#b6ccd9", "#314957", "#72d9ce", "#ffac82"),
}


def read(path, expected):
    groups = defaultdict(dict)
    with path.open(encoding="ascii", newline="") as stream:
        reader = csv.DictReader(stream)
        for row in reader:
            key = row["case"], row["wrapper"], int(row["n"])
            trial = int(row["trial"])
            elapsed = int(row["elapsed_ns"])
            if elapsed <= 0 or trial in groups[key]:
                raise ValueError(f"{path}, line {reader.line_num}: {row}")
            groups[key][trial] = elapsed
    if set(groups) != expected:
        raise ValueError(f"{path}: check {set(groups) ^ expected}")
    for key, values in groups.items():
        if set(values) != set(range(-5, 25)):
            raise ValueError(f"{path}: missing or extra rounds for {key}")
    return {key: [v[t] for t in range(25)] for key, v in groups.items()}


def axes(ax, grid="x"):
    ax.set_axisbelow(True)
    ax.grid(axis=grid)
    ax.tick_params(axis="both", which="both", length=0, pad=7)
    for spine in ax.spines.values():
        spine.set_visible(False)


def strip(ax, y, values, color, label):
    # Stagger by trial, keeping the horizontal position of every measurement.
    q1, mid, q3 = quantiles(values, n=4, method="inclusive")
    ax.scatter(values, [y + (t - 12) / 42 for t in range(25)], s=21,
               color=color, alpha=0.54, linewidth=0)
    ax.plot([q1, q3], [y, y], color=color, lw=5, solid_capstyle="round")
    ax.plot(mid, y, "|", color=color, markersize=15, markeredgewidth=2.6)
    ax.text(1.025, y, label.format(mid), transform=ax.get_yaxis_transform(),
            ha="left", va="center", weight="bold", color=color)


def fibonacci(data, first, second):
    fig, panels = plt.subplots(2, figsize=(8.4, 7.9), height_ratios=[5, 6])
    fig.subplots_adjust(left=0.222, right=0.87, top=0.924, bottom=0.07, hspace=0.41)
    for ax, (case, title, factor, ticks) in zip(panels, [
        ("process", "One invocation of Python (ms)", 1e6, [0, 200, 400, 600, 800]),
        ("call", "One call in a loop of 100,000 (ns)", 1e5, [100, 200, 500, 1000, 2000, 4000]),
    ]):
        axes(ax)
        names = [k for k in LABELS if case == "call" or k != "pointer"]
        ax.set_title(title, loc="left", pad=14)
        ax.set_yticks(range(len(names)), [LABELS[k] for k in names])
        ax.set_ylim(len(names) - 0.45, -0.55)
        if case == "call":
            ax.set_xscale("log")
            ax.xaxis.set_minor_formatter(NullFormatter())
        ax.set_xticks(ticks, [str(t) for t in ticks])
        extent = []
        for y, key in enumerate(names):
            n = 1 if case == "process" else 100000
            values = [x / factor for x in data[case, key, n]]
            extent.extend(values)
            color = second if key in ("ctypes", "pointer") else first
            strip(ax, y, values, color, "{:,.0f}")
        ax.set_xlim(min(ticks[0], min(extent) * 0.92), max(ticks[-1], max(extent) * 1.04))
    return fig


def points(data, first, second):
    fig, (ax, diff) = plt.subplots(2, figsize=(8.4, 7.9), height_ratios=[3, 1])
    fig.subplots_adjust(left=0.164, right=0.94, top=0.918, bottom=0.067, hspace=0.71)
    axes(ax, "both")
    ax.set_title("Time in the for loop (ms)", loc="left", pad=14)
    ax.set_xlabel("Calls to unitstep (thousands)", labelpad=8)
    ax.set_xticks([0, 10, 25, 50, 75, 100])
    ax.set_xlim(-2, 102)
    diff.set_position([0.164, 0.07, 0.67, 0.17])
    axes(diff)
    diff.set_title("List comprehension minus loop at 100,000 calls (ms)", loc="left", pad=14)
    diff.set_yticks([0, 1], ["fakecart", "pycart"])
    diff.set_ylim(1.48, -0.52)
    diff.axvline(0, lw=1.3, color=plt.rcParams["text.color"])
    for i, (name, marker, color) in enumerate([("fakecart", "o", first), ("pycart", "s", second)]):
        x = [n / 1000 for n in SIZES]
        runs = [[v / 1e6 for v in data["loop", name, n]] for n in SIZES]
        for size, times in zip(x, runs):
            ax.scatter([size] * len(times), times, s=23, marker=marker, color=color,
                       linewidth=0, alpha=0.45)
        ax.plot(x, [median(times) for times in runs], lw=2.2, color=color,
                marker=marker, markersize=5.5, label=name)
        extra = [(a - b) / 1e6 for a, b in zip(data["list", name, 100000],
                                                data["loop", name, 100000])]
        strip(diff, i, extra, color, "{:+.2f}")
    ax.set_ylim(bottom=0)
    ax.legend(frameon=False, loc="upper left")
    return fig


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=HERE / "measurements")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    fib = read(args.input / "fibonacci.csv", {
        (case, key, n) for case, n in (("process", 1), ("call", 100000))
        for key in LABELS if case == "call" or key != "pointer"
    })
    cart = read(args.input / "points.csv", {
        (case, key, n) for case in ("loop", "list")
        for key in ("fakecart", "pycart") for n in SIZES
    })
    args.output.mkdir(exist_ok=True, parents=True)
    for suffix, (bg, ink, muted, grid, first, second) in PALETTES.items():
        with plt.rc_context({
            "axes.facecolor": bg, "figure.facecolor": bg, "grid.color": grid,
            "axes.labelcolor": muted, "text.color": ink, "axes.titleweight": "bold",
            "font.size": 12, "axes.titlesize": 14, "xtick.color": muted, "ytick.color": ink,
        }):
            for plot, series in ((fibonacci, fib), (points, cart)):
                fig = plot(series, first, second)
                fig.savefig(args.output / f"f2py-{plot.__name__}-times{suffix}.png", dpi=200)
                plt.close(fig)


if __name__ == "__main__":
    main()
