#!/usr/bin/env python3
"""Unit tests for scripts/arxiv_trackbacks.py."""
from __future__ import annotations

import importlib.util
import os
import stat
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path
from unittest import mock

from bs4 import BeautifulSoup
from click.testing import CliRunner

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "arxiv_trackbacks.py"


def _load():
    spec = importlib.util.spec_from_file_location("arxiv_trackbacks", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules["arxiv_trackbacks"] = mod
    spec.loader.exec_module(mod)
    return mod


class TestArxivTrackbacks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load()

    def _site(self, files: dict[str, str]) -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for rel, body in files.items():
            target = root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(body, encoding="utf-8")
        return root

    def test_extract_arxiv_id_valid_and_rejected(self):
        fn = self.mod.extract_arxiv_id
        self.assertEqual(fn("https://arxiv.org/abs/2007.06090"), "2007.06090")
        self.assertEqual(fn("https://arxiv.org/abs/2007.06090v3"), "2007.06090")
        self.assertEqual(fn("https://arxiv.org/pdf/2401.12345v2.pdf"), "2401.12345")
        self.assertEqual(fn("https://arxiv.org/html/2401.12345v1"), "2401.12345")
        self.assertEqual(fn("https://arxiv.org/html/2401.12345v1/"), "2401.12345")
        self.assertEqual(fn("https://www.arxiv.org/abs/gr-qc/9712019v1"), "gr-qc/9712019")
        self.assertEqual(fn("https://export.arxiv.org/abs/math.GT/0309136"), "math.GT/0309136")
        self.assertEqual(fn("https://arxiv.org/abs/physics.chem-ph/9901001"), "physics.chem-ph/9901001")
        # Spoofed hosts, query embedding, and overlong numeric suffixes must not match.
        for bad in (
            "",
            "javascript:arxiv.org/abs/2007.06090",
            "https://notarxiv.org/abs/2007.06090",
            "https://evil.example/?u=https://arxiv.org/abs/2007.06090",
            "https://arxiv.org/abs/2007.06090123",
            "https://arxiv.org/abs/hep-th/05012345",
            "https://arxiv.org/list/hep-th/recent",
            "ftp://arxiv.org/abs/2007.06090",
        ):
            self.assertIsNone(fn(bad), f"expected None for {bad!r}")

    def test_load_log_normalizes_legacy_index_html_keys(self):
        root = self._site(
            {
                ".sent_trackbacks.log": (
                    "https://rgoswami.me/posts/alpha/index.html|2007.06090\n"
                    "https://rgoswami.me/posts/beta/|2401.12345\n"
                )
            }
        )
        keys = self.mod.load_log(root / ".sent_trackbacks.log")
        self.assertIn("https://rgoswami.me/posts/alpha/|2007.06090", keys)
        self.assertIn("https://rgoswami.me/posts/alpha/index.html|2007.06090", keys)
        self.assertIn("https://rgoswami.me/posts/beta/|2401.12345", keys)

    def test_page_filtering_canonical_url_and_article_scoping(self):
        public = self._site(
            {
                "index.html": (
                    "<article><div class='post-content'>"
                    "<a href='https://arxiv.org/abs/2007.00001'>Home</a></div></article>"
                ),
                "404.html": (
                    "<article><a href='https://arxiv.org/abs/2007.00002'>404</a></article>"
                ),
                "tags/physics/index.html": (
                    "<article><a href='https://arxiv.org/abs/2007.00003'>Tag</a></article>"
                ),
                "posts/redirect/index.html": (
                    "<head><meta http-equiv='refresh' content='0; url=/posts/real/'></head>"
                    "<article><a href='https://arxiv.org/abs/2007.00004'>Redirect</a></article>"
                ),
                "posts/draft/index.html": (
                    "<head><meta name='robots' content='noindex,nofollow'></head>"
                    "<article><a href='https://arxiv.org/abs/2007.00005'>Noindex</a></article>"
                ),
                "posts/list-like/index.html": (
                    "<main><article><a href='https://arxiv.org/abs/2007.00006'>One</a></article>"
                    "<article><a href='https://arxiv.org/abs/2007.00007'>Two</a></article></main>"
                ),
                "posts/real/index.html": (
                    "<html><head>"
                    "<title>  My\n   Real   Post  </title>"
                    "<link rel='canonical' href='https://rgoswami.me/posts/real/'>"
                    "</head><body>"
                    "<header><a href='https://arxiv.org/abs/2007.00099'>Header</a></header>"
                    "<article class='h-entry'>"
                    "<nav><a href='https://arxiv.org/abs/2007.00098'>Nav</a></nav>"
                    "<div class='post-content e-content'>"
                    "<p>First\n\t paragraph   with  <a href='https://arxiv.org/html/2401.12345v2'>paper</a>.</p>"
                    "</div>"
                    "<div class='webmentions-container'>"
                    "<a href='https://arxiv.org/abs/2007.00097'>Reply</a></div>"
                    "</article>"
                    "<footer><a href='https://arxiv.org/abs/2007.00096'>Footer</a></footer>"
                    "</body></html>"
                ),
            }
        )
        posted: list[tuple[str, str, str, str]] = []

        def fake_send(paper_id, post_url, post_title, post_excerpt, site_url, **kwargs):
            posted.append((paper_id, post_url, post_title, post_excerpt))
            return True, 200, "<response><error>0</error></response>"

        runner = CliRunner()
        log_file = public / ".sent.log"
        unverified_log = public / ".unverified.log"
        with mock.patch.object(self.mod, "send_trackback", side_effect=fake_send):
            res = runner.invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(log_file),
                    "--unverified-log",
                    str(unverified_log),
                    "--delay",
                    "0",
                ],
            )
        self.assertEqual(res.exit_code, 0, res.output)
        self.assertEqual(
            posted,
            [
                (
                    "2401.12345",
                    "https://rgoswami.me/posts/real/",
                    "My Real Post",
                    "First paragraph with paper.",
                )
            ],
        )
        self.assertEqual(
            log_file.read_text(encoding="utf-8").strip(),
            "https://rgoswami.me/posts/real/|2401.12345",
        )

    def test_legacy_log_entry_prevents_resend_of_canonical_url(self):
        public = self._site(
            {
                "posts/real/index.html": (
                    "<article><div class='post-content'>"
                    "<a href='https://arxiv.org/abs/2007.06090'>Paper</a>"
                    "</div></article>"
                ),
            }
        )
        log_file = public / ".sent.log"
        log_file.write_text(
            "https://rgoswami.me/posts/real/index.html|2007.06090\n",
            encoding="utf-8",
        )
        runner = CliRunner()
        with mock.patch.object(self.mod, "send_trackback") as send_mock:
            res = runner.invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(log_file),
                    "--unverified-log",
                    str(public / ".unverified.log"),
                    "--delay",
                    "0",
                ],
            )
        self.assertEqual(res.exit_code, 0, res.output)
        send_mock.assert_not_called()

    def test_an_accepted_trackback_leaves_the_unverified_log(self):
        settled = "https://rgoswami.me/posts/real/|2007.06090"
        waiting = "https://rgoswami.me/posts/other/|2401.12345|503|2026-12-01|busy\n"
        public = self._site(
            {
                "posts/real/index.html": (
                    "<article><div class='post-content'>"
                    "<a href='https://arxiv.org/abs/2007.06090'>Paper</a>"
                    "</div></article>"
                ),
                ".sent.log": settled + "\n",
                ".unverified.log": settled + "|503|2026-12-01|busy\n" + waiting,
            }
        )
        with mock.patch.object(self.mod, "send_trackback") as send_mock:
            res = CliRunner().invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(public / ".sent.log"),
                    "--unverified-log",
                    str(public / ".unverified.log"),
                ],
            )
        self.assertEqual(res.exit_code, 0, res.output)
        send_mock.assert_not_called()
        self.assertEqual((public / ".unverified.log").read_text(encoding="utf-8"), waiting)

    def test_unverified_dedup_cooldown_and_cleanup_on_success(self):
        public = self._site(
            {
                "posts/real/index.html": (
                    "<article><div class='post-content'>"
                    "<a href='https://arxiv.org/abs/2007.06090'>Paper</a>"
                    "</div></article>"
                ),
            }
        )
        log_file = public / ".sent.log"
        unverified_log = public / ".unverified.log"
        runner = CliRunner()

        # First run fails: recorded once with today's UTC date.
        with mock.patch.object(
            self.mod, "send_trackback", return_value=(False, 503, "busy")
        ) as send_mock:
            res1 = runner.invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(log_file),
                    "--unverified-log",
                    str(unverified_log),
                    "--retry-cooldown-days",
                    "7",
                    "--delay",
                    "0",
                ],
            )
        self.assertEqual(res1.exit_code, 0, res1.output)
        self.assertEqual(send_mock.call_count, 1)
        rows = unverified_log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(rows), 1)
        self.assertIn("https://rgoswami.me/posts/real/|2007.06090|503|", rows[0])

        # Immediate second run with 7-day cooldown must NOT retry.
        with mock.patch.object(self.mod, "send_trackback") as send_mock2:
            res2 = runner.invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(log_file),
                    "--unverified-log",
                    str(unverified_log),
                    "--retry-cooldown-days",
                    "7",
                    "--delay",
                    "0",
                ],
            )
        self.assertEqual(res2.exit_code, 0, res2.output)
        send_mock2.assert_not_called()

        # Run with cooldown=0 retries and succeeds: removes from unverified log.
        with mock.patch.object(
            self.mod,
            "send_trackback",
            return_value=(True, 200, "<response><error>0</error></response>"),
        ) as send_mock3:
            res3 = runner.invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(log_file),
                    "--unverified-log",
                    str(unverified_log),
                    "--retry-cooldown-days",
                    "0",
                    "--delay",
                    "0",
                ],
            )
        self.assertEqual(res3.exit_code, 0, res3.output)
        self.assertEqual(send_mock3.call_count, 1)
        self.assertEqual(unverified_log.read_text(encoding="utf-8").strip(), "")
        self.assertIn(
            "https://rgoswami.me/posts/real/|2007.06090",
            log_file.read_text(encoding="utf-8"),
        )

    def test_is_in_cooldown_boundaries(self):
        fn = self.mod.is_in_cooldown
        today = date(2026, 12, 21)
        self.assertTrue(fn("2026-12-21", today=today, cooldown_days=7))
        self.assertTrue(fn("2026-12-15", today=today, cooldown_days=7))
        self.assertFalse(fn("2026-12-14", today=today, cooldown_days=7))
        self.assertFalse(fn("", today=today, cooldown_days=7))
        self.assertFalse(fn("2026-12-21", today=today, cooldown_days=0))

    def test_invalid_site_url_raises_click_error(self):
        public = self._site({"posts/a/index.html": "<article></article>"})
        runner = CliRunner()
        res = runner.invoke(
            self.mod.main,
            ["--site-url", "ftp://rgoswami.me", "--public-dir", str(public)],
        )
        self.assertNotEqual(res.exit_code, 0)
        self.assertIn("site_url must be a valid", res.output)

    def test_send_trackback_timeout_and_xml_validation(self):
        captured: dict[str, object] = {}

        class FakeResp:
            def __init__(self, status_code: int, text: str):
                self.status_code = status_code
                self.text = text

        class FakeSession:
            def __init__(self, resp):
                self.resp = resp

            def post(self, url, data=None, headers=None, timeout=None):
                captured["url"] = url
                captured["timeout"] = timeout
                return self.resp

        ok, status, _ = self.mod.send_trackback(
            "2007.06090",
            "https://rgoswami.me/posts/a/",
            "Title",
            "Excerpt",
            "https://rgoswami.me",
            session=FakeSession(FakeResp(200, "<response><error>0</error></response>")),
        )
        self.assertTrue(ok)
        self.assertEqual(status, 200)
        self.assertEqual(captured["timeout"], (5, 15))

        for bad_body in (
            "",
            "<html>ok</html>",
            "<response><error>1</error><message>denied</message></response>",
            "<response><error>0</error><error>1</error></response>",
        ):
            ok_bad, _, _ = self.mod.send_trackback(
                "2007.06090",
                "https://rgoswami.me/posts/a/",
                "Title",
                "Excerpt",
                "https://rgoswami.me",
                session=FakeSession(FakeResp(200, bad_body)),
            )
            self.assertFalse(ok_bad, f"expected False for {bad_body!r}")

    def test_canonical_ignores_off_origin_canonical_link(self):
        public = self._site({"posts/a/index.html": ""})
        soup = BeautifulSoup(
            "<html><head><link rel='canonical' href='https://evil.example/x/'></head></html>",
            "html.parser",
        )
        self.assertEqual(
            self.mod.canonical_post_url(
                "https://rgoswami.me", public / "posts/a/index.html", public, soup
            ),
            "https://rgoswami.me/posts/a/",
        )

    def test_sibling_webmention_articles_do_not_skip_primary_post(self):
        public = self._site(
            {
                "posts/with-mentions/index.html": (
                    "<html><head><title>Post With Webmentions</title>"
                    "<link rel='canonical' href='https://rgoswami.me/posts/with-mentions/'>"
                    "</head><body>"
                    "<main>"
                    "<article class='h-entry'>"
                    "<div class='post-content e-content'>"
                    "<p>Discussion of <a href='https://arxiv.org/abs/2401.12345'>our paper</a>.</p>"
                    "</div>"
                    "</article>"
                    "<section class='webmentions-container'>"
                    "<article class='webmention h-cite'>"
                    "<p>Reply mentioning <a href='https://arxiv.org/abs/2007.06090'>other paper</a>.</p>"
                    "</article>"
                    "<article class='reply-item'>"
                    "<p>Nested container reply <a href='https://arxiv.org/abs/1901.00001'>ignored</a>.</p>"
                    "</article>"
                    "</section>"
                    "</main></body></html>"
                ),
            }
        )
        posted: list[tuple[str, str]] = []

        def fake_send(paper_id, post_url, post_title, post_excerpt, site_url, **kwargs):
            posted.append((paper_id, post_url))
            return True, 200, "<response><error>0</error></response>"

        runner = CliRunner()
        with mock.patch.object(self.mod, "send_trackback", side_effect=fake_send):
            res = runner.invoke(
                self.mod.main,
                [
                    "--site-url",
                    "https://rgoswami.me",
                    "--public-dir",
                    str(public),
                    "--log-file",
                    str(public / ".sent.log"),
                    "--unverified-log",
                    str(public / ".unverified.log"),
                    "--delay",
                    "0",
                ],
            )
        self.assertEqual(res.exit_code, 0, res.output)
        self.assertEqual(
            posted,
            [("2401.12345", "https://rgoswami.me/posts/with-mentions/")],
        )

    def test_save_unverified_preserves_existing_permissions(self):
        root = self._site({".unverified.log": ""})
        log_file = root / ".unverified.log"
        os.chmod(log_file, 0o644)
        self.mod.save_unverified(
            log_file,
            {
                "https://rgoswami.me/posts/a/|2007.06090": (
                    "https://rgoswami.me/posts/a/",
                    "2007.06090",
                    "503",
                    "2026-12-21",
                    "busy",
                )
            },
        )
        self.assertEqual(stat.S_IMODE(log_file.stat().st_mode), 0o644)


if __name__ == "__main__":
    sys.path.insert(0, str(ROOT / "scripts"))
    unittest.main(verbosity=2)
