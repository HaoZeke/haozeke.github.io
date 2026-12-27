"""Combine the pathname and event exports for one site and date range."""

from __future__ import annotations

import argparse
import csv
import re
import sys
from collections import defaultdict
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import TextIO

FIELDS = ["date", "metric", "dimension", "visitors", "pageviews"]
POST = re.compile(r"/(?:posts|snippets)/[\w.%-]+/")
EVENTS = {"Book": "book", "Switch": "switch", "Return": "return_to_post"}


@dataclass
class Counts:
    article: int = 0
    book: int = 0
    switch: int = 0
    return_to_post: int = 0

    @property
    def views(self) -> int:
        # The originating article already counts a switch. A return to the
        # article also creates a pathname hit, so we remove that extra hit.
        return self.article + self.book - self.return_to_post


def rows(source: TextIO, metric: str):
    table = csv.DictReader(source)
    if table.fieldnames != FIELDS:
        raise ValueError(f"Expected a {metric} breakdown with {', '.join(FIELDS)}")
    seen = set()
    for row in table:
        where = f"{metric} line {table.line_num}"
        if row["metric"] != metric or None in row or None in row.values():
            raise ValueError(f"{where} is not a {metric} breakdown row")
        day = date.fromisoformat(row["date"])
        dimension = row["dimension"]
        if dimension == "_other":
            raise ValueError(f"{where} groups unnamed rows. Per-article counts are incomplete")
        if (day, dimension) in seen:
            raise ValueError(f"Duplicate {where}")
        seen.add((day, dimension))
        if not row["pageviews"].isascii() or not row["pageviews"].isdecimal():
            raise ValueError(f"Invalid count on {where}")
        yield day, dimension, int(row["pageviews"])


def combine(paths: TextIO, events: TextIO, output: TextIO) -> None:
    counts: dict[tuple[date, str], Counts] = defaultdict(Counts)
    for day, path, count in rows(paths, "pathname"):
        if POST.fullmatch(path):
            counts[day, path].article = count
    for day, name, count in rows(events, "event"):
        kind, _, path = name.partition(" ")
        if kind in EVENTS and POST.fullmatch(path):
            setattr(counts[day, path], EVENTS[kind], count)
    result = []
    for (day, path), c in sorted(counts.items()):
        if c.return_to_post > c.article:
            raise ValueError(f"More returns than article views on {day} for {path}. Check the export periods")
        result.append([day, path, c.article, c.book, c.switch, c.return_to_post, c.views])
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(["date", "path", "article_views", "chapter_opens", "switches", "returns", "views"])
    writer.writerows(result)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pathname", type=Path, help="Antics CSV for metric=pathname")
    parser.add_argument("event", type=Path, help="Antics CSV for metric=event")
    args = parser.parse_args()
    try:
        with (
            args.pathname.open(encoding="utf-8-sig", newline="") as paths,
            args.event.open(encoding="utf-8-sig", newline="") as events,
        ):
            combine(paths, events, sys.stdout)
    except (OSError, ValueError, csv.Error) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
