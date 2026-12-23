#!/usr/bin/env python3
"""Unit checks for the packages catalog (stdlib unittest)."""
from __future__ import annotations

import contextlib
import copy
import importlib.util
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "data" / "packages.yaml"


def _load_script(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / f"{name}.py")
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class TestPackagesCatalog(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load_script("check_packages_catalog")
        cls.data = cls.mod.load_catalog(CATALOG)

    def _fresh_data(self):
        return copy.deepcopy(self.data)

    def test_catalog_file_exists(self):
        self.assertTrue(CATALOG.is_file(), f"missing {CATALOG}")

    def test_required_ecosystems_present(self):
        ids = {e["id"] for e in self.data["ecosystems"]}
        for req in self.mod.REQUIRED_ECOSYSTEMS:
            self.assertIn(req, ids)

    def test_each_ecosystem_has_package_with_name_and_url(self):
        for eco in self.data["ecosystems"]:
            pkgs = eco["packages"]
            self.assertGreaterEqual(len(pkgs), 1, eco["id"])
            for pkg in pkgs:
                self.assertTrue(pkg.get("name"), eco["id"])
                self.assertTrue(pkg.get("registry_url"), pkg.get("name"))

    def test_validate_clean(self):
        errors = self.mod.validate(self.data)
        self.assertEqual(errors, [], msg="\n".join(errors))

    def test_main_exit_zero(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            self.assertEqual(self.mod.main([str(CATALOG)]), 0)

    def test_registry_hosts_match_ecosystem(self):
        for eco in self.data["ecosystems"]:
            for pkg in eco["packages"]:
                self.assertTrue(
                    self.mod.host_ok(eco["id"], pkg["registry_url"]),
                    f"{eco['id']}/{pkg['name']}: {pkg['registry_url']}",
                )

    def test_invalid_ecosystem_urls_rejected_and_case_insensitive_scheme_allowed(self):
        # Case-insensitive http(s) scheme should pass
        ok_data = self._fresh_data()
        ok_data["ecosystems"][0]["packages"][0]["registry_url"] = (
            "HTTPS://AUR.ARCHLINUX.ORG/packages/bless-cli"
        )
        self.assertEqual(self.mod.validate(ok_data), [])

        bad_urls = [
            123,
            "",
            "ftp://aur.archlinux.org/packages/bless-cli",
            "javascript:alert(1)",
            "https://user@aur.archlinux.org/packages/bless-cli",
            "https://u:p@aur.archlinux.org/packages/bless-cli",
            "https://[::1/packages/bless-cli",
            "https://aur.archlinux.org:notaport/packages/bless-cli",
            "https://evil.example/packages/bless-cli",
        ]
        for bad in bad_urls:
            with self.subTest(bad=bad):
                data = self._fresh_data()
                data["ecosystems"][0]["packages"][0]["registry_url"] = bad
                errors = self.mod.validate(data)
                self.assertTrue(errors, f"expected error for {bad!r}")

        # Optional URL fields on packages and ecosystems are also validated
        data = self._fresh_data()
        data["ecosystems"][0]["packages"][0]["homepage"] = "https://user@example.com/"
        self.assertTrue(self.mod.validate(data))

    def test_invalid_notables_and_retired_urls_rejected(self):
        for bad in [
            None,
            42,
            "ftp://github.com/org/repo",
            "https://user@github.com/org/repo",
            "https://[::1/org/repo",
        ]:
            with self.subTest(section="notables", bad=bad):
                data = self._fresh_data()
                data["upstream"]["notables"][0]["url"] = bad
                errors = self.mod.validate(data)
                self.assertTrue(
                    any("upstream.notables[0].url" in e for e in errors),
                    errors,
                )

            with self.subTest(section="retired", bad=bad):
                data = self._fresh_data()
                data["retired"]["registries"][0]["packages"][0]["registry_url"] = bad
                errors = self.mod.validate(data)
                self.assertTrue(
                    any("retired[nixpkgs]" in e and "registry_url" in e for e in errors),
                    errors,
                )

    def test_non_string_and_duplicate_ecosystem_ids_rejected(self):
        data = self._fresh_data()
        data["ecosystems"][0]["id"] = 123
        errors = self.mod.validate(data)
        self.assertTrue(any("id" in e for e in errors), errors)

        dup = self._fresh_data()
        dup["ecosystems"].append(copy.deepcopy(dup["ecosystems"][0]))
        errors = self.mod.validate(dup)
        self.assertTrue(any("duplicate ecosystem id" in e for e in errors), errors)

    def test_duplicate_package_names_within_ecosystem_rejected(self):
        data = self._fresh_data()
        pkg = copy.deepcopy(data["ecosystems"][0]["packages"][0])
        data["ecosystems"][0]["packages"].append(pkg)
        errors = self.mod.validate(data)
        self.assertTrue(any("duplicate package name" in e for e in errors), errors)

        # Case-insensitive duplicate within the same ecosystem
        data_ci = self._fresh_data()
        pkg_ci = copy.deepcopy(data_ci["ecosystems"][0]["packages"][0])
        pkg_ci["name"] = pkg_ci["name"].upper()
        data_ci["ecosystems"][0]["packages"].append(pkg_ci)
        errors_ci = self.mod.validate(data_ci)
        self.assertTrue(any("duplicate package name" in e for e in errors_ci), errors_ci)

    def test_bool_rejected_as_int(self):
        for field in ("total", "org_count"):
            for value in (True, False):
                with self.subTest(field=field, value=value):
                    data = self._fresh_data()
                    data["upstream"][field] = value
                    errors = self.mod.validate(data)
                    self.assertTrue(
                        any(f"upstream.{field}" in e for e in errors),
                        errors,
                    )

    def test_notables_must_be_in_the_public_export(self):
        named = self.data["upstream"]["notables"]
        self.assertEqual(self.mod.check_notables(self.data, {"notables": named}), [])
        errors = self.mod.check_notables(self.data, {"notables": named[1:]})
        self.assertEqual(len(errors), 1)
        self.assertIn(named[0]["name"], errors[0])

    def test_figures_must_be_those_of_the_public_export(self):
        upstream = {"updated": "2026-10-05", "total": 6, "org_count": 2, "forge_count": 1}
        export = {"generated": "2026-10-05", "total": 6, "org_count": 2, "forge_count": 1}
        self.assertEqual(self.mod.check_figures({"upstream": upstream}, export), [])
        for field in upstream:
            with self.subTest(field=field):
                errors = self.mod.check_figures({"upstream": {**upstream, field: None}}, export)
                self.assertEqual(len(errors), 1)
                self.assertIn(f"upstream.{field}", errors[0])

    def test_the_public_export_names_no_owner_without_a_public_repository(self):
        owners = [{"org": "open", "repos": [{"name": "tool"}]}, {"org": "closed", "count": 2, "repos": []}]
        self.assertEqual(self.mod.check_owners({"forges": [{"orgs": owners[:1]}]}), [])
        errors = self.mod.check_owners({"forges": [{"orgs": owners}]})
        self.assertEqual(len(errors), 1)
        self.assertIn("names 1 owner", errors[0])
        self.assertNotIn("closed", errors[0])

    def test_cli_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            err_buf = io.StringIO()
            out_buf = io.StringIO()

            # Exit 1: syntactically valid YAML that fails schema validation
            invalid_catalog = root / "invalid.yaml"
            invalid_catalog.write_text("ecosystems: []\n", encoding="utf-8")
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(self.mod.main([str(invalid_catalog)]), 1)

            # Exit 2: missing catalog file
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(self.mod.main([str(root / "missing.yaml")]), 2)

            # Exit 2: malformed YAML
            broken_yaml = root / "broken.yaml"
            broken_yaml.write_text("ecosystems:\n  - [\n", encoding="utf-8")
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(self.mod.main([str(broken_yaml)]), 2)

            # Exit 2: non-mapping YAML root
            list_yaml = root / "list.yaml"
            list_yaml.write_text("- item\n", encoding="utf-8")
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(self.mod.main([str(list_yaml)]), 2)

            # Argparse exit 2 on unexpected extra arguments
            with contextlib.redirect_stderr(err_buf):
                with self.assertRaises(SystemExit) as cm:
                    self.mod.main([str(CATALOG), "extra"])
            self.assertEqual(cm.exception.code, 2)

            # Argparse exit 0 on --help
            with contextlib.redirect_stdout(out_buf):
                with self.assertRaises(SystemExit) as cm:
                    self.mod.main(["--help"])
            self.assertEqual(cm.exception.code, 0)


class TestCranScan(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load_script("scan_package_registries")

    def _scan(self, payload):
        with mock.patch.object(self.mod, "http_json", return_value=payload) as http_json:
            return self.mod.scan_cran(), http_json.call_args

    def test_finds_the_maintainer_in_the_latest_releases(self):
        found, call = self._scan(
            {
                "fastMatMR": {"Maintainer": "Rohit Goswami <rgoswami@ieee.org>"},
                "byAddress": {"Authors@R": 'person("R", "G", email = "rgoswami@ieee.org")'},
                "other": {"Maintainer": "Someone Else <else@example.org>", "Author": None},
            }
        )
        self.assertEqual(found, {"fastmatmr", "byaddress"})
        # The endpoint with every version of every package is over 350 MB.
        self.assertTrue(call.args[0].endswith("/-/latest"), call.args[0])

    def test_an_error_reply_is_not_an_empty_registry(self):
        with self.assertRaises(RuntimeError):
            self._scan({"error": "not_found", "reason": "missing"})


class TestDriftIssue(unittest.TestCase):
    """What a scan does with the issue about drift. A stand-in for gh writes down its calls."""

    GH = """#!/bin/sh
case $3 in [0-9]*) number=" $3" ;; *) number= ;; esac
echo "$1 $2$number" >> "$GH_CALLS"
if [ "$1 $2" = "issue list" ]; then echo "$GH_ISSUES"; fi
"""

    @classmethod
    def setUpClass(cls):
        cls.mod = _load_script("scan_package_registries")

    def _scan(self, report, issues="[]", args=("--open-issue",)):
        report = {"ecosystems": {}, "drift": False, "errors": {}, **report}
        with tempfile.TemporaryDirectory() as tmp:
            calls = Path(tmp) / "calls"
            calls.touch()
            gh = Path(tmp) / "gh"
            gh.write_text(self.GH, encoding="utf-8")
            gh.chmod(0o755)
            env = {
                "PATH": os.pathsep.join([tmp, os.environ["PATH"]]),
                "GH_CALLS": str(calls),
                "GH_ISSUES": issues,
            }
            with (
                mock.patch.dict(os.environ, env),
                mock.patch.object(self.mod, "run_scans", return_value=report),
                contextlib.redirect_stdout(io.StringIO()),
                contextlib.redirect_stderr(io.StringIO()),
            ):
                code = self.mod.main([*args, "--repo", "ada/site"])
            return code, calls.read_text(encoding="utf-8").splitlines()

    def test_the_issue_is_open_as_long_as_there_is_drift(self):
        ours = f'[{{"number": 7, "title": "{self.mod.ISSUE_TITLE}"}}]'
        other = '[{"number": 8, "title": "Something else"}]'
        drift = {"drift": True, "ecosystems": {"crates": {"missing_from_catalog": ["new"]}}}
        create = ["issue list", "label create", "issue create"]
        cases = [
            ("drift opens an issue", drift, "[]", (1, create)),
            ("another issue does not count", drift, other, (1, create)),
            ("drift is added to the open issue", drift, ours, (1, ["issue list", "issue comment 7"])),
            ("no drift closes it", {}, ours, (0, ["issue list", "issue close 7"])),
            ("no drift and no issue", {}, "[]", (0, ["issue list"])),
            ("another issue stays open", {}, other, (0, ["issue list"])),
        ]
        for name, report, issues, expected in cases:
            with self.subTest(name):
                self.assertEqual(self._scan(report, issues), expected)

    def test_a_scan_that_did_not_see_everything_leaves_the_issue_alone(self):
        failed = {"errors": {"crates": "HTTP 503"}}
        skipped = {"ecosystems": {"retired/nixpkgs": {"ok": True, "skipped": True}}}
        self.assertEqual(self._scan(failed), (2, []))
        self.assertEqual(self._scan(skipped), (0, []))
        self.assertEqual(self._scan({}, args=()), (0, []))


if __name__ == "__main__":
    # Prefer repo-local import path
    sys.path.insert(0, str(ROOT / "scripts"))
    unittest.main(verbosity=2)
