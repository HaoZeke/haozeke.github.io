# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "ase==3.30.0", "chemparseplot[neb,plot]==1.20.0", "matplotlib==3.11.2",
#   "numpy==2.5.5", "readcon==0.27.3",
# ]
# ///
"""Two distances from a band of structures. All coordinates are in angstrom."""

import argparse
import csv
import hashlib
import io
import os
import tarfile
from pathlib import Path

os.environ.setdefault("MPLBACKEND", "Agg")

import matplotlib.pyplot as plt
import numpy as np
import readcon
from ase import Atoms
from ase.io import read
from chemparseplot.parse.eon.neb_history import native_rmsd
from chemparseplot.parse.projection import (
    compute_projection_basis,
    inverse_sd_to_ab,
    project_to_sd,
)
from chemparseplot.plot.theme import save_web_pair

ARCHIVE_SHA = "e03f7bd33e0769cf98ac84f083a2989d0308d851bd9801ea21bf610d63dfead7"
SADDLE_SHA = "74fd1c4ad5e3dcb96b09f3143d837fdda6cc333e5efdd63f45119cb349a093b5"
HERE = Path(__file__).resolve().parent


def coordinates(band):
    """Use the same atom correspondence for every pair of isolated structures."""
    r, p = native_rmsd(band, (band[0], band[-1]))
    basis = compute_projection_basis(r, p)
    s, d = project_to_sd(r, p, basis)
    length = r[-1]
    # Check the hand derivation against the general change of basis.
    np.testing.assert_allclose(r[0], 0, atol=1e-12)
    np.testing.assert_allclose(p[-1], 0, atol=1e-12)
    np.testing.assert_allclose(p[0], length, rtol=1e-12)
    np.testing.assert_allclose(s, (r - p + length) / np.sqrt(2), atol=1e-12)
    np.testing.assert_allclose(d, (r + p - length) / np.sqrt(2), atol=1e-12)
    np.testing.assert_allclose(inverse_sd_to_ab(s, d, basis), (r, p), atol=1e-12)
    if np.min(d) < -1e-12 or s.min() < -1e-12 or s.max() > basis.path_norm + 1e-12:
        raise ValueError("Check the atom order, alignment and endpoints")
    return r, p, s, d


def chain(left, right):
    """The three labels distinguish sites. The lengths are made up."""
    return Atoms("OCN", positions=[[-left, 0, 0], [0, 0, 0], [right, 0, 0]])


def example():
    u = np.linspace(0, 1, 41)
    fast = 1 + np.minimum(2 * u, 1)
    slow = 1 + np.maximum(2 * u - 1, 0)
    first = [chain(a, b) for a, b in zip(fast, slow, strict=True)]
    other = [chain(b, a) for a, b in zip(fast, slow, strict=True)]
    ab = coordinates(first)
    ba = coordinates(other)
    np.testing.assert_allclose(ab, ba, atol=1e-12)
    np.testing.assert_allclose(coordinates([chain(1 + t, 1 + t) for t in u])[3], 0, atol=1e-12)
    mid = len(u) // 2
    a, b = first[mid], other[mid]
    dist = native_rmsd([a], (b, chain(1.5, 1.5)))
    np.testing.assert_allclose(np.ravel(dist), [np.sqrt(2) / 3, np.sqrt(2) / 6])
    print("A and B (r,p,s,d):", np.array(ab)[:, mid])
    print("Direct RMSDs to B and to the straight interpolation:", np.ravel(dist))
    return ab


def colors(theme):
    if theme.name.endswith("dark"):
        return "#72d9ce", "#ffac82", "#b6a4ff", "#314957", "#acc0ce"
    return "#00685d", "#bf4719", "#663aac", "#d5e1e5", "#4c6474"


def axes_style(ax, grid):
    ax.spines[["right", "top"]].set_visible(False)
    ax.grid(color=grid, lw=0.7)
    ax.set_axisbelow(True)
    ax.tick_params(length=0, pad=7, labelsize=10)


