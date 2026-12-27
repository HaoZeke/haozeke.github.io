"""Index the author's public Reading Room shelf by DOI for the blog bibliography."""

from __future__ import annotations

import argparse
import json
import re
import sys
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
from pathlib import Path
from urllib.request import Request, urlopen

ROOM = "https://read.turtletech.us/"
SHELF = "rohit-goswami"
GIVEN = "Rohit"
FAMILY = "Goswami"
CREDIT = f"{GIVEN} {FAMILY}"
VERSIONS = {"published", "submitted", "accepted"}
SITE = "https://research.rgoswami.me"
OUT = Path(__file__).resolve().parents[1] / "data" / "reading_room.json"


class Page(HTMLParser):
    """Read only the public page's metadata, never the paper file."""

    def __init__(self):
        super().__init__()
        self.in_data = False
        self.blocks = []

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if tag == "script" and fields.get("id") == "data" and fields.get("type") == "application/json":
            self.in_data = True
            self.blocks.append("")

    def handle_endtag(self, tag):
        if tag == "script":
            self.in_data = False

    def handle_data(self, data):
        if self.in_data:
            self.blocks[-1] += data

    def metadata(self, path=""):
        if len(self.blocks) != 1:
            raise ValueError("Expected one Reading Room data block")
        data = json.loads(self.blocks[0])
        state = data.get("state")
        if state == "open" and path in ("", "shelf/" + SHELF):
            return data
        match = re.fullmatch(r"read/([0-9a-f]{16})", path)
        if not match or state not in ("open", "listed"):
            raise ValueError("Reading Room page is unavailable")
        check_source(data, match[1])
        return data


def check_source(data, paper_id):
    # A listed record needs a visit from the author's own publication page.
    paper = data["paper"]
    source = paper.get("source")
    if data.get("state", "open") == "open" and source is None:
        return
    target = f"{SITE}/reading/{paper_id}"
    if (
        data.get("state") != "listed"
        or paper.get("id") != paper_id
        or paper.get("authorCopy") is not True
        or not isinstance(source, dict)
        or source.get("authors") != target
        or source.get("contact") not in (None, SITE + "/contact/")
    ):
        raise ValueError(f"Check the publication source for {paper_id}")


def public_page(path):
    url = ROOM + path
    with urlopen(Request(url, headers={"User-Agent": "Publication link check/1.0"}), timeout=30) as response:
        if response.status != 200 or response.geturl().rstrip("/") != url:
            raise ValueError(f"Expected a public page at {url}")
        parser = Page()
        parser.feed(response.read().decode("utf-8"))
        parser.close()
    return parser.metadata(path)


def by_author(paper):
    # A family name alone can match another researcher on the same paper.
    return any(
        a.get("given") == GIVEN and a.get("family") == FAMILY
        for a in paper.get("authors") or []
    )


def author_copy(paper):
    # A paper may still come from the reader that names the source. Reject
    # partial or mixed records, even if one of their fields looks right.
    if "authorCopy" in paper:
        return paper["authorCopy"] is True and "sharedBy" not in paper and "shelf" not in paper
    return paper.get("shelf") == SHELF and paper.get("sharedBy") == CREDIT


def catalog(get=public_page):
    libraries = get("shelf/" + SHELF)["libraries"]
    if len(libraries) != 1 or libraries[0].get("name") != CREDIT:
        raise ValueError(f"Expected one personal collection at {SHELF}")
    papers = libraries[0]["papers"]
    listed = [paper["id"] for paper in papers]
    if len(set(listed)) != len(listed):
        raise ValueError(f"Repeated paper on {SHELF}")
    authored = [paper for paper in papers if by_author(paper)]
    ids = [paper["id"] for paper in authored]
    if not ids or any(not re.fullmatch("[0-9a-f]{16}", i) for i in ids):
        raise ValueError(f"Unexpected paper list for {SHELF}")

    entries = {p["id"]: p for p in authored}

    def read(paper_id):
        data = get("read/" + paper_id)
        check_source(data, paper_id)
        paper = data["paper"]
        if paper["id"] != paper_id or paper["version"] not in VERSIONS:
            raise ValueError(f"Check the paper and version for {paper_id}")
        if not by_author(paper) or not author_copy(paper):
            raise ValueError(f"Check the authorship and source of {paper_id}")
        entry = entries[paper_id]
        for field in ("title", "authors", "journal", "year"):
            if paper.get(field) != entry.get(field):
                raise ValueError(f"Different {field} on the shelf and paper {paper_id}")
        return paper

    by_doi = {}
    with ThreadPoolExecutor(max_workers=3) as pool:
        for item in pool.map(read, ids):
            doi = (item.get("doi") or "").strip().lower()
            if not doi:
                continue
            if not re.fullmatch(r"10\.\d{4,9}/[^{}\s]+", doi) or doi in by_doi:
                raise ValueError(f"Ambiguous DOI on {SHELF} for {item['id']}")
            by_doi[doi] = {
                "id": item["id"],
                "version": item["version"] + "Version",
                "shelf": SHELF,
                "author": CREDIT,
                "authorCopy": True,
            }
    return by_doi


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Compare my public shelf with the saved index")
    args = parser.parse_args()
    current = json.dumps(catalog(), sort_keys=True, indent=2) + "\n"
    if args.check:
        if current != OUT.read_text(encoding="utf-8"):
            sys.exit("Reading copies have changed. Refresh the index and review the diff.")
    else:
        OUT.write_text(current, encoding="utf-8")


if __name__ == "__main__":
    main()
