#!/usr/bin/env python3
"""Unit tests for scripts/refresh_package_versions.py.

Network calls are stubbed. The rewriter is checked byte-for-byte: a version
change touches only that line, quotes stay, ``updated:`` moves only when a
version changes, and a failed lookup leaves the file alone.
"""
from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "refresh_package_versions.py"

ONE = """\
# comment stays
updated: '2026-10-05'
title: T
intro: Leave this alone.
ecosystems:
- id: pypi
  name: PyPI
  packages:
  - name: alpha
    # keep this comment
    version: 1.0.0  # pin alpha
    summary: Alpha stays nearby.
    registry_url: https://pypi.org/project/alpha/
  - name: beta
    version: 1.0.0
    summary: Beta unchanged.
    registry_url: https://pypi.org/project/beta/

retired:
  packages:
  - name: alpha
    version: 9.9.9
    summary: Retired alpha.
    registry_url: https://example.invalid/alpha
"""

QUOTES = """\
# keep header
updated: '2026-10-05'
title: T
ecosystems:
- id: pypi
  name: PyPI
  packages:
  - name: quoted
    version: '0.2'  # sq
    summary: 'Has a colon: yes.'
    registry_url: https://pypi.org/project/quoted/
  - name: double
    version: "1.5"  # dbl
    summary: Double quoted version.
    registry_url: https://pypi.org/project/double/
  - name: plain
    version: 1.0.0
    summary: Plain version.
    registry_url: https://pypi.org/project/plain/
"""

ENDPOINTS = """\
updated: '2026-10-05'
title: T
ecosystems:
- id: aur
  name: AUR
  packages:
  - name: bless-cli
    version: 0.2.0-1
    summary: A.
    registry_url: https://aur.archlinux.org/packages/bless-cli
- id: conda-forge
  name: conda-forge
  packages:
  - name: anneal
    version: 0.9.0
    summary: A.
    registry_url: https://prefix.dev/channels/conda-forge/packages/anneal
- id: pypi
  name: PyPI
  packages:
  - name: anneal
    version: 0.9.0
    summary: A.
    registry_url: https://pypi.org/project/anneal/
- id: crates
  name: crates.io
  packages:
  - name: bless
    version: 0.4.0
    summary: A.
    registry_url: https://crates.io/crates/bless
- id: spack
  name: Spack
  packages:
  - name: eigen
    version: 3.4.0
    summary: A.
    registry_url: https://packages.spack.io/package.html?name=eigen
- id: melpa
  name: MELPA
  packages:
  - name: lammps-mode
    version: 20200101
    summary: A.
    registry_url: https://melpa.org/#/lammps-mode
- id: containers
  name: Containers
  packages:
  - name: haozeke/vpn-proxyjump
    version: 1469 pulls
    summary: A.
    registry_url: https://hub.docker.com/r/haozeke/vpn-proxyjump
- id: cran
  name: CRAN
  packages:
  - name: fastMatMR
    version: 1.2.8
    summary: A.
    registry_url: https://cran.r-project.org/package=fastMatMR
- id: ropensci
  name: rOpenSci
  packages:
  - name: fastMatMR
    version: 1.2.8
    summary: A.
    registry_url: https://docs.ropensci.org/fastMatMR/
"""

AUR = """\
updated: '2026-10-05'
title: T
ecosystems:
- id: aur
  name: AUR
  packages:
  - name: bless-cli
    version: 0.2.0-1
    summary: A.
    registry_url: https://aur.archlinux.org/packages/bless-cli
  - name: d-seams
    version: 2.0.1-1
    summary: A.
    registry_url: https://aur.archlinux.org/packages/d-seams
  - name: eon
    version: 2.16.0-1
    summary: A.
    registry_url: https://aur.archlinux.org/packages/eon
"""