def tag(ax, x, y, text, color, delta, ha="center"):
    ax.annotate(text, (x, y), xytext=delta, textcoords="offset points",
                ha=ha, va="center", color=color, weight="bold", fontsize=11)


def plane(theme, coords):
    """Draw the translation and rotation with equal data units."""
    r, p, s, d = coords
    length = r[-1]
    mid = len(r) // 2
    teal, orange, _, grid, gray = colors(theme)
    fig, (a, b) = plt.subplots(1, 2, figsize=(8.4, 4.55), layout="constrained")
    for ax in (a, b):
        axes_style(ax, grid)
        ax.set_aspect("equal")
    a.set(xlabel="From R,  r (Å)", ylabel="From P,  p (Å)",
          xlim=(-0.065, 1.02), ylim=(-0.065, 1.02),
          xticks=np.arange(0, 1.01, .25), yticks=np.arange(0, 1.01, .25))
    a.set_title("Two distances", loc="left", weight="bold", pad=11)
    a.fill([0, 1.02-length, 1.02, 1.02, length], [length, 1.02, 1.02, 1.02-length, 0],
           color=teal, alpha=.08, lw=0)
    a.plot([0, length], [length, 0], ls="--", color=gray, lw=1.4)
    a.plot([0, 1.02-length], [length, 1.02], [length, 1.02], [0, 1.02-length],
           color=gray, ls=":", lw=1.2)
    a.plot([length / 2, r[mid]], [length / 2, p[mid]], color=orange, lw=2.6)
    a.plot(r, p, color=teal, lw=2.5)
    a.scatter([0, length], [length, 0], color=teal, s=56, zorder=4)
    a.scatter(r[mid], p[mid], color=orange, s=56, zorder=4)
    tag(a, 0, length, "R", teal, (4, 14))
    tag(a, length, 0, "P", teal, (13, 5))
    tag(a, r[mid], p[mid], "A, B", orange, (15, 13))
    a.text(.15, .13, "r + p < L", ha="left", color=gray, fontsize=11)
    a.text(.71, .81, "r + p > L", ha="center", color=teal, fontsize=11)
    b.set(xlabel="Progress,  s (Å)", ylabel="Deviation,  d (Å)",
          xlim=(-.09, s[-1]+.09), ylim=(-.48, .86),
          xticks=[0, .3, .6, .9, 1.2], yticks=[-.3, 0, .3, .6])
    b.set_title("The same points, turned", loc="left", weight="bold", pad=11)
    b.fill_between([0, s[-1]], 0, .86, color=teal, alpha=.08, lw=0)
    b.plot([0, 0], [0, .86], [s[-1], s[-1]], [0, .86], ls=":", color=gray)
    b.plot([0, s[-1]], [0, 0], ls="--", color=gray, lw=1.4)
    b.plot([s[mid], s[mid]], [0, d[mid]], color=orange, lw=2.6)
    b.plot(s, d, color=teal, lw=2.5)
    b.scatter(s[[0, -1]], d[[0, -1]], color=teal, s=56, zorder=4)
    b.scatter(s[mid], d[mid], color=orange, s=56, zorder=4)
    tag(b, s[mid], d[mid], "A, B", orange, (0, 14))
    for i, label in [(0, "R"), (-1, "P")]:
        tag(b, s[i], d[i], label, teal, (0, -14))
    b.text(s[mid], .57, "d > 0", ha="center", color=teal, fontsize=11)
    b.text(s[mid], -.29, "d < 0", ha="center", color=gray, fontsize=11)
    return fig


