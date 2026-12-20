import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts.check_post_code import check, check_html, check_ref, read_refs, resolve, validate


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
            path.write_text(template)
            rows = {"one": self.row}
            self.assertTrue(check(rows, root))
            path.write_text(template + template.replace("TODO", "DONE"))
            self.assertEqual(check(rows, root), [])
            path.write_text(template.replace("TODO", "DONE") * 2)
            self.assertTrue(check(rows, root))
            path.write_text("** DONE Nested\n:PROPERTIES:\n:EXPORT_HUGO_BUNDLE: one\n"
                            ":EXPORT_FILE_NAME: index\n:END:\n")
            self.assertEqual(check(rows, root), [])
            self.assertTrue(check(rows, root, site=root))

    @patch("scripts.check_post_code.subprocess.run")
    def test_ls_remote_requests_peeled_tags(self, run):
        name = "refs/tags/post/one"
        run.return_value.stdout = f"{'c' * 40}\t{name}\n{self.sha}\t{name}^{{}}\n"
        refs = read_refs("https://github.com/HaoZeke/numpy", {name})
        self.assertIn(name + "^{}", run.call_args.args[0])
        self.assertEqual(resolve(refs, name), self.sha)

    def test_standalone_export_and_checkout(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "post.Rorg"
            text = "#+EXPORT_FILE_NAME: one.md\n#+hugo_draft: true\n* Notes\n"
            path.write_text(text)
            rows = {"one": self.row}
            self.assertTrue(check(rows, root))
            path.write_text(text.replace("true", "false"))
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
