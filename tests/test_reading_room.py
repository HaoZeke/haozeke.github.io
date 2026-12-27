"""A DOI identifies a paper. The shelf and author identify the copy I can link."""

import json
import unittest

from scripts.reading_room import Page, catalog

FIRST = "0123456789abcdef"
SECOND = "1111222233334444"
FOREIGN = "777788889999aaaa"
ME = {"family": "Goswami", "given": "Rohit"}
NAMESAKE = {"family": "Goswami", "given": "R."}


def pages():
    many = [NAMESAKE] * 18 + [ME]
    details = {"title": "Two paths", "year": 2026, "journal": "J. Tests"}
    papers = [
        {"id": FIRST, "authors": many, **details},
        {"id": SECOND, "authors": [ME]},
        # The catalogue must never look up these two entries.
        {"id": FOREIGN, "authors": [NAMESAKE]},
        {"id": "1111000011110000"},
    ]
    return {
        "shelf/rohit-goswami": {"libraries": [{"papers": papers}]},
        "read/" + FIRST: {
            "paper": {
                "id": FIRST,
                **details,
                "authors": many,
                "shelf": "rohit-goswami",
                "sharedBy": "Rohit Goswami",
                "doi": "10.1000/A",
                "version": "submitted",
            }
        },
        "read/" + SECOND: {
            "paper": {
                "id": SECOND,
                "authors": [ME],
                "shelf": "rohit-goswami",
                "sharedBy": "Rohit Goswami",
                "doi": None,
                "version": "accepted",
            }
        },
    }


class ReadingRoom(unittest.TestCase):
    def test_one_public_copy_per_doi_including_a_late_coauthor(self):
        items = pages()
        provenance = {
            "shelf": "rohit-goswami",
            "author": "Rohit Goswami",
            "sharedBy": "Rohit Goswami",
        }
        first = {"id": FIRST, "version": "submittedVersion", **provenance}
        self.assertEqual(catalog(items.__getitem__), {"10.1000/a": first})
        items["read/" + SECOND]["paper"]["doi"] = "10.1000/b"
        second = {"id": SECOND, "version": "acceptedVersion", **provenance}
        self.assertEqual(catalog(items.__getitem__)["10.1000/b"], second)

    def test_a_matching_doi_cannot_stand_in_for_provenance(self):
        for field, value in (
            ("id", FOREIGN),
            ("shelf", "other-library"),
            ("authors", [NAMESAKE]),
            ("authors", []),
            ("authors", [ME]),
            ("title", "Three paths"),
            ("journal", "Reports"),
            ("year", 2025),
            ("sharedBy", "Another library"),
            ("sharedBy", None),
            ("version", "unknown"),
        ):
            items = pages()
            items["read/" + FIRST]["paper"][field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                catalog(items.__getitem__)

    def test_duplicate_dois_and_unsafe_ids_abort_a_refresh(self):
        items = pages()
        items["read/" + SECOND]["paper"]["doi"] = "10.1000/a"
        with self.assertRaises(ValueError):
            catalog(items.__getitem__)
        items = pages()
        items["shelf/rohit-goswami"]["libraries"][0]["papers"][0]["id"] = "../wrong"
        with self.assertRaises(ValueError):
            catalog(items.__getitem__)

    def test_only_the_open_page_has_metadata(self):
        def page(state, copies):
            parser = Page()
            parser.feed('<script>{"state":"open"}</script>')
            parser.feed(('<script id="data" type="application/json">' + json.dumps({"state": state}) + "</script>") * copies)
            parser.close()
            return parser

        self.assertEqual(page("open", 1).metadata()["state"], "open")
        for state, copies in (("open", 0), ("open", 2), ("withdrawn", 1)):
            with self.assertRaises(ValueError):
                page(state, copies).metadata()