def chains(theme):
    teal, orange, violet, _, gray = colors(theme)
    fig, ax = plt.subplots(figsize=(7, 4.15), layout="constrained")
    ax.axis("off")
    ax.set(xlim=(-3.3, 2.75), ylim=(-.69, 3.74))
    for y, name, left, right in [(3, "R", 1, 1), (2, "A", 2, 1),
                                 (1, "B", 1, 2), (0, "P", 2, 2)]:
        ax.text(-3.05, y, name, fontsize=15, weight="bold", va="center")
        ax.plot([-left, right], [y, y], color=gray, lw=2.5, zorder=1)
        for x, label, ink in [(-left, "O", orange), (0, "C", teal), (right, "N", violet)]:
            ax.scatter(x, y, s=600, c=ink, zorder=2)
            ax.text(x, y, label, va="center", ha="center", weight="bold",
                    color=theme.facecolor, fontsize=12)
        for x in [-left, right]:
            ax.text(x / 2, y, f"{abs(x)} Å", va="center", ha="center",
                    color=theme.textcolor, bbox=dict(fc=theme.facecolor, ec="none", pad=3))
    return fig

def signed_offset(theme):
    """Compare the RMSD to the straight interpolation with the height on the plot."""
    teal, orange, violet, grid, gray = colors(theme)
    a = np.linspace(1, 2, 101)
    sites = [chain(x, 3 - x) for x in a]
    mid = chain(1.5, 1.5)
    length = np.sqrt(2 / 3)
    h = (2 * a - 3) / np.sqrt(18)
    r, p = native_rmsd(sites, (chain(1, 1), chain(2, 2)))
    offset = native_rmsd(sites, (mid, mid))[0]
    np.testing.assert_allclose(offset, np.abs(h), atol=1e-12)
    np.testing.assert_allclose(p, r, atol=1e-12)
    np.testing.assert_allclose(r**2, (length / 2)**2 + h**2, atol=1e-12)
    d = (r + p - length) / np.sqrt(2)
    print("a, b, h, d at fixed progress:")
    print(np.column_stack((a, 3 - a, h, d))[::25])
    fig, ax = plt.subplots(figsize=(7.1, 4.2), layout="constrained")
    axes_style(ax, grid)
    ax.set(xlim=(-.262, .262), ylim=(-.012, .275),
           xlabel="Signed displacement from equal lengths,  h (Å)",
           ylabel="Distance (Å)", xticks=[-.2, -.1, 0, .1, .2])
    ax.axvline(0, color=gray, lw=1, ls=":")
    ax.plot(h, offset, color=teal, lw=2.4)
    ax.plot(h, d, color=orange, lw=2.6)
    ax.scatter(h[[0, -1]], offset[[0, -1]], s=54, color=teal, zorder=5)
    ax.scatter(h[[0, -1]], d[[0, -1]], s=54, color=orange, zorder=5)
    ax.scatter(0, 0, color=violet, s=40, zorder=6)
    for i, label in ((0, "B"), (-1, "A")):
        tag(ax, h[i], offset[i], label, teal, (0, 12))
    ax.text(0, .201, "RMSD to the midpoint", color=teal, weight="bold",
            ha="center", va="center", fontsize=11)
    ax.text(0, .177, "0.2357 Å at A and B", color=teal, ha="center", va="center")
    ax.annotate("Height on the plot, d", xy=(h[88], d[88]), xytext=(0, .119),
                color=orange, weight="bold", ha="center", va="center", fontsize=11,
                arrowprops=dict(arrowstyle="->", color=orange, lw=1.2,
                                connectionstyle="arc3,rad=-.15"))
    ax.text(0, .095, "0.0893 Å at A and B", color=orange, ha="center", va="center")
    return fig


def extract(archive, dest):
    """Read just the final numbered bands and the step 8 cycloaddition."""
    wanted = {}
    for name, steps in [("system_100", (8, 28)), ("11_grignard", (205,)),
                        ("bicyclobutane_05", (182,))]:
        for step in steps:
            for filename in (f"neb_path_{step:03}.con", f"neb_{step:03}.dat"):
                wanted[f"results/02_neb/{name}/{filename}"] = dest / name / filename
    with archive.open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != ARCHIVE_SHA:
            raise ValueError("Expected nebviz_results.tar.xz from Materials Cloud")
        source.seek(0)
        with tarfile.open(fileobj=source, mode="r|xz") as tar:
            for member in tar:
                path = wanted.pop(member.name, None)
                if path is None:
                    continue
                if not member.isfile() or not 0 < member.size < 2_000_000:
                    raise ValueError(member.name)
                path.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(member) as fp:
                    path.write_bytes(fp.read())
                if not wanted:
                    break
    if wanted:
        raise ValueError(f"Missing files: {sorted(wanted)}")


