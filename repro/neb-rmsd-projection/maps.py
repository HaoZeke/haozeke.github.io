# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "ase==3.30.0", "chemparseplot[neb,plot]==1.20.0", "readcon==0.27.3",
#   "numpy==2.5.5", "matplotlib==3.11.2", "readcon-db", "readcon-ops",
#   "polars", "jax", "pillow", "rgpycrumbs>=1.18.1,<2",
# ]
# [tool.uv.sources]
# readcon-ops = { git = "https://github.com/lode-org/readcon-ops", rev = "d05ab65b4f15b5fe0019cb684e060a3c3e60b948" }
# ///
"""Plot the MethodsX histories in the rotated plane and check the two axes."""

import argparse
import csv
import json
import os
from pathlib import Path

os.environ.setdefault("MPLBACKEND", "Agg")
os.environ.setdefault("JAX_ENABLE_X64", "True")

import numpy as np
import polars as pl
from ase.io import read
from chemparseplot.parse.eon.neb import estimate_rbf_smoothing
from chemparseplot.parse.eon.neb_history import (
    history_to_landscape_df,
    native_rmsd,
    read_neb_history,
)
from chemparseplot.plot.neb_map import MapReference, fit_neb_map, plot_neb_map
from chemparseplot.plot.theme import save_web_pair

from figures import coordinates

CASES = {
    "system_100": ("cycloaddition", "Ethylene and nitrous oxide", "ORCA"),
    "11_grignard": ("grignard", "Grignard addition", "Birkholz"),
    "bicyclobutane_05": ("bicyclobutane", "Bicyclobutane ring opening", "mlFSM"),
}


def comparison(path, band, label):
    """Keep each element in the order used in the comparison file."""
    ref = read(path)
    target = band[0].numbers
    np.testing.assert_array_equal(np.sort(ref.numbers), np.sort(target))
    index = np.empty(len(target), dtype=int)
    for number in np.unique(target):
        index[target == number] = np.flatnonzero(ref.numbers == number)
    ordered = ref[index]
    r, p = native_rmsd([ordered], (band[0], band[-1]))
    return MapReference(label, float(r[0]), float(p[0]), ordered)


def check_derivatives(bands, table):
    """The tangent gives one constraint on the two fitted derivatives."""
    for i, band in enumerate(bands):
        rows = table.filter(pl.col("step") == i)
        v = np.gradient(rows.select("r", "p").to_numpy(), band.distance, axis=0)
        g = rows.select("grad_r", "grad_p").to_numpy()
        np.testing.assert_allclose((v * g).sum(axis=1), -band.parallel_force, atol=1e-10)
        np.testing.assert_allclose(v[:, 0] * g[:, 1], v[:, 1] * g[:, 0], atol=1e-10)


def draw(case, source, dest, numbers):
    stem, title, label = CASES[case]
    folder = source / case
    bands = read_neb_history(folder / "readcon.db")
    final = bands[-1]
    band = final.atoms
    reference = comparison(folder / "reference.xyz", band, label)
    rows = history_to_landscape_df(bands)
    check_derivatives(bands, rows)
    # The final coordinates are also calculated directly from the CON files.
    r, p, s, d = coordinates(band)
    data = fit_neb_map(
        rows["r"].to_numpy(), rows["p"].to_numpy(), rows["z"].to_numpy(),
        grad_r=rows["grad_r"].to_numpy(), grad_p=rows["grad_p"].to_numpy(),
        steps=rows["step"].to_numpy(), references=[reference],
        method="grad_imq", rbf_smooth=estimate_rbf_smoothing(rows),
        surface_fit={"optimize": False, "smoothing": 0.001},
        project_path=True,
    )
    np.testing.assert_allclose(data.positions, np.column_stack((s, d)), atol=1e-10)
    np.testing.assert_allclose(data.energy, final.energy - final.energy[0], atol=1e-10)
    published = [row for row in numbers if row["system"] == case and int(row["step"]) == final.band]
    expected = np.array([[float(row[k]) for k in ("r", "p", "s", "d", "energy_eV")] for row in published])
    np.testing.assert_allclose(np.column_stack((r, p, s, d, data.energy)), expected, atol=1e-10)
    if data.field.relative_variance is None or not np.isfinite(data.field.values).all():
        raise ValueError(f"Incomplete fitted field for {case}")

    def render(theme):
        return plot_neb_map(data, band, title=title, show_height=False, theme=theme.name)

    save_web_pair(render, dest / f"{stem}-sd", dpi=180)
    peak = data.highest
    change = data.reference_xy[0] - data.positions[peak]
    print(json.dumps({
        "case": case, "bands": len(bands), "rows": len(data.samples),
        "peak": peak, "max_d_image": int(np.argmax(d)), "step": int(final.band),
        "barrier_eV": float(data.energy[peak]), "reference_offset_A": change.tolist(),
        "reference_gap_A": float(np.hypot(*change)),
        "max_field_eV": float(data.field.values.max()),
        "max_band_residual_eV": float(np.abs(data.field.residuals[-len(band):]).max()),
    }), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("histories", type=Path, help="Output directory of methodsx.py")
    parser.add_argument("--out", type=Path, default=Path("build"))
    args = parser.parse_args()
    with (args.out / "distances.csv").open(newline="") as stream:
        numbers = list(csv.DictReader(stream))
    for case in CASES:
        draw(case, args.histories, args.out, numbers)


if __name__ == "__main__":
    main()
