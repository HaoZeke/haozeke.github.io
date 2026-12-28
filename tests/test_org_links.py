"""Org links turned into relref macros and back. Needs panflute and pandoc."""

import contextlib
import io
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from scripts.convert_links import _extract_raw_org_slugs, replace_links_with_regex
from scripts.convert_relref_to_org_links import (
    build_slug_maps,
    convert_text,
    strip_relref_macro_defs,
)

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
LINK = "See [[Linear Algebra, Briefly][norms, and more]].\n"
MACRO = "See {{{relref(norms\\, and more,linear-algebra)}}}.\n"
NOTES = """\
* DONE Linear Algebra, Briefly
CLOSED: [2026-01-01 Thu 00:00]
:PROPERTIES:
:EXPORT_HUGO_BUNDLE: linear-algebra
:EXPORT_FILE_NAME: index
:END:
** Norms
:PROPERTIES:
:CUSTOM_ID: norms
:END:
* TODO Drafts
:LOGBOOK:
:EXPORT_FILE_NAME: not-a-post
:END:
"""


class PostFootnotes(unittest.TestCase):
    def test_named_references_stay_in_the_paragraph(self):
        # Org reads a named footnote in column one as a definition. A
        # line break before a reference can swallow the following text.
        for source in (SCRIPTS.parent / "content-org").glob("*.org"):
            with self.subTest(source=source.name):
                self.assertNotRegex(
                    source.read_text(encoding="utf-8"),
                    r"(?m)^\[fn:[\w-]+\][.,;:!?)]",
                )


class OrgLinks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.notes = self.dir / "notes.org"
        self.notes.write_text(NOTES + LINK, encoding="utf-8")

    def to_macros(self, text):
        with contextlib.redirect_stdout(io.StringIO()):
            return replace_links_with_regex(text, _extract_raw_org_slugs(self.notes)[1])

    def to_links(self, text):
        return convert_text(text, *build_slug_maps([self.notes]))

    def test_a_link_survives_the_round_trip(self):
        self.assertEqual(self.to_macros(LINK), MACRO)
        self.assertEqual(self.to_links(MACRO), (LINK, [], 1))

    def test_code_samples_stay_as_written(self):
        sample = "#+begin_src org\n" + LINK + MACRO + "#+end_src\n"
        self.assertEqual(self.to_macros(sample), sample)
        self.assertEqual(self.to_links(sample), (sample, [], 0))

    def test_links_in_quotes_and_verse_are_converted(self):
        for block in ("quote", "verse"):
            quoted = "#+begin_" + block + "\n{}#+end_" + block + "\n"
            self.assertEqual(self.to_macros(quoted.format(LINK)), quoted.format(MACRO))
            self.assertEqual(self.to_links(quoted.format(MACRO)), (quoted.format(LINK), [], 1))

    def test_only_a_property_drawer_names_a_post(self):
        slugs = {"linear algebra, briefly": "linear-algebra"}
        self.assertEqual(_extract_raw_org_slugs(self.notes)[1], slugs)
        self.assertEqual(build_slug_maps([self.notes])[0], {"linear-algebra": "Linear Algebra, Briefly"})

    def test_anchors_and_unknown_posts(self):
        self.assertEqual(self.to_links("{{{relref(norms,linear-algebra#norms)}}}"), ("[[#norms][norms]]", [], 1))
        unknown = "{{{relref(text,gone)}}}"
        self.assertEqual(self.to_links(unknown), (unknown, ["text,gone"], 0))

    def test_only_the_relref_definition_is_removed(self):
        kept = "#+macro: kbd $1\n#+begin_example\n#+macro: relref $1\n#+end_example\n"
        self.assertEqual(strip_relref_macro_defs("#+macro: relref $1\n" + kept), kept)

    def test_the_commands(self):
        run = {"check": True, "capture_output": True, "text": True, "timeout": 60}
        macros = self.dir / "macros.org"
        subprocess.run([sys.executable, SCRIPTS / "convert_links.py", self.notes, macros], **run)
        self.assertEqual(macros.read_text(encoding="utf-8"), NOTES + MACRO)
        subprocess.run(
            [sys.executable, SCRIPTS / "convert_relref_to_org_links.py", macros, "--map-from", self.notes], **run
        )
        self.assertEqual(macros.read_text(encoding="utf-8"), NOTES + LINK)
        filtered = subprocess.run(
            ["pandoc", "--from=org", "--to=org", "--filter", SCRIPTS / "convert_filter.py", self.notes], **run
        )
        self.assertIn(MACRO.strip(), filtered.stdout)


if __name__ == "__main__":
    unittest.main()
