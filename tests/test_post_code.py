import contextlib
import io
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from scripts.check_post_code import (
    check,
    check_html,
    check_ref,
    check_tree,
    main,
    published,
    read_refs,
    resolve,
    validate,
)


class PostCode(unittest.TestCase):
    sha = "abcde012" * 5
    row = {"repository": "HaoZeke/numpy", "ref": "post/one", "kind": "tag",
           "commit": sha, "path": "numpy/f2py", "submodules": True}

    def test_annotated_and_lightweight_tags(self):
        name = "refs/tags/post/one"
        self.assertEqual(resolve({name: self.sha}, name), self.sha)
        refs = {name: "a" * 40, name + "^{}": self.sha}
        self.assertEqual(resolve(refs, name), self.sha)
        check_ref(self.row, refs)
        with self.assertRaisesRegex(ValueError, "points to"):
            check_ref(self.row, {name: "b" * 40})
        with self.assertRaisesRegex(ValueError, "missing"):
            check_ref(self.row, {"refs/heads/post/one": self.sha})

    def test_moving_branch_keeps_pin(self):
        row = dict(self.row, kind="branch")
        check_ref(row, {"refs/heads/post/one": "c" * 40})
        self.assertEqual(row["commit"], self.sha)

    def test_prose_does_not_become_shell_syntax(self):
        for change in [
            {"repository": "owner/thing;echo"}, {"repository": "owner/-P"},
            {"repository": "other.host/org/repo"}, {"host": "my/site"},
            {"commit": self.sha[:9]}, {"path": "docs/../dir"}, {"path": "/etc"},
            {"submodules": "true"}, {"kind": "commit"}, {"kind": "version"},
            {"ref": "../bad"}, {"ref": "post/foo^{}"}, {"ref": "one.lock"},
            {"ref": "foo\nbar"}, {"ref": 5}, {"unknown": True},
        ]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                validate("example", {**self.row, **change})
        validate("example", {"repository": "org/name", "kind": "commit", "commit": self.sha})

    def test_org_requires_a_unique_published_page(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "posts.org"
            template = "* TODO Some title\n:PROPERTIES:\n:EXPORT_FILE_NAME: one\n:END:\n"
            path.write_text(template, encoding="utf-8")
            rows = {"one": self.row}
            self.assertTrue(check(rows, root))
            path.write_text(template + template.replace("TODO", "DONE"), encoding="utf-8")
            self.assertEqual(check(rows, root), [])
            path.write_text(template.replace("TODO", "DONE") * 2, encoding="utf-8")
            self.assertTrue(check(rows, root))
            path.write_text(
                "** DONE Nested\n:PROPERTIES:\n:EXPORT_HUGO_BUNDLE: one\n"
                ":EXPORT_FILE_NAME: index\n:END:\n",
                encoding="utf-8",
            )
            self.assertEqual(check(rows, root), [])
            self.assertTrue(check(rows, root, site=root))

    @patch("scripts.check_post_code.subprocess.run")
    def test_ls_remote_requests_peeled_tags(self, run):
        name = "refs/tags/post/one"
        run.return_value.stdout = f"{'c' * 40}\t{name}\n{self.sha}\t{name}^{{}}\n"
        refs = read_refs("https://github.com/HaoZeke/numpy", {name})
        cmd = run.call_args.args[0]
        self.assertIn(name + "^{}", cmd)
        self.assertEqual(cmd[cmd.index("--") + 1], "https://github.com/HaoZeke/numpy.git")
        self.assertEqual(resolve(refs, name), self.sha)

    @patch("scripts.check_post_code.time.sleep")
    @patch("scripts.check_post_code.subprocess.run")
    def test_read_refs_empty_retries_and_errors(self, run, _sleep):
        self.assertEqual(read_refs("https://github.com/HaoZeke/numpy", set()), {})
        run.assert_not_called()

        name = "refs/tags/post/one"
        ok_res = MagicMock()
        ok_res.stdout = f"{self.sha}\t{name}\n"
        run.side_effect = [
            subprocess.CalledProcessError(128, ["git"]),
            subprocess.TimeoutExpired(["git"], 60),
            ok_res,
        ]
        self.assertEqual(
            read_refs("https://github.com/HaoZeke/numpy", {name}),
            {name: self.sha},
        )
        self.assertEqual(run.call_count, 3)

        run.reset_mock()
        run.side_effect = subprocess.TimeoutExpired(["git"], 60)
        with self.assertRaises(subprocess.TimeoutExpired):
            read_refs("https://github.com/HaoZeke/numpy", {name})
        self.assertEqual(run.call_count, 3)

        run.reset_mock()
        bad_res = MagicMock()
        bad_res.stdout = f"{self.sha} {name}\n"
        run.side_effect = [bad_res]
        with self.assertRaisesRegex(ValueError, "unexpected git ls-remote output"):
            read_refs("https://github.com/HaoZeke/numpy", {name})

    @patch("scripts.check_post_code.subprocess.run")
    def test_check_tree_validates_sha_locally(self, run):
        with self.assertRaisesRegex(ValueError, "40 lowercase hexadecimal"):
            check_tree({"commit": "--bad-flag"}, Path("."))
        run.assert_not_called()

    def test_check_catches_subprocess_error_per_repo(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "posts.org").write_text(
                "* DONE First\n:PROPERTIES:\n:EXPORT_FILE_NAME: one\n:END:\n"
                "* DONE Second\n:PROPERTIES:\n:EXPORT_FILE_NAME: two\n:END:\n",
                encoding="utf-8",
            )
            rows = {
                "one": self.row,
                "two": {
                    "repository": "HaoZeke/other",
                    "ref": "v1.0.0",
                    "kind": "tag",
                    "commit": self.sha,
                },
            }

            def fake_read_refs(repo, names):
                if repo.endswith("/numpy"):
                    raise subprocess.CalledProcessError(128, ["git"])
                return {"refs/tags/v1.0.0": self.sha}

            with patch("scripts.check_post_code.read_refs", side_effect=fake_read_refs):
                errors = check(rows, root, remote=True)
            self.assertEqual(len(errors), 1)
            self.assertIn("https://github.com/HaoZeke/numpy", errors[0])

    def test_published_ignores_logbook_and_drawerless_done_headings(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "posts.org").write_text(
                "* DONE Logbook Only\n"
                ":LOGBOOK:\n"
                "- State \"DONE\" from \"TODO\" [2026-01-01 Thu 00:00]\n"
                ":EXPORT_FILE_NAME: logbook-slug\n"
                ":END:\n"
                "* DONE Body Example Without Drawer\n"
                "Prose before an example block.\n"
                "#+begin_example\n"
                ":PROPERTIES:\n"
                ":EXPORT_FILE_NAME: body-slug\n"
                ":END:\n"
                "#+end_example\n"
                "* DONE Real Published Post\n"
                "CLOSED: [2026-01-01 Thu 00:00]\n"
                ":PROPERTIES:\n"
                ":EXPORT_FILE_NAME: real-slug\n"
                ":END:\n",
                encoding="utf-8",
            )
            counts = published(root)
            self.assertEqual(counts["logbook-slug"], 0)
            self.assertEqual(counts["body-slug"], 0)
            self.assertEqual(counts["real-slug"], 1)

    def test_published_excludes_tmp_dir(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tmp_dir = root / "tmp"
            tmp_dir.mkdir()
            (tmp_dir / "scratch.org").write_text(
                "* DONE Scratch\n:PROPERTIES:\n:EXPORT_FILE_NAME: scratch-post\n:END:\n",
                encoding="utf-8",
            )
            cards_dir = root / "tmpCards"
            cards_dir.mkdir()
            (cards_dir / "card.org").write_text(
                "* DONE Card\n:PROPERTIES:\n:EXPORT_FILE_NAME: card-post\n:END:\n",
                encoding="utf-8",
            )
            counts = published(root)
            self.assertEqual(counts["scratch-post"], 0)
            self.assertEqual(counts["card-post"], 1)

    def test_standalone_export_and_checkout(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "post.Rorg"
            text = "#+EXPORT_FILE_NAME: one.md\n#+hugo_draft: true\n* Notes\n"
            path.write_text(text, encoding="utf-8")
            rows = {"one": self.row}
            self.assertTrue(check(rows, root))
            path.write_text(text.replace("true", "false"), encoding="utf-8")
            self.assertEqual(check(rows, root), [])
            self.assertTrue(check(rows, root, checkouts={"bad_url": root}))
            checkouts = {"https://github.com/HaoZeke/numpy": root}
            with patch("scripts.check_post_code.subprocess.run") as run:
                run.return_value.returncode = 0
                run.return_value.stdout = "commit"
                self.assertIn("to be a tree", check(rows, root, checkouts=checkouts)[0])
                self.assertEqual(run.call_args.args[0][-1], self.sha + ":numpy/f2py")
                run.return_value.returncode = 1
                self.assertIn("to be a commit", check(rows, root, checkouts=checkouts)[0])

    def test_main_exit_codes_and_duplicate_checkout(self):
        # Duplicate --checkout URL returns exit 2 cleanly without parser.error
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = main([
                "--checkout", "https://github.com/HaoZeke/numpy", "/a",
                "--checkout", "https://github.com/HaoZeke/numpy", "/b",
            ])
        self.assertEqual(code, 2)
        self.assertIn("duplicate --checkout", err.getvalue())

        # --resolve validates slug before invoking read_refs
        err = io.StringIO()
        with patch("scripts.check_post_code.read_refs") as mock_refs:
            with contextlib.redirect_stderr(err):
                code = main(["--resolve", "../bad", "HaoZeke/numpy", "tag", "v1.0"])
        self.assertEqual(code, 2)
        mock_refs.assert_not_called()

        # --resolve success returns 0; subprocess failure returns 2
        out = io.StringIO()
        with patch("scripts.check_post_code.read_refs", return_value={"refs/tags/v1.0": self.sha}):
            with contextlib.redirect_stdout(out):
                code = main(["--resolve", "good-slug", "HaoZeke/numpy", "tag", "v1.0"])
        self.assertEqual(code, 0)
        self.assertIn('["good-slug"]', out.getvalue())

        err = io.StringIO()
        with patch(
            "scripts.check_post_code.read_refs",
            side_effect=subprocess.CalledProcessError(128, ["git"]),
        ):
            with contextlib.redirect_stderr(err):
                code = main(["--resolve", "good-slug", "HaoZeke/numpy", "tag", "v1.0"])
        self.assertEqual(code, 2)
        self.assertTrue(err.getvalue().strip())

        # Normal main() runs: exit 0 (ok), exit 1 (check error), exit 2 (missing config)
        with tempfile.TemporaryDirectory() as tmp:
            fake_root = Path(tmp)
            err = io.StringIO()
            with patch("scripts.check_post_code.ROOT", fake_root):
                with contextlib.redirect_stderr(err):
                    self.assertEqual(main([]), 2)

            (fake_root / "data").mkdir()
            (fake_root / "content-org").mkdir()
            (fake_root / "data" / "post_code.toml").write_text(
                f'[one]\nrepository = "HaoZeke/numpy"\nkind = "commit"\ncommit = "{self.sha}"\n',
                encoding="utf-8",
            )
            err = io.StringIO()
            with patch("scripts.check_post_code.ROOT", fake_root):
                with contextlib.redirect_stderr(err):
                    self.assertEqual(main([]), 1)
            self.assertIn("one", err.getvalue())

            (fake_root / "content-org" / "posts.org").write_text(
                "* DONE One\n:PROPERTIES:\n:EXPORT_FILE_NAME: one\n:END:\n",
                encoding="utf-8",
            )
            out = io.StringIO()
            with patch("scripts.check_post_code.ROOT", fake_root):
                with contextlib.redirect_stdout(out):
                    self.assertEqual(main([]), 0)

    def test_rendered_panel(self):
        row = dict(self.row, host="gitlab.com", repository="org/group/numpy")
        validate("one", row)
        repo = "https://gitlab.com/org/group/numpy"
        html = f"""<aside data-code-commit={self.sha}>
        <a href="{repo}/-/tree/{self.sha}/numpy/f2py">Source</a>
        <a href="{repo}/-/tree/post/one">Tag</a>
        <a href="{repo}/-/commit/{self.sha}">Revision</a>
        <pre><code data-code-checkout>git clone --filter=blob:none {repo}.git
cd numpy
git switch --detach {self.sha}
git submodule update --init --recursive</code></pre></aside>"""
        check_html(html, row)
        for broken in [html * 2, html.replace("cd numpy", "cd foo"),
                       html.replace("/-/tree", "/tree"), html.replace(self.sha, "a" * 40),
                       html.replace("--recursive", "")]:
            with self.assertRaises(ValueError):
                check_html(broken, row)


if __name__ == "__main__":
    unittest.main()
