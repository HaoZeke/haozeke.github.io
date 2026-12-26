# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "ase==3.30.0", "chemparseplot[neb,plot]==1.20.0", "readcon==0.27.3",
#   "numpy==2.5.5", "matplotlib==3.11.2", "readcon-db", "readcon-ops",
#   "polars", "scipy", "pillow", "rgpycrumbs>=1.18.1,<2",
# ]
# [tool.uv.sources]
# readcon-ops = { git = "https://github.com/lode-org/readcon-ops", rev = "d05ab65b4f15b5fe0019cb684e060a3c3e60b948" }
# ///
"""Profiles, force history and sampling for Visual Diagnostics for NEB Paths."""

import argparse
import os
from pathlib import Path

os.environ.setdefault("MPLBACKEND", "Agg")

import matplotlib.pyplot as plt
import numpy as np
from chemparseplot.parse.eon.neb_history import native_rmsd, read_neb_history
from chemparseplot.plot.theme import save_web_pair
from scipy.interpolate import CubicHermiteSpline, PchipInterpolator

from figures import axes_style, colors, tag

SYSTEMS = {
    "system_100": "Cycloaddition",
    "11_grignard": "Grignard addition",
    "bicyclobutane_05": "Bicyclobutane opening",
}
ABSCISSA = {
    "path": r"Distance along the path,  $\ell$ ($\mathrm{\AA}$)",
    "index": "Image number",
    "rmsd": r"RMSD from the reactant,  $r$ ($\mathrm{\AA}$)",
}


def curve(band, mode, ends):
    """Interpolate in image order. Only dE/dl is available as a slope."""
    y = band.energy - band.energy[0]
    index = np.arange(len(y))
    t = np.linspace(0, index[-1], 1301)
    if mode == "path":
        x = band.distance
        fit = CubicHermiteSpline(x, y, -band.parallel_force)
        np.testing.assert_allclose(fit(x, 1), -band.parallel_force, atol=1e-10)
        t = np.linspace(x[0], x[-1], len(t))
        return x, y, t, fit(t)
    x = index if mode == "index" else native_rmsd(band.atoms, ends)[0]
    return x, y, PchipInterpolator(index, x)(t), PchipInterpolator(index, y)(t)


def profile(theme, bands, mode):
    teal, orange, violet, grid, gray = colors(theme)
    fig, ax = plt.subplots(figsize=(7.3, 4.3), layout="constrained")
    axes_style(ax, grid)
    ends = (bands[-1].atoms[0], bands[-1].atoms[-1])
    for band, color, line in zip(
        (bands[0], bands[8], bands[-1]), (gray, violet, teal), (":", "--", "-"), strict=True
    ):
        x, y, u, v = curve(band, mode, ends)
        ax.plot(u, v, line, color=color, lw=2.1, label=f"Step {band.band}")
    peak = int(y.argmax())
    ax.scatter(x, y, s=30, color=teal, ec=theme.facecolor, zorder=4)
    ax.scatter(x[peak], y[peak], marker="D", s=72, color=orange, ec=theme.facecolor, zorder=5)
    tag(ax, x[peak], y[peak], f"Image {peak}", orange, (27, 13), "left")
    ax.set(xlabel=ABSCISSA[mode], ylabel="Energy relative to R (eV)", ylim=(-.48, 1.74))
    ax.legend(frameon=False, ncols=3, loc="lower left", bbox_to_anchor=(-.01, 1.01))
    return fig


def evolution(theme, steps, barriers, forces):
    teal, orange, _, grid, gray = colors(theme)
    fig, panels = plt.subplots(2, 1, figsize=(7.3, 5.3), layout="constrained", sharex=True)
    for ax, row, c, unit in zip(
        panels,
        (barriers, forces.max(axis=1)),
        (teal, orange),
        ("Barrier (eV)", r"Max $|F_\parallel|$ (eV/$\mathrm{\AA}$)"),
        strict=True,
    ):
        axes_style(ax, grid)
        ax.axvline(8, ls="--", lw=1.2, color=gray)
        ax.plot(steps, row, marker="o", ms=4.7, lw=1.8, color=c)
        ax.set_ylabel(unit)
        ax.margins(x=.03, y=.15)
    panels[-1].set(xlabel="NEB step", xticks=steps[::4])
    return fig


def heatmap(theme, steps, forces, peak):
    _, _, _, grid, _ = colors(theme)
    fig, ax = plt.subplots(figsize=(7.3, 4.4), layout="constrained")
    axes_style(ax, grid)
    ax.grid(False)
    im = ax.imshow(forces, aspect="auto", interpolation="nearest", origin="lower",
                   cmap="magma", vmin=0)
    ax.axvline(peak, color="white", ls="--", lw=1.3)
    ax.set(xticks=np.arange(0, forces.shape[1], 2), yticks=steps[::4],
           xlabel="Image number", ylabel="NEB step")
    fig.colorbar(im, ax=ax, label=r"$|F_\parallel|$ (eV/$\mathrm{\AA}$)", pad=.03)
    return fig


def spacing(theme, histories):
    teal, orange, violet, grid, _ = colors(theme)
    fig, ax = plt.subplots(figsize=(7.3, 4.5), layout="constrained")
    axes_style(ax, grid)
    for (key, title), c, marker in zip(SYSTEMS.items(), (teal, orange, violet), "oDs", strict=True):
        delta = np.diff(histories[key][-1].distance)
        ax.plot(np.arange(len(delta)), delta, marker=marker, ms=5.1, lw=1.7,
                label=title, color=c)
    ax.set(xlabel=r"First image of the pair,  $i$",
           ylabel=r"$\ell_{i+1}-\ell_i$ ($\mathrm{\AA}$)", ylim=(0, None))
    ax.set_xticks(np.arange(0, max(len(b[-1].distance) - 1 for b in histories.values()), 2))
    ax.legend(loc="upper right", frameon=False)
    return fig


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("histories", type=Path, help="Output directory of methodsx.py")
    parser.add_argument("--out", type=Path, default=Path("build"))
    args = parser.parse_args()
    histories = {key: read_neb_history(args.histories / key / "readcon.db") for key in SYSTEMS}
    bands = histories["system_100"]
    steps = np.array([b.band for b in bands])
    np.testing.assert_array_equal(steps, np.arange(29))
    barriers = np.array([b.energy.max() - b.energy[0] for b in bands])
    forces = np.abs(np.stack([b.parallel_force for b in bands]))
    peak = int(bands[-1].energy.argmax())
    for i in (0, 8, 28):
        print(i, barriers[i], forces[i].max(), forces[i].argmax())
    print("Images from step 8:", np.unique(forces[8:].argmax(axis=1)))
    print("Minimum of the maxima:", forces[8:].max(axis=1).min())
    for key, history in histories.items():
        print(key, np.diff(history[-1].distance))

    def pair(name, draw, *values):
        save_web_pair(lambda theme: draw(theme, *values), args.out / name, dpi=184)

    for mode in ABSCISSA:
        pair(f"band-{mode}", profile, bands, mode)
    pair("band-steps", evolution, steps, barriers, forces)
    pair("band-forces", heatmap, steps, forces, peak)
    pair("band-spacing", spacing, histories)


if __name__ == "__main__":
    main()
