# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "ase==3.30.0", "chemparseplot[neb,plot]==1.20.0", "matplotlib==3.11.2",
#   "numpy==2.5.5", "readcon==0.27.3",
# ]
# ///
"""The two ends of the GPRidge pentamer have the same unlabelled shape."""

import argparse
import csv
import json
import os
from itertools import permutations
from pathlib import Path

os.environ.setdefault("MPLBACKEND", "Agg")

import matplotlib.pyplot as plt
import numpy as np
import readcon
from ase.calculators.lj import LennardJones
from chemparseplot.parse.eon.neb_history import native_rmsd
from chemparseplot.parse.projection import compute_projection_basis, project_to_sd
from chemparseplot.plot.theme import save_web_pair

from figures import axes_style, colors, coordinates, tag


def read_images(path):
    frames = readcon.read_con(str(path))
    ids = frames[0].atom_ids_array()
    assert len(frames) == 9 and len(set(ids)) == 5
    band = []
    energies = []
    direct = []
    roles = []
    for frame in frames:
        np.testing.assert_array_equal(frame.atom_ids_array(), ids)
        atoms = frame.to_ase()
        np.testing.assert_array_equal(atoms.arrays["atom_id"], ids)
        assert atoms.get_chemical_symbols() == ["Ne"] * 5
        atoms.pbc = False
        atoms.calc = LennardJones(epsilon=1.0, sigma=1.0, rc=15.0)
        direct.append(atoms.get_potential_energy())
        energies.append(float(frame.energy))
        roles.append(frame.metadata["role"])
        band.append(atoms)
    energies = np.array(energies)
    direct = np.array(direct)
    # The GP reports estimates away from the endpoints and the climbing image.
    measured = np.isin(roles, ["reactant", "climbing", "product"])
    assert measured.sum() >= 3
    np.testing.assert_allclose(energies[measured], direct[measured], rtol=0, atol=1e-6)
    return band, energies, direct, roles


def fit_all(atoms, reference):
    """Enumerate all 5! bijections, fitting proper rotations for every one."""
    x = atoms.positions - atoms.positions.mean(0)
    y = reference.positions - reference.positions.mean(0)
    orders = np.array(list(permutations(range(len(y)))))
    u, _, vt = np.linalg.svd(x.T @ y[orders])
    u[:, :, -1] *= np.linalg.det(u @ vt)[:, None]
    error = x @ (u @ vt) - y[orders]
    distances = np.sqrt(np.sum(error**2, axis=(1, 2)) / len(x))
    return distances[0], distances.min(), orders[distances.argmin()]


def compare(gp, standard):
    band, stored, direct, roles = read_images(gp)
    other, other_stored, other_direct, _ = read_images(standard)
    np.testing.assert_allclose(other_stored, other_direct, rtol=0, atol=1e-6)
    ends = (band[0], band[-1])
    for end, ref in zip(ends, (other[0], other[-1]), strict=True):
        np.testing.assert_array_equal(end.arrays["atom_id"], ref.arrays["atom_id"])
        np.testing.assert_allclose(end.positions, ref.positions, rtol=0, atol=1e-8)
    r, p, s, d = coordinates(band)
    basis = compute_projection_basis(r, p)
    r2, p2 = native_rmsd(other, ends)
    s2, d2 = project_to_sd(r2, p2, basis)
    print("Fixed atom order. Endpoint RMSD (A):", r[-1])
    free = []
    for endpoint, fixed in zip(ends, (r, p), strict=True):
        matched = [fit_all(a, endpoint) for a in band]
        np.testing.assert_allclose([v[0] for v in matched], fixed, atol=1.0e-10)
        free.append(np.array([v[1] for v in matched]))
    print(
        "Optimal assignment of product positions to reactant sites:",
        fit_all(*ends)[2].tolist(),
    )
    print("Free assignment. Endpoint RMSD (A):", free[1][0])
    np.testing.assert_allclose(free[0], free[1], rtol=0, atol=1.0e-7)
    # Check both directions of the coordinate change for the second band too.
    for a, b in zip((r2, p2, s2, d2), coordinates(other), strict=True):
        np.testing.assert_allclose(a, b, atol=1.0e-10)
    print(
        "Stored energies minus independent evaluations (eV):",
        stored - direct,
        other_stored - other_direct,
        sep="\n",
    )
    out = []
    for name, a, b, step, height, pred, exact in (
        ("gp", r, p, s, d, stored, direct),
        ("standard", r2, p2, s2, d2, other_stored, other_direct),
    ):
        for i in range(len(step)):
            out.append(
                (
                    name,
                    i,
                    a[i],
                    b[i],
                    step[i],
                    height[i],
                    pred[i],
                    exact[i],
                    free[0][i] if name == "gp" else "",
                    free[1][i] if name == "gp" else "",
                )
            )
        print(name, "peak, maximum d:", pred.argmax(), height.argmax())
        print(
            name, "barriers, file and LJ:", pred.max() - pred[0], exact.max() - exact[0]
        )
    print("GP image labels:", roles)
    # The view along x hides one dimension. The RMSDs use all three.
    frames = []
    for i, image in enumerate(band):
        centered = image.positions - image.positions.mean(axis=0)
        frames.append(
            {
                "yz": centered[:, 1:].round(7).tolist(),
                "fixed": [float(r[i]), float(p[i])],
                "free": [float(free[0][i]), float(free[1][i])],
                "stored": float(stored[i] - stored[0]),
                "direct": float(direct[i] - direct[0]),
            }
        )
    return (
        out,
        frames,
        (r, p, free),
        (
            s,
            d,
            stored - stored[0],
            direct - direct[0],
            s2,
            d2,
            other_stored - other_stored[0],
            roles,
        ),
    )


