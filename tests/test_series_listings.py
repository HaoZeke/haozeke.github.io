import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("manual", ROOT / "repro/f2py-series/manual.py")
manual = importlib.util.module_from_spec(spec)
spec.loader.exec_module(manual)


class SeriesListings(unittest.TestCase):
    def test_keyword_lines_after_name(self):
        for keywords in (
            "",
            "#+attr_html: :title main.f90\n",
            "#+caption: Text\n#+attr_html: :title main.f90\n",
        ):
            with self.subTest(keywords=keywords), tempfile.TemporaryDirectory() as tmp:
                org = f"#+name: main-source\n{keywords}#+begin_src f90\nend\n#+end_src\n"
                Path(tmp, "all-posts.org").write_text(org, encoding="utf-8")
                Path(tmp, "f2py-inheritance-operators.org").write_text("", encoding="utf-8")
                self.assertEqual(manual.listings(Path(tmp))("main-source"), "end\n")

    def test_every_group_finds_its_listings(self):
        get = manual.listings(ROOT / "content-org")
        for group in manual.groups:
            with self.subTest(group=group.__name__), patch.object(manual, "Example") as example:
                example.return_value.run.return_value = "0 1 1 2 3 5 8"
                group(None, get)


if __name__ == "__main__":
    unittest.main()