def load_band(path, step):
    frames = readcon.read_con(str(path / f"neb_path_{step:03}.con"))
    ids = frames[0].atom_ids_array()
    if len(np.unique(ids)) != len(ids):
        raise ValueError("CON atom identifiers must be unique in each image")
    band = []
    for frame in frames:
        np.testing.assert_array_equal(frame.atom_ids_array(), ids)
        atoms = frame.to_ase()
        np.testing.assert_array_equal(atoms.arrays["atom_id"], ids)
        atoms.pbc = False
        band.append(atoms)
    print(path.name, step, len(band), "frames with", len(ids), "matching atom IDs")
    image, arc, energy, force = np.loadtxt(
        path / f"neb_{step:03}.dat", skiprows=1, unpack=True
    )
    np.testing.assert_array_equal(image, np.arange(len(band)))
    np.testing.assert_array_equal(np.isfinite(energy), True)
    return band, arc, energy - energy[0]


def comparison(saddle, band):
    xyz = saddle.read_bytes()
    if hashlib.sha256(xyz).hexdigest() != SADDLE_SHA:
        raise ValueError("Expected the archived system100-sp.xyz")
    atoms = read(io.StringIO(xyz.decode()), format="xyz")
    # The CON groups sites by element. The XYZ keeps the order within a species.
    numbers = band[0].numbers
    np.testing.assert_array_equal(np.sort(atoms.numbers), np.sort(numbers))
    indices = np.empty(len(numbers), int)
    for element in np.unique(numbers):
        indices[numbers == element] = np.flatnonzero(atoms.numbers == element)
    return atoms[indices]


def history(theme, bands, point):
    """Step 8, step 28, and a reference structure measured from the same ends."""
    teal, orange, violet, grid, gray = colors(theme)
    fig, (ax, en) = plt.subplots(2, 1, figsize=(7.2, 6.6), sharex=True,
                               layout="constrained")
    for panel in ax, en:
        axes_style(panel, grid)
    for (step, s, d, energy), style, color in zip(
        bands, ("--", "-"), (gray, teal), strict=True
    ):
        for panel, values in [(ax, d), (en, energy)]:
            panel.plot(s, values, ls=style, lw=1.9, marker="o", color=color,
                       ms=5, mec=color, mfc=theme.facecolor if step == 8 else color,
                       label=f"Step {step}")
    step, s, d, energy = bands[-1]
    peak = energy.argmax()
    ax.scatter(*point, marker="*", color=orange, s=210, ec=theme.facecolor, zorder=6)
    ax.annotate("ORCA", point, xytext=(19, 41), textcoords="offset points",
                color=orange, weight="bold", ha="left", va="center", fontsize=11,
                arrowprops=dict(arrowstyle="-", color=orange, shrinkA=3, shrinkB=7))
    for panel, values in [(ax, d), (en, energy)]:
        panel.scatter(s[peak], values[peak], marker="D", color=violet,
                      s=68, ec=theme.facecolor, zorder=5)
    tag(en, s[peak], energy[peak], f"Image {peak}", violet, (0, 15))
    ax.set_ylabel("Deviation,  d (Å)")
    ax.set_ylim(bottom=-.003, top=max(bands[0][2].max(), d.max()) * 1.32)
    ax.set_title("Ethylene and nitrous oxide", loc="left", weight="bold", pad=12)
    ax.legend(ncols=2, frameon=False, loc="upper right",
              bbox_to_anchor=(1.02, 1.19), fontsize=10)
    en.set(xlabel="Progress,  s (Å)", ylabel="Energy relative to R (eV)",
           ylim=(min(energy.min(), bands[0][3].min())-.07,
                 max(energy.max(), bands[0][3].max())+.25))
    return fig