def _load():
    spec = importlib.util.spec_from_file_location("refresh_package_versions", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules["refresh_package_versions"] = mod
    spec.loader.exec_module(mod)
    return mod


def _pypi_fake(versions: dict[str, str]):
    def fake(url, timeout=15.0):
        for name, ver in versions.items():
            if url.endswith(f"/{name}/json"):
                return {"info": {"version": ver}}
        raise AssertionError(url)

    return fake


class TestRefreshPackageVersions(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load()

    def _refresh(self, text, fake, today):
        with (
            mock.patch.object(self.mod, "http_json", fake),
            mock.patch.object(self.mod.time, "sleep"),
        ):
            return self.mod.refresh_text(text, today=today)

    def _run(self, args, fake):
        out, err = io.StringIO(), io.StringIO()
        with (
            mock.patch.object(self.mod, "http_json", fake),
            mock.patch.object(self.mod.time, "sleep"),
            contextlib.redirect_stdout(out),
            contextlib.redirect_stderr(err),
        ):
            rc = self.mod.main(args)
        return rc, out.getvalue(), err.getvalue()

    def _catalog(self, text: str) -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path = Path(tmp.name) / "packages.yaml"
        path.write_text(text, encoding="utf-8")
        return path

    def test_version_change_touches_only_that_line(self):
        # today matches the file, so ``updated:`` must not move either.
        result = self._refresh(
            ONE,
            _pypi_fake({"alpha": "2.0.0", "beta": "1.0.0"}),
            "2026-10-05",
        )
        expected = ONE.replace(
            "    version: 1.0.0  # pin alpha\n",
            "    version: 2.0.0  # pin alpha\n",
            1,
        )
        self.assertEqual(result["text"], expected)
        self.assertEqual(
            result["changes"],
            [{"ecosystem": "pypi", "name": "alpha", "old": "1.0.0", "new": "2.0.0"}],
        )
        self.assertEqual(result["unchanged"], 1)
        self.assertIn("version: 9.9.9", result["text"])
        self.assertIn("# keep this comment", result["text"])

    def test_quoting_preserved(self):
        result = self._refresh(
            QUOTES,
            _pypi_fake({"quoted": "0.3", "double": "1.6", "plain": "1.0.1"}),
            "2026-11-29",
        )
        expected = QUOTES.replace("updated: '2026-10-05'", "updated: '2026-11-29'", 1)
        expected = expected.replace("version: '0.2'", "version: '0.3'", 1)
        expected = expected.replace('version: "1.5"', 'version: "1.6"', 1)
        expected = expected.replace("version: 1.0.0", "version: 1.0.1", 1)
        self.assertEqual(result["text"], expected)
        self.assertIn("version: '0.3'  # sq", result["text"])
        self.assertIn('version: "1.6"  # dbl', result["text"])
        self.assertIn("version: 1.0.1\n", result["text"])
        self.assertNotIn("version: '1.0.1'", result["text"])
        self.assertNotIn('version: "0.3"', result["text"])

    def test_updated_bumped_only_on_change(self):
        same = self._refresh(
            QUOTES,
            _pypi_fake({"quoted": "0.2", "double": "1.5", "plain": "1.0.0"}),
            "2030-01-01",
        )
        self.assertEqual(same["text"], QUOTES)
        self.assertEqual(same["changes"], [])

        changed = self._refresh(
            QUOTES,
            _pypi_fake({"quoted": "0.3", "double": "1.6", "plain": "1.0.1"}),
            "2026-10-05",
        )
        self.assertIn("updated: '2026-10-05'", changed["text"])
        self.assertNotIn("updated: '2030-01-01'", changed["text"])
        self.assertIn("version: '0.3'", changed["text"])
        self.assertEqual(len(changed["changes"]), 3)

    def test_failed_lookup_leaves_file_unchanged(self):
        def fake(url, timeout=15.0):
            raise urllib.error.URLError("down")

        result = self._refresh(ONE, fake, "2026-12-01")
        self.assertEqual(result["text"], ONE)
        self.assertEqual(result["changes"], [])
        self.assertEqual(len(result["failures"]), 2)

        path = self._catalog(ONE)
        os.utime(path, ns=(1_000_000_000, 1_000_000_000))
        rc, out, _err = self._run(["--catalog", str(path), "--write"], fake)
        self.assertEqual(rc, 0)
        self.assertEqual(path.read_text(encoding="utf-8"), ONE)
        self.assertEqual(path.stat().st_mtime_ns, 1_000_000_000)
        self.assertIn("2 failed", out)

    def test_partial_failure_leaves_that_entry(self):
        def fake(url, timeout=15.0):
            if url.endswith("/alpha/json"):
                raise urllib.error.URLError("down")
            if url.endswith("/beta/json"):
                return {"info": {"version": "3.0.0"}}
            raise AssertionError(url)

        result = self._refresh(ONE, fake, "2026-11-29")
        expected = ONE.replace("updated: '2026-10-05'", "updated: '2026-11-29'", 1)
        expected = expected.replace("    version: 1.0.0\n", "    version: 3.0.0\n", 1)
        self.assertEqual(result["text"], expected)
        self.assertEqual(
            result["changes"],
            [{"ecosystem": "pypi", "name": "beta", "old": "1.0.0", "new": "3.0.0"}],
        )
        self.assertEqual(result["failures"][0]["name"], "alpha")
        self.assertEqual(result["failures"][0]["ecosystem"], "pypi")
        self.assertIn("version: 1.0.0  # pin alpha", result["text"])
        self.assertIn("version: 9.9.9", result["text"])

    def test_check_reports_drift_and_writes_nothing(self):
        path = self._catalog(ONE)
        before = path.read_bytes()
        os.utime(path, ns=(1_000_000_000, 1_000_000_000))
        fake = _pypi_fake({"alpha": "2.0.0", "beta": "1.0.0"})
        report_path = path.parent / "rep.json"
        rc, out, _err = self._run(
            ["--catalog", str(path), "--check", "--json", str(report_path)],
            fake,
        )
        self.assertEqual(rc, 1)
        self.assertEqual(path.read_bytes(), before)
        self.assertEqual(path.stat().st_mtime_ns, 1_000_000_000)
        self.assertIn("alpha", out)
        self.assertIn("2.0.0", out)
        self.assertIn("(not written)", out)
        report = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertEqual(report["mode"], "check")
        self.assertFalse(report["wrote"])
        self.assertEqual(
            report["changes"],
            [{"ecosystem": "pypi", "name": "alpha", "old": "1.0.0", "new": "2.0.0"}],
        )

    def test_write_is_default_and_json_report(self):
        path = self._catalog(ONE)
        fake = _pypi_fake({"alpha": "2.0.0", "beta": "1.0.0"})
        report_path = path.parent / "sub" / "rep.json"
        rc, out, _err = self._run(
            ["--catalog", str(path), "--json", str(report_path)],
            fake,
        )
        self.assertEqual(rc, 0)
        today = datetime.now(timezone.utc).date().isoformat()
        expected = ONE.replace("updated: '2026-10-05'", f"updated: '{today}'", 1)
        expected = expected.replace(
            "    version: 1.0.0  # pin alpha\n",
            "    version: 2.0.0  # pin alpha\n",
            1,
        )
        self.assertEqual(path.read_text(encoding="utf-8"), expected)
        self.assertIn("(wrote)", out)
        self.assertIn(f"wrote {report_path}", out)
        report = json.loads(report_path.read_text(encoding="utf-8"))
        self.assertEqual(report["mode"], "write")
        self.assertTrue(report["wrote"])
        self.assertEqual(report["date"], today)
        self.assertEqual(report["updated"], today)
        self.assertEqual(report["counts"]["changed"], 1)
        self.assertEqual(report["counts"]["unchanged"], 1)
        self.assertEqual(report["counts"]["failed"], 0)

    def test_unchanged_catalog_is_not_rewritten(self):
        path = self._catalog(ONE)
        os.utime(path, ns=(1_000_000_000, 1_000_000_000))
        fake = _pypi_fake({"alpha": "1.0.0", "beta": "1.0.0"})
        rc, out, _err = self._run(["--catalog", str(path)], fake)
        self.assertEqual(rc, 0)
        self.assertEqual(path.read_text(encoding="utf-8"), ONE)
        self.assertEqual(path.stat().st_mtime_ns, 1_000_000_000)
        self.assertIn("no version changes", out)
        rc_check, _, _ = self._run(["--catalog", str(path), "--check"], fake)
        self.assertEqual(rc_check, 0)

    def test_registry_endpoints_and_skips(self):
        urls: list[str] = []
        urls_lock = threading.Lock()

        def fake(url, timeout=15.0):
            with urls_lock:
                urls.append(url)
            self.assertEqual(timeout, self.mod.TIMEOUT_S)
            if "aur.archlinux.org" in url:
                return {"results": [{"Name": "bless-cli", "Version": "0.2.1-1"}]}
            if "api.anaconda.org" in url:
                return {"latest_version": "0.9.1"}
            if "pypi.org" in url:
                return {"info": {"version": "0.9.2"}}
            if "crates.io" in url:
                return {
                    "crate": {
                        "max_stable_version": "0.4.1",
                        "max_version": "9.9.9-alpha.1",
                    }
                }
            if "crandb.r-pkg.org" in url:
                return {"Version": "1.2.9"}
            raise AssertionError(url)

        sleep = mock.Mock()
        with (
            mock.patch.object(self.mod, "http_json", fake),
            mock.patch.object(self.mod.time, "sleep", sleep),
        ):
            result = self.mod.refresh_text(ENDPOINTS, today="2026-10-05")
        self.assertCountEqual(
            urls,
            [
                "https://aur.archlinux.org/rpc/v5/info?arg[]=bless-cli",
                "https://api.anaconda.org/package/conda-forge/anneal",
                "https://pypi.org/pypi/anneal/json",
                "https://crates.io/api/v1/crates/bless",
                "https://crandb.r-pkg.org/fastMatMR",
            ],
        )
        # Distinct hosts are queried concurrently without cross-host sleeps.
        self.assertEqual(sleep.call_count, 0)
        expected = ENDPOINTS
        expected = expected.replace("version: 0.2.0-1\n", "version: 0.2.1-1\n", 1)
        expected = expected.replace("version: 0.9.0\n", "version: 0.9.1\n", 1)
        expected = expected.replace("version: 0.9.0\n", "version: 0.9.2\n", 1)
        expected = expected.replace("version: 0.4.0\n", "version: 0.4.1\n", 1)
        expected = expected.replace("version: 1.2.8\n", "version: 1.2.9\n", 1)
        self.assertEqual(result["text"], expected)
        self.assertNotIn("9.9.9-alpha.1", result["text"])
        self.assertEqual(result["failures"], [])
        self.assertEqual(
            {(row["ecosystem"], row["reason"]) for row in result["skipped"]},
            {
                ("spack", "no version source"),
                ("melpa", "date versions"),
                ("containers", "pull counts, not versions"),
                ("ropensci", "no version source"),
            },
        )

    def test_same_host_requests_are_paced(self):
        sleep = mock.Mock()
        with (
            mock.patch.object(
                self.mod, "http_json", _pypi_fake({"alpha": "1.0.0", "beta": "1.0.0"})
            ),
            mock.patch.object(self.mod.time, "sleep", sleep),
        ):
            self.mod.refresh_text(ONE, today="2026-10-05")
        self.assertEqual(sleep.call_count, 1)
        self.assertEqual(sleep.call_args_list[0].args[0], self.mod.PAUSE_S)

    def test_404_does_not_trip_host_failure_circuit_breaker(self):
        catalog = """\
updated: '2026-10-05'
title: T
ecosystems:
- id: pypi
  name: PyPI
  packages:
  - name: miss1
    version: 1.0.0
  - name: miss2
    version: 1.0.0
  - name: miss3
    version: 1.0.0
  - name: miss4
    version: 1.0.0
  - name: alive
    version: 1.0.0
"""

        def fake(url, timeout=15.0):
            if url.endswith("/alive/json"):
                return {"info": {"version": "2.0.0"}}
            raise urllib.error.HTTPError(url, 404, "Not Found", None, None)

        result = self._refresh(catalog, fake, "2026-12-21")
        self.assertEqual(
            result["changes"],
            [{"ecosystem": "pypi", "name": "alive", "old": "1.0.0", "new": "2.0.0"}],
        )
        self.assertEqual(len(result["failures"]), 4)
        self.assertTrue(all("skipped:" not in row["error"] for row in result["failures"]))

    def test_503_trips_host_failure_circuit_breaker(self):
        catalog = """\
updated: '2026-10-05'
title: T
ecosystems:
- id: pypi
  name: PyPI
  packages:
  - name: p1
    version: 1.0.0
  - name: p2
    version: 1.0.0
  - name: p3
    version: 1.0.0
  - name: p4
    version: 1.0.0
"""
        calls = 0

        def fake(url, timeout=15.0):
            nonlocal calls
            calls += 1
            raise urllib.error.HTTPError(url, 503, "Service Unavailable", None, None)

        result = self._refresh(catalog, fake, "2026-12-21")
        self.assertEqual(calls, self.mod.HOST_FAILURE_LIMIT)
        self.assertEqual(len(result["failures"]), 4)
        self.assertIn("skipped:", result["failures"][-1]["error"])

    def test_failures_sorted_deterministically_across_ecosystems(self):
        def fake(url, timeout=15.0):
            raise urllib.error.URLError("down")

        result = self._refresh(ENDPOINTS, fake, "2026-12-21")
        keys = [(row["ecosystem"], row["name"]) for row in result["failures"]]
        self.assertEqual(keys, sorted(keys))

    def test_aur_batch_keeps_pkgrel(self):
        urls: list[str] = []

        def fake(url, timeout=15.0):
            urls.append(url)
            return {
                "results": [
                    {"Name": "bless-cli", "Version": "0.3.0-1"},
                    {"Name": "d-seams", "Version": "2.0.1-1"},
                    {"Name": "eon", "Version": "2.16.0-2"},
                ]
            }

        expected = AUR.replace("version: 0.2.0-1\n", "version: 0.3.0-1\n", 1)
        expected = expected.replace("version: 2.16.0-1\n", "version: 2.16.0-2\n", 1)
        result = self._refresh(AUR, fake, "2026-10-05")
        self.assertEqual(
            urls,
            [
                "https://aur.archlinux.org/rpc/v5/info?arg[]=bless-cli&arg[]=d-seams&arg[]=eon"
            ],
        )
        self.assertEqual(result["text"], expected)

        urls.clear()
        original = self.mod.AUR_BATCH
        self.mod.AUR_BATCH = 2
        try:
            batched = self._refresh(AUR, fake, "2026-10-05")
        finally:
            self.mod.AUR_BATCH = original
        self.assertEqual(
            urls,
            [
                "https://aur.archlinux.org/rpc/v5/info?arg[]=bless-cli&arg[]=d-seams",
                "https://aur.archlinux.org/rpc/v5/info?arg[]=eon",
            ],
        )
        self.assertEqual(batched["text"], expected)

    def test_extract_version_fields(self):
        mod = self.mod
        self.assertEqual(
            mod.extract_version(
                "crates",
                {"crate": {"max_stable_version": "1.2.3", "max_version": "9.0.0-a"}},
            ),
            "1.2.3",
        )
        self.assertEqual(
            mod.extract_version(
                "crates",
                {"crate": {"max_stable_version": None, "max_version": "9.0.0"}},
            ),
            "9.0.0",
        )
        self.assertEqual(
            mod.extract_version(
                "crates",
                {"crate": {"max_stable_version": "", "max_version": "9.0.0"}},
            ),
            "9.0.0",
        )
        self.assertEqual(
            mod.extract_version("pypi", {"info": {"version": "1.0.0"}}),
            "1.0.0",
        )
        self.assertEqual(
            mod.extract_version("conda-forge", {"latest_version": "1.2.3"}),
            "1.2.3",
        )
        self.assertEqual(mod.extract_version("cran", {"Version": "1.2.8"}), "1.2.8")
        with self.assertRaises(LookupError):
            mod.extract_version("crates", {"crate": {}})

    def test_http_json_user_agent_timeout_and_retries(self):
        mod = self.mod
        self.assertEqual(mod.TIMEOUT_S, 15.0)
        self.assertEqual(mod.MAX_RETRIES, 3)
        self.assertEqual(mod.MAX_ATTEMPTS, mod.MAX_RETRIES + 1)
        self.assertIn("haozeke.github.io", mod.UA)
        calls = {"n": 0}
        captured: dict[str, object] = {}

        class Resp:
            def read(self):
                return b'{"crate": {"max_stable_version": "1.2.3"}}'

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

        def fake_open(req, timeout=None):
            calls["n"] += 1
            captured["timeout"] = timeout
            captured["ua"] = req.get_header("User-agent")
            if calls["n"] < mod.MAX_ATTEMPTS:
                raise urllib.error.URLError("temp")
            return Resp()

        with (
            mock.patch.object(mod.urllib.request, "urlopen", fake_open),
            mock.patch.object(mod.time, "sleep") as sleep,
        ):
            data = mod.http_json("https://crates.io/api/v1/crates/bless")
        self.assertEqual(data["crate"]["max_stable_version"], "1.2.3")
        self.assertEqual(calls["n"], mod.MAX_ATTEMPTS)
        self.assertEqual(captured["ua"], mod.UA)
        self.assertEqual(captured["timeout"], 15.0)
        self.assertEqual(
            [c.args[0] for c in sleep.call_args_list],
            [mod.BACKOFF_S * (2**i) for i in range(mod.MAX_ATTEMPTS - 1)],
        )

    def test_http_json_does_not_retry_not_found(self):
        calls = {"n": 0}

        def fake_open(req, timeout=None):
            calls["n"] += 1
            raise urllib.error.HTTPError(req.full_url, 404, "missing", None, None)

        with (
            mock.patch.object(self.mod.urllib.request, "urlopen", fake_open),
            mock.patch.object(self.mod.time, "sleep") as sleep,
        ):
            with self.assertRaises(urllib.error.HTTPError):
                self.mod.http_json("https://pypi.org/pypi/missing/json")
        self.assertEqual(calls["n"], 1)
        self.assertEqual(sleep.call_count, 0)

    def test_http_json_retries_server_error(self):
        calls = {"n": 0}

        class Resp:
            def read(self):
                return b'{"info": {"version": "1.0.0"}}'

            def __enter__(self):
                return self

            def __exit__(self, *args):
                return False

        def fake_open(req, timeout=None):
            calls["n"] += 1
            if calls["n"] == 1:
                raise urllib.error.HTTPError(req.full_url, 503, "busy", None, None)
            return Resp()

        with (
            mock.patch.object(self.mod.urllib.request, "urlopen", fake_open),
            mock.patch.object(self.mod.time, "sleep") as sleep,
        ):
            data = self.mod.http_json("https://pypi.org/pypi/anneal/json")
        self.assertEqual(data["info"]["version"], "1.0.0")
        self.assertEqual(calls["n"], 2)
        self.assertEqual(sleep.call_count, 1)

    def test_missing_catalog_exits_2(self):
        rc, _out, err = self._run(
            ["--catalog", "/tmp/no-such-packages-catalog-refresh.yaml"],
            lambda url, timeout=15.0: {},
        )
        self.assertEqual(rc, 2)
        self.assertIn("catalog missing", err)


if __name__ == "__main__":
    sys.path.insert(0, str(ROOT / "scripts"))
    unittest.main(verbosity=2)
