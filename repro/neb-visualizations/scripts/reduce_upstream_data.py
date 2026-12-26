#!/usr/bin/env python3
"""Reduce eOn NEB output folders to compact CSV tables for blog figures."""

from __future__ import annotations

import argparse
import csv
import math
import re
from pathlib import Path

import numpy as np


SYSTEMS = {
    "cyclo": "system_100",
    "grignard": "11_grignard",
    "bicyclo": "bicyclobutane_05",
}


def parse_dat(path: Path) -> list[dict[str, float | int]]:
    rows: list[dict[str, float | int]] = []
    with path.open() as handle:
        next(handle)
        for line in handle:
            parts = line.split()
            if len(parts) != 4:
                continue
            rows.append(
                {
                    "image": int(parts[0]),
                    "rxn_coord": float(parts[1]),
                    "energy": float(parts[2]),
                    "f_para": float(parts[3]),
                }
            )
    return rows


def parse_con(path: Path) -> list[tuple[list[str], np.ndarray]]:
    lines = path.read_text().splitlines()
    frames: list[tuple[list[str], np.ndarray]] = []
    idx = 0
    while idx < len(lines):
        if not lines[idx].startswith("Generated"):
            idx += 1
            continue
        frame_start = idx
        counts = [int(x) for x in lines[frame_start + 7].split()]
        component_count = int(lines[frame_start + 6].split()[0])
        cursor = frame_start + 9
        elements: list[str] = []
        coords: list[list[float]] = []
        for comp_idx in range(component_count):
            element = lines[cursor].strip()
            cursor += 2
            for _ in range(counts[comp_idx]):
                parts = lines[cursor].split()
                coords.append([float(parts[0]), float(parts[1]), float(parts[2])])
                elements.append(element)
                cursor += 1
        frames.append((elements, np.asarray(coords, dtype=float)))
        idx = cursor
    return frames


def kabsch_rmsd(moving: np.ndarray, reference: np.ndarray) -> float:
    p = moving - moving.mean(axis=0)
    q = reference - reference.mean(axis=0)
    cov = p.T @ q
    v, _, wt = np.linalg.svd(cov)
    det = np.linalg.det(v @ wt)
    correction = np.eye(3)
    correction[-1, -1] = np.sign(det)
    rotated = p @ (v @ correction @ wt)
    return float(np.sqrt(np.mean(np.sum((rotated - q) ** 2, axis=1))))


def projected_coordinates(frames: list[tuple[list[str], np.ndarray]]) -> list[tuple[float, float, float, float]]:
    reactant = frames[0][1]
    product = frames[-1][1]
    span = kabsch_rmsd(product, reactant)
    if math.sqrt(2.0) * span < 1e-12:
        raise ValueError("The two endpoints coincide in the RMSD plane")
    output: list[tuple[float, float, float, float]] = []
    for elements, coords in frames:
        if elements != frames[0][0]:
            raise ValueError("Expected the same atom order along the band")
        r = kabsch_rmsd(coords, reactant)
        p = kabsch_rmsd(coords, product)
        # Project (r, p - span) on (1, -1) / sqrt(2) and (1, 1) / sqrt(2).
        progress = (r - p + span) / math.sqrt(2.0)
        deviation = (r + p - span) / math.sqrt(2.0)
        output.append((progress, deviation, r, p))
    return output


def iteration_number(path: Path) -> int:
    match = re.search(r"_(\d+)\.", path.name)
    if match is None:
        raise ValueError(f"cannot parse iteration from {path}")
    return int(match.group(1))


def write_profiles(root: Path, out_path: Path) -> None:
    fields = ["system", "iteration", "image", "rxn_coord", "energy", "f_para"]
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        for system, dirname in SYSTEMS.items():
            folder = root / dirname
            for dat in sorted(folder.glob("neb_[0-9][0-9][0-9].dat")):
                iteration = iteration_number(dat)
                for row in parse_dat(dat):
                    writer.writerow({"system": system, "iteration": iteration, **row})


def write_geometry(root: Path, out_path: Path) -> None:
    fields = [
        "system",
        "iteration",
        "image",
        "s",
        "d",
        "rmsd_reactant",
        "rmsd_product",
        "energy",
    ]
    profile_cache: dict[tuple[str, int], dict[int, float]] = {}
    for system, dirname in SYSTEMS.items():
        folder = root / dirname
        for dat in sorted(folder.glob("neb_[0-9][0-9][0-9].dat")):
            iteration = iteration_number(dat)
            profile_cache[(system, iteration)] = {
                int(row["image"]): float(row["energy"]) for row in parse_dat(dat)
            }

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        for system, dirname in SYSTEMS.items():
            folder = root / dirname
            for con in sorted(folder.glob("neb_path_[0-9][0-9][0-9].con")):
                iteration = iteration_number(con)
                frames = parse_con(con)
                projection = projected_coordinates(frames)
                energies = profile_cache.get((system, iteration), {})
                for image, (s, d, r, p) in enumerate(projection):
                    writer.writerow(
                        {
                            "system": system,
                            "iteration": iteration,
                            "image": image,
                            "s": s,
                            "d": d,
                            "rmsd_reactant": r,
                            "rmsd_product": p,
                            "energy": energies.get(image, math.nan),
                        }
                    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--nebviz-results", required=True)
    parser.add_argument("--profiles", required=True)
    parser.add_argument("--geometry", required=True)
    args = parser.parse_args()

    root = Path(args.nebviz_results)
    write_profiles(root, Path(args.profiles))
    write_geometry(root, Path(args.geometry))


if __name__ == "__main__":
    main()