def components(theme, coords, image):
    """Resolve one displacement along and normal to the line of end points."""
    r, p, s, d = coords
    length = p[0]
    u, v = s[image], d[image]
    start = np.array([0., length])
    foot = start + u * np.array([1., -1.]) / np.sqrt(2.)
    end = np.array([r[image], p[image]])
    np.testing.assert_allclose(end - foot, [v / np.sqrt(2.)] * 2, atol=1e-12)
    np.testing.assert_allclose(np.dot(foot - start, end - foot), 0, atol=1e-12)
    teal, orange, violet, grid, gray = colors(theme)
    fig, panels = plt.subplots(2, 1, figsize=(6.3, 7.7), height_ratios=(2.36, 1),
                                layout="constrained")
    for i, ax in enumerate(panels):
        axes_style(ax, grid)
        ax.set_aspect("equal")
        if i == 0:
            ax.set_title("Grignard addition, image " + str(image), loc="left", weight="bold")
            ax.set(xlabel="From reactant,  r (Å)", ylabel="From product,  p (Å)",
                   xlim=(-.14, 2.17), ylim=(-.14, 2.17), xticks=np.arange(0, 2.1, .5),
                   yticks=np.arange(0, 2.1, .5))
            points = np.column_stack((r, p))
            a, h, x, b = start, foot, end, np.array([length, 0.])
            along = (a - h) / u
            normal = (x - h) / v
            a_label, b_label = (0, 13), (13, 1)
            s_label, d_label = (-28, -39), (22, -38)
            h_label, x_label = (2, -18), (15, 15)
        else:
            ax.set(xlabel="Progress,  s (Å)", ylabel="Deviation,  d (Å)",
                   xlim=(-.12, 2.90), ylim=(-.23, .85), xticks=np.arange(0, 2.6, .5),
                   yticks=[0, .25, .5, .75])
            points = np.column_stack((s, d))
            a, h, x, b = np.array([[0., 0.], [u, 0.], [u, v], [s[-1], 0.]])
            along, normal = np.array([-1., 0.]), np.array([0., 1.])
            a_label, b_label = (0, -13), (0, -13)
            s_label, d_label = (0, -13), (47, 0)
            h_label, x_label = (0, -13), (0, 16)
        ax.plot(*points.T, color=gray, lw=1.25, marker="o", markersize=3.6)
        ax.plot(*np.stack((a, b)).T, color=gray, ls="--", lw=1.3)
        corner = h + .085 * np.stack((along, along + normal, normal))
        ax.plot(*corner.T, color=gray, lw=1.25)
        for y, z, c, name, offset in [(a, h, teal, "s", s_label), (h, x, orange, "d", d_label)]:
            ax.plot(*np.stack((y, z)).T, color=c, lw=3.5, solid_capstyle="round")
            tag(ax, *((y + z) / 2), f"{name} = {np.linalg.norm(z - y):.3f}", c, offset)
        for pt, txt, color, delta in [(a, "R", teal, a_label), (b, "P", gray, b_label),
                                       (h, "H", teal, h_label), (x, "X", violet, x_label)]:
            ax.scatter(*pt, c=color, s=56, zorder=4, ec=theme.facecolor)
            tag(ax, *pt, txt, color, delta)
    return fig


def reactions(theme, paths):
    teal, orange, violet, grid, gray = colors(theme)
    fig, axs = plt.subplots(3, 1, figsize=(7.2, 6.5), layout="constrained",
                            sharex=True, sharey=True)
    for ax, (name, s, d, energy) in zip(axs, paths, strict=True):
        axes_style(ax, grid)
        ax.axhline(0, color=gray, lw=.8)
        ax.plot(s, d, color=teal, marker="o", ms=4.5, lw=1.9)
        peak = energy.argmax()
        ax.scatter(s[peak], d[peak], marker="D", s=74, c=violet, ec=theme.facecolor, zorder=4)
        ax.set_title(name, loc="left", weight="bold", pad=6, fontsize=12)
        ax.set_ylabel("d (Å)")
        ax.margins(x=.04, y=.17)
    axs[-1].set_xlabel("Progress,  s (Å)")
    return fig


