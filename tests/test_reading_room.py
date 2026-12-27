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
        "shelf/rohit-goswami": {"libraries": [{"name": "Rohit Goswami", "papers": papers}]},
        "read/" + FIRST: {
            "paper": {
                "id": FIRST,
                **details,
                "authors": many,
                "authorCopy": True,
                "doi": "10.1000/A",
                "version": "submitted",
            }
        },
        "read/" + SECOND: {
            "paper": {
                "id": SECOND,
                "authors": [ME],
                "authorCopy": True,
                "doi": None,
                "version": "accepted",
            }
        },
    }


class ReadingRoom(unittest.TestCase):
    def test_listed_copy_requires_its_own_publication_page(self):
        items = pages()
        data = items["read/" + FIRST]
        data["state"] = "listed"
        data["paper"]["source"] = {
            "authors": "https://research.rgoswami.me/reading/" + FIRST,
            "contact": "https://research.rgoswami.me/contact/",
        }
        parser = Page()
        parser.feed('<script id="data" type="application/json">' + json.dumps(data) + "</script>")
        parser.close()
        self.assertEqual(parser.metadata("read/" + FIRST), data)
        for path in ("", "shelf/rohit-goswami", "read/" + SECOND, "share/" + FIRST):
            with self.subTest(path=path), self.assertRaises(ValueError):
                parser.metadata(path)
        self.assertEqual(catalog(items.__getitem__), catalog(pages().__getitem__))
        data["paper"]["authors"] = [NAMESAKE]
        with self.assertRaises(ValueError):
            catalog(items.__getitem__)

    def test_rejects_other_collections_and_invitations_even_for_the_same_paper(self):
        items = pages()
        data = items["read/" + FIRST]
        target = "https://research.rgoswami.me/reading/" + FIRST
        data["state"] = "listed"
        for source in (
            None, {}, target,
            {"authors": "https://femtolab.science/reading/" + FIRST},
            {"authors": "https://research.rgoswami.me/reading/" + SECOND},
            {"authors": target + "?query=1"}, {"authors": target + "#part"},
            {"authors": target, "contact": "https://example.com/contact/"},
        ):
            data["paper"]["source"] = source
            with self.subTest(source=source), self.assertRaises(ValueError):
                catalog(items.__getitem__)
        data["paper"]["source"] = {"authors": target}
        for state in ("closed", "personal", "share", "away"):
            data["state"] = state
            with self.subTest(state=state), self.assertRaises(ValueError):
                catalog(items.__getitem__)

    def test_one_public_copy_per_doi_including_a_late_coauthor(self):
        items = pages()
        provenance = {
            "shelf": "rohit-goswami",
            "author": "Rohit Goswami",
            "authorCopy": True,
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
            ("authorCopy", False),
            ("authorCopy", None),
            ("authorCopy", "true"),
            ("authorCopy", 1),
            ("version", "unknown"),
        ):
            items = pages()
            items["read/" + FIRST]["paper"][field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                catalog(items.__getitem__)

    def test_a_collection_name_collision_cannot_supply_a_copy(self):
        for mode in ("same address", "wrong name", "duplicate id"):
            items = pages()
            libraries = items["shelf/rohit-goswami"]["libraries"]
            if mode == "same address":
                libraries.append({"name": "Rohit-Goswami", "papers": []})
            elif mode == "wrong name":
                libraries[0]["name"] = "Another library"
            else:
                libraries[0]["papers"].append({"id": FIRST, "authors": [NAMESAKE]})
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                catalog(items.__getitem__)

    def test_the_named_format_needs_both_fields_and_never_enters_the_index(self):
        items = pages()
        paper = items["read/" + FIRST]["paper"]
        del paper["authorCopy"]
        for source in (
            {},
            {"shelf": "rohit-goswami"},
            {"sharedBy": "Rohit Goswami"},
            {"sharedBy": "Another library", "shelf": "rohit-goswami"},
            {"sharedBy": "Rohit Goswami", "shelf": "another-library"},
            {"sharedBy": "Rohit Goswami", "shelf": "rohit-goswami", "authorCopy": True},
        ):
            items["read/" + FIRST]["paper"] = {**paper, **source}
            with self.subTest(source=source), self.assertRaises(ValueError):
                catalog(items.__getitem__)
        items["read/" + FIRST]["paper"] = {**paper, "shelf": "rohit-goswami", "sharedBy": "Rohit Goswami"}
        entry = catalog(items.__getitem__)["10.1000/a"]
        self.assertIs(entry["authorCopy"], True)
        self.assertNotIn("sharedBy", entry)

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