def assignments(theme, series):
    r, p, (r0, p0) = series
    teal, amber, purple, grid, gray = colors(theme)
    fig, panels = plt.subplots(1, 2, figsize=(8.4, 4.75), layout="constrained")
    limit = 1.18 * r[-1]
    for ax, title in zip(
        panels, ("Keep the five labels", "Try all 120 assignments"), strict=True
    ):
        axes_style(ax, grid)
        ax.set_aspect("equal")
        ax.set(
            xlim=(-limit * 0.08, limit),
            ylim=(-limit * 0.08, limit),
            xlabel="From the reactant,  r (Å)",
        )
        ax.set_title(title, loc="left", weight="bold", pad=12)
    a, b = panels
    a.set_ylabel("From the product,  p (Å)")
    a.plot([0, r[-1]], [r[-1], 0], ls="--", color=gray, lw=1.3)
    a.plot(r, p, "-o", color=teal, lw=2, ms=6)
    tag(a, r[0], p[0], "R", teal, (9, 13))
    tag(a, r[-1], p[-1], "P", teal, (15, 7))
    b.plot([0, limit], [0, limit], ls="--", color=gray, lw=1.3)
    b.plot(r0, p0, "-o", color=purple, lw=2, ms=6)
    tag(b, 0, 0, "R, P", purple, (17, 6), "left")
    b.text(
        0.62,
        0.75,
        "r = p",
        transform=b.transAxes,
        color=gray,
        fontsize=12,
        rotation=45,
        ha="center",
    )
    for ax, x, y in ((a, r, p), (b, r0, p0)):
        ax.scatter(x[4], y[4], color=amber, marker="D", s=65, zorder=4)
        tag(ax, x[4], y[4], "4", amber, (0, 17))
    return fig


def energy_and_shape(theme, series):
    s, d, pred, exact, s2, d2, pred2, roles = series
    teal, amber, purple, grid, _ = colors(theme)
    fig, (a, b) = plt.subplots(
        2, 1, figsize=(7.25, 6.35), layout="constrained", sharex=True
    )
    for ax, gp, ordinary in ((a, pred, pred2), (b, d, d2)):
        axes_style(ax, grid)
        ax.plot(
            s2,
            ordinary,
            ls="--",
            marker="s",
            markerfacecolor="none",
            markersize=8,
            lw=1.6,
            color=purple,
            label="Standard NEB",
        )
        ax.plot(
            s,
            gp,
            ls="-",
            marker="o",
            markersize=4.5,
            lw=1.8,
            color=teal,
            label="GP-NEB",
        )
        j = roles.index("climbing")
        ax.scatter(s[j], gp[j], color=amber, marker="D", s=65, zorder=4)
        ax.margins(y=0.16)
    a.plot(
        s,
        exact,
        ls="none",
        marker="+",
        markersize=11,
        markeredgewidth=1.6,
        color=amber,
        label="LJ on GP images",
    )
    a.set_title("Where did I evaluate the energy?", loc="left", pad=15, weight="bold")
    a.set_ylabel("Energy above R (eV)")
    a.legend(loc="upper left", frameon=False, fontsize=9.5, handlelength=2.4)
    b.set_title("Where did the atoms go?", loc="left", pad=12, weight="bold")
    b.set(xlabel="Progress,  s (Å)", ylabel="Deviation,  d (Å)")
    return fig


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gp", type=Path)
    parser.add_argument("standard", type=Path)
    parser.add_argument("--out", type=Path, default=Path(__file__).parent / "build")
    args = parser.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    rows, frames, planes, bands = compare(args.gp, args.standard)
    (args.out / "pentamer.json").write_text(
        json.dumps(frames, indent=2) + "\n", encoding="utf-8"
    )
    with (args.out / "pentamer.csv").open("w", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow(
            [
                "band",
                "image",
                "r",
                "p",
                "s",
                "d",
                "stored_eV",
                "direct_eV",
                "r_free",
                "p_free",
            ]
        )
        writer.writerows(rows)
    save_web_pair(
        lambda theme: assignments(theme, planes), args.out / "assignments", dpi=204
    )
    save_web_pair(
        lambda theme: energy_and_shape(theme, bands), args.out / "pentamer", dpi=204
    )


if __name__ == "__main__":
    main()