def measured(folder, saddle, dest):
    paths = []
    rows = []
    for name, title, step in [("system_100", "Cycloaddition", 28),
                              ("11_grignard", "Grignard addition", 205),
                              ("bicyclobutane_05", "Bicyclobutane opening", 182)]:
        band, arc, energy = load_band(folder / name, step)
        r, p, s, d = coordinates(band)
        peak = int(energy.argmax())
        print(title, len(band), "L, max d, arc:", r[-1], d.max(), arc[-1])
        print("largest d at", d.argmax(), "backsteps", np.flatnonzero(np.diff(s) < 0))
        print("peak image, energy, r, p, s, d:", peak, energy[peak], r[peak],
              p[peak], s[peak], d[peak])
        paths.append((title, s, d, energy))
        if name == "11_grignard":
            save_web_pair(lambda theme: components(theme, (r, p, s, d), 9),
                          dest / "components", dpi=224)
        for i, row in enumerate(zip(arc, r, p, s, d, energy, strict=True)):
            rows.append((name, step, i, *row))
        if name == "system_100":
            basis = compute_projection_basis(r, p)
            ends = band[0], band[-1]
            ref = comparison(saddle, band)
            rr, pp = native_rmsd([ref], ends)
            sr, dr = project_to_sd(rr, pp, basis)
            point = float(sr[0]), float(dr[0])
            delta = np.hypot(s - point[0], d - point[1])
            direct = native_rmsd([ref], (band[peak], band[peak]))[0][0]
            print("ORCA r, p, s, d:", rr[0], pp[0], *point)
            print("closest projected image:", delta.argmin())
            print("projected gap, direct gap:", delta[peak], direct)
            np.testing.assert_allclose(delta, np.hypot(r - rr, p - pp), atol=1e-12)
            early, arc8, e8 = load_band(folder / name, 8)
            np.testing.assert_array_equal(early[0].arrays["atom_id"], band[0].arrays["atom_id"])
            r8, p8 = native_rmsd(early, ends)
            s8, d8 = project_to_sd(r8, p8, basis)
            for i, row in enumerate(zip(arc8, r8, p8, s8, d8, e8, strict=True)):
                rows.append((name, 8, i, *row))
            print("step 8 peak:", e8.argmax(), e8.max())
            print("largest change in d:", np.abs(d8 - d).argmax(), np.max(np.abs(d8 - d)))
            history_data = [(8, s8, d8, e8), (step, s, d, energy)]
            save_web_pair(lambda theme: history(theme, history_data, point),
                          dest / "ethylene", dpi=204)
    save_web_pair(lambda theme: reactions(theme, paths), dest / "three-bands", dpi=204)
    with (dest / "distances.csv").open("w", newline="") as file:
        writer = csv.writer(file, lineterminator="\n")
        writer.writerow(["system", "step", "image", "arc", "r", "p", "s", "d", "energy_eV"])
        writer.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Also unpack the four selected bands")
    parser.add_argument("--data", type=Path, default=HERE / "data")
    parser.add_argument("--saddle", type=Path, help="Include the real reactions and ORCA comparison")
    parser.add_argument("--out", type=Path, default=HERE / "build")
    args = parser.parse_args()
    coords = example()
    save_web_pair(lambda theme: plane(theme, coords), args.out / "rotate", dpi=204)
    save_web_pair(chains, args.out / "two-chains", dpi=204)
    save_web_pair(signed_offset, args.out / "offset", dpi=204)
    if args.archive:
        extract(args.archive, args.data)
    if args.saddle:
        measured(args.data, args.saddle, args.out)


if __name__ == "__main__":
    main()
