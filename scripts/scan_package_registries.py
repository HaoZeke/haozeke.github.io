#!/usr/bin/env python3
"""Scan public registries and compare against data/packages.yaml.

Durable CI hook: discover catalog drift (missing or stale names). Does not
auto-edit the catalog. Exit codes:
  0  no drift (or report-only with empty drift)
  1  drift detected
  2  usage / config / hard failure

Optional: --open-issue creates (or comments on) a GitHub issue when drift
exists, and closes it when there is none, if GITHUB_TOKEN / gh is available.

Examples:
  python scripts/scan_package_registries.py
  python scripts/scan_package_registries.py --json /tmp/report.json
  python scripts/scan_package_registries.py --open-issue --repo HaoZeke/haozeke.github.io
"""
from __future__ import annotations

import argparse
import http.client
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML required", file=sys.stderr)
    sys.exit(2)

UA = "rgoswami-packages-catalog-scan/1.0 (+https://rgoswami.me/packages/)"
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CATALOG = ROOT / "data" / "packages.yaml"
ISSUE_TITLE = "packages catalog: registry scan found drift"
ISSUE_LABEL = "packages-catalog"

DEFAULT_MAX_BYTES = 16 * 1024 * 1024
# The latest releases of all CRAN packages take about 47 MB.
CRAN_MAX_BYTES = 128 * 1024 * 1024
MAX_RETRIES = 3
RETRY_BACKOFF_BASE = 1.0
RETRYABLE_HTTP_CODES = frozenset({408, 429, 500, 502, 503, 504})
MAX_PAGES = 50
SUBPROCESS_TIMEOUT = 60
REPO_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")


class _DisallowedRedirectError(urllib.error.URLError):
    """Raised when an HTTP redirect points to a non-HTTPS URL."""


class _HttpsOnlyRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        parsed = urllib.parse.urlparse(newurl)
        if parsed.scheme.lower() != "https":
            raise _DisallowedRedirectError(
                f"refusing non-HTTPS redirect target: {newurl!r}"
            )
        return super().redirect_request(req, fp, code, msg, headers, newurl)


_OPENER = urllib.request.build_opener(_HttpsOnlyRedirectHandler())


def _read_bounded(resp: Any, max_bytes: int) -> bytes:
    if resp.headers:
        cl = resp.headers.get("Content-Length")
        if cl is not None and cl.strip().isdigit() and int(cl.strip()) > max_bytes:
            raise ValueError(
                f"response Content-Length {cl.strip()} exceeds {max_bytes} byte cap"
            )
    chunks: list[bytes] = []
    total = 0
    while True:
        chunk = resp.read(min(65536, max_bytes + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > max_bytes:
            raise ValueError(f"response exceeded {max_bytes} byte cap")
        chunks.append(chunk)
    return b"".join(chunks)


def _http_get_bytes(
    url: str,
    *,
    headers: dict[str, str],
    timeout: float = 30.0,
    max_bytes: int = DEFAULT_MAX_BYTES,
    retries: int = MAX_RETRIES,
    backoff: float = RETRY_BACKOFF_BASE,
) -> bytes:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme.lower() != "https":
        raise ValueError(f"refusing non-HTTPS URL: {url!r}")
    attempts = max(1, retries)
    for attempt in range(attempts):
        req = urllib.request.Request(url, headers=headers)
        try:
            with _OPENER.open(req, timeout=timeout) as resp:
                return _read_bounded(resp, max_bytes)
        except _DisallowedRedirectError:
            raise
        except urllib.error.HTTPError as exc:
            if exc.code not in RETRYABLE_HTTP_CODES or attempt + 1 >= attempts:
                raise
            delay = backoff * (2**attempt)
            retry_after = exc.headers.get("Retry-After") if exc.headers else None
            if retry_after and retry_after.strip().isdigit():
                delay = min(float(retry_after.strip()), 30.0)
            exc.close()
            time.sleep(delay)
        except (urllib.error.URLError, TimeoutError, http.client.HTTPException, OSError):
            if attempt + 1 >= attempts:
                raise
            time.sleep(backoff * (2**attempt))
    raise RuntimeError(f"retry loop exited unexpectedly for {url}")


def http_json(
    url: str,
    timeout: float = 30.0,
    *,
    max_bytes: int = DEFAULT_MAX_BYTES,
    retries: int = MAX_RETRIES,
) -> Any:
    raw = _http_get_bytes(
        url,
        headers={"User-Agent": UA, "Accept": "application/json"},
        timeout=timeout,
        max_bytes=max_bytes,
        retries=retries,
    )
    return json.loads(raw.decode("utf-8"))


def http_text(
    url: str,
    timeout: float = 30.0,
    *,
    max_bytes: int = DEFAULT_MAX_BYTES,
    retries: int = MAX_RETRIES,
) -> str:
    raw = _http_get_bytes(
        url,
        headers={"User-Agent": UA},
        timeout=timeout,
        max_bytes=max_bytes,
        retries=retries,
    )
    return raw.decode("utf-8", errors="replace")


def load_catalog(path: Path) -> dict:
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"catalog root must be a mapping, got {type(data).__name__}")
    return data


def catalog_names(data: dict) -> dict[str, set[str]]:
    out: dict[str, set[str]] = {}
    for eco in data.get("ecosystems") or []:
        eid = eco.get("id")
        if not eid:
            continue
        names: set[str] = set()
        for pkg in eco.get("packages") or []:
            n = pkg.get("name")
            if n:
                names.add(str(n).lower())
        out[str(eid)] = names
    # retired registries keyed as retired/<id>
    retired = data.get("retired") or {}
    for reg in retired.get("registries") or []:
        rid = reg.get("id")
        if not rid:
            continue
        names = set()
        for pkg in reg.get("packages") or []:
            n = pkg.get("name")
            if n:
                names.add(str(n).lower())
        out[f"retired/{rid}"] = names
    return out


def scan_aur() -> set[str]:
    data = http_json(
        "https://aur.archlinux.org/rpc/v5/search/HaoZeke?by=maintainer"
    )
    if not isinstance(data, dict):
        raise RuntimeError(f"AUR API returned non-mapping payload: {type(data).__name__}")
    if data.get("type") == "error" or not isinstance(data.get("results"), list):
        detail = data.get("error") or f"type={data.get('type')!r}"
        raise RuntimeError(f"AUR API error: {detail}")
    return {
        str(r["Name"]).lower()
        for r in data["results"]
        if isinstance(r, dict) and r.get("Name")
    }


def scan_crates() -> set[str]:
    # crates.io user HaoZeke id 115780
    url: str | None = "https://crates.io/api/v1/crates?user_id=115780&per_page=100"
    names: set[str] = set()
    seen: set[str] = set()
    for _ in range(MAX_PAGES):
        if not url or url in seen:
            break
        seen.add(url)
        data = http_json(url)
        if not isinstance(data, dict):
            raise RuntimeError(
                f"crates.io API returned non-mapping payload: {type(data).__name__}"
            )
        for c in data.get("crates") or []:
            if isinstance(c, dict) and c.get("name"):
                names.add(str(c["name"]).lower())
        meta = data.get("meta")
        next_page = meta.get("next_page") if isinstance(meta, dict) else None
        if not next_page or not isinstance(next_page, str):
            break
        next_url = urllib.parse.urljoin(url, next_page)
        if urllib.parse.urlparse(next_url).hostname != "crates.io":
            raise RuntimeError(f"unexpected crates.io pagination URL: {next_url!r}")
        url = next_url
    return names


def scan_pypi(catalog: set[str]) -> tuple[set[str], set[str], dict[str, str]]:
    """Probe catalog names only (PyPI has no public maintainer index).

    Returns (live, confirmed_gone, errors_by_package).
    """
    live: set[str] = set()
    gone: set[str] = set()
    errors: dict[str, str] = {}
    for name in sorted(catalog):
        parts = name.split()
        slug = parts[0].strip() if parts else ""
        if not slug:
            errors[name] = "empty PyPI package slug"
            continue
        encoded = urllib.parse.quote(slug, safe="")
        url = f"https://pypi.org/pypi/{encoded}/json"
        try:
            http_json(url, timeout=15)
            live.add(name)
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                gone.add(name)
            else:
                errors[name] = str(exc)
        except Exception as exc:  # noqa: BLE001
            errors[name] = str(exc)
    return live, gone, errors


def scan_cran() -> set[str]:
    """Find the maintainer in the latest release of every CRAN package."""
    data = http_json(
        "https://crandb.r-pkg.org/-/latest",
        timeout=180,
        max_bytes=CRAN_MAX_BYTES,
    )
    if not isinstance(data, dict):
        raise RuntimeError(f"crandb returned non-mapping payload: {type(data).__name__}")
    packages = {name: meta for name, meta in data.items() if isinstance(meta, dict)}
    if not packages:
        raise RuntimeError(f"crandb returned no packages: {str(data)[:200]}")
    needles = re.compile(r"rgoswami@ieee\.org|Rohit Goswami", re.I)
    hits: set[str] = set()
    for name, meta in packages.items():
        fields = [meta.get(key) for key in ("Maintainer", "Authors@R", "Author")]
        if needles.search("\n".join(str(v) for v in fields if v)):
            hits.add(str(name).lower())
    return hits


def scan_ropensci() -> set[str]:
    hits: set[str] = set()
    try:
        data = http_json(
            "https://ropensci.r-universe.dev/api/search?q=goswami&limit=50"
        )
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
        data = {}
    if not isinstance(data, dict):
        raise RuntimeError(
            f"rOpenSci API returned non-mapping payload: {type(data).__name__}"
        )
    for r in data.get("results") or []:
        if isinstance(r, dict) and r.get("Package"):
            hits.add(str(r["Package"]).lower())
        elif isinstance(r, str):
            hits.add(r.lower())
    # always include known peer-reviewed if docs alive
    try:
        http_text("https://docs.ropensci.org/fastMatMR/", timeout=15)
        hits.add("fastmatmr")
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
    return hits


def scan_melpa() -> set[str]:
    # recipe file is the durable signal
    try:
        http_text(
            "https://raw.githubusercontent.com/melpa/melpa/master/recipes/lammps-mode",
            timeout=15,
        )
        return {"lammps-mode"}
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return set()
        raise


def scan_dockerhub() -> set[str]:
    url: str | None = "https://hub.docker.com/v2/repositories/haozeke/?page_size=100"
    names: set[str] = set()
    seen: set[str] = set()
    for _ in range(MAX_PAGES):
        if not url or url in seen:
            break
        seen.add(url)
        data = http_json(url)
        if not isinstance(data, dict):
            raise RuntimeError(
                f"Docker Hub API returned non-mapping payload: {type(data).__name__}"
            )
        for r in data.get("results") or []:
            if isinstance(r, dict) and r.get("name"):
                names.add(f"haozeke/{r['name']}".lower())
        nxt = data.get("next")
        if not nxt or not isinstance(nxt, str):
            break
        next_url = urllib.parse.urljoin(url, nxt)
        if urllib.parse.urlparse(next_url).hostname != "hub.docker.com":
            raise RuntimeError(f"unexpected Docker Hub pagination URL: {next_url!r}")
        url = next_url
    return names


def scan_nixpkgs_local(root: Path | None) -> set[str] | None:
    if root is None or not root.is_dir():
        return None
    hits: set[str] = set()
    handle = "HaoZeke"
    handle_bytes = handle.encode("utf-8")
    pname_re = re.compile(r'\bpname\s*=\s*"([^"]+)"')
    maint_re = re.compile(
        rf"\bmaintainers\s*=\s*(?:with\s+[^;]+;\s*)?\[[^\]]*\b{re.escape(handle)}\b[^\]]*\]"
    )
    for path in sorted(root.rglob("*.nix")):
        try:
            raw = path.read_bytes()
        except OSError:
            continue
        if handle_bytes not in raw:
            continue
        rel = path.as_posix()
        if rel.endswith("maintainer-list.nix"):
            continue
        text = raw.decode("utf-8", errors="replace")
        if not maint_re.search(text):
            continue
        m = pname_re.search(text)
        if m:
            hits.add(m.group(1).lower())
        elif path.stem in ("package", "default"):
            hits.add(path.parent.name.lower())
        else:
            hits.add(path.stem.lower())
    return hits


def diff_sets(discovered: set[str], cataloged: set[str]) -> tuple[set[str], set[str]]:
    """Return (missing_from_catalog, missing_from_registry)."""
    return discovered - cataloged, cataloged - discovered


def run_scans(catalog: dict, nixpkgs_root: Path | None) -> dict[str, Any]:
    cat = catalog_names(catalog)
    report: dict[str, Any] = {"ecosystems": {}, "drift": False, "errors": {}}

    scanners = {
        "aur": scan_aur,
        "crates": scan_crates,
        "cran": scan_cran,
        "ropensci": scan_ropensci,
        "melpa": scan_melpa,
        "containers": scan_dockerhub,
    }

    for eid, fn in scanners.items():
        try:
            discovered = fn()
            cataloged = cat.get(eid, set())
            # containers catalog uses haozeke/name and ghcr lines
            if eid == "containers":
                cataloged = {n for n in cataloged if n.startswith("haozeke/")}
            missing_cat, missing_reg = diff_sets(discovered, cataloged)
            # for pypi-like, don't flag "extra catalog" for non-discoverable
            entry = {
                "discovered": sorted(discovered),
                "cataloged": sorted(cataloged),
                "missing_from_catalog": sorted(missing_cat),
                "missing_from_registry": sorted(missing_reg),
                "ok": not missing_cat and not missing_reg,
                "error": None,
            }
            if missing_cat or missing_reg:
                report["drift"] = True
            report["ecosystems"][eid] = entry
            print(
                f"[{eid}] discovered={len(discovered)} catalog={len(cataloged)} "
                f"new={len(missing_cat)} gone={len(missing_reg)}"
            )
        except Exception as exc:  # noqa: BLE001
            report["ecosystems"][eid] = {
                "ok": False,
                "error": str(exc),
                "discovered": [],
                "cataloged": sorted(cat.get(eid, set())),
                "missing_from_catalog": [],
                "missing_from_registry": [],
            }
            report["errors"][eid] = str(exc)
            print(f"[{eid}] ERROR {exc}", file=sys.stderr)

    # PyPI: only check catalog names still exist
    try:
        pypi_cat = cat.get("pypi", set())
        live, gone_set, pkg_errors = scan_pypi(pypi_cat)
        gone = sorted(gone_set)
        err_msg = (
            "; ".join(f"{k}: {v}" for k, v in sorted(pkg_errors.items()))
            if pkg_errors
            else None
        )
        report["ecosystems"]["pypi"] = {
            "discovered": sorted(live),
            "cataloged": sorted(pypi_cat),
            "missing_from_catalog": [],  # not discoverable
            "missing_from_registry": gone,
            "unknown": sorted(pkg_errors.keys()),
            "package_errors": pkg_errors,
            "ok": not gone and not pkg_errors,
            "error": err_msg,
            "note": "discovery not available; existence check only",
        }
        if gone:
            report["drift"] = True
        if err_msg:
            report["errors"]["pypi"] = err_msg
            print(f"[pypi] ERROR {err_msg}", file=sys.stderr)
        print(
            f"[pypi] catalog={len(pypi_cat)} live={len(live)} "
            f"gone={len(gone)} unknown={len(pkg_errors)}"
        )
    except Exception as exc:  # noqa: BLE001
        report["ecosystems"]["pypi"] = {
            "ok": False,
            "error": str(exc),
            "discovered": [],
            "cataloged": sorted(cat.get("pypi", set())),
            "missing_from_catalog": [],
            "missing_from_registry": [],
        }
        report["errors"]["pypi"] = str(exc)
        print(f"[pypi] ERROR {exc}", file=sys.stderr)

    # nixpkgs retired
    nix = scan_nixpkgs_local(nixpkgs_root)
    if nix is not None:
        cataloged = cat.get("retired/nixpkgs", set())
        # normalize catalog names
        cat_norm = {n.replace("python3packages.", "") for n in cataloged}
        # d-SEAMS vs d-seams
        cat_norm = {n.lower() for n in cat_norm}
        disc = {n.lower() for n in nix}
        missing_cat, missing_reg = diff_sets(disc, cat_norm)
        # patch-ng may be stored as python3Packages.patch-ng
        report["ecosystems"]["retired/nixpkgs"] = {
            "discovered": sorted(disc),
            "cataloged": sorted(cataloged),
            "missing_from_catalog": sorted(missing_cat),
            "missing_from_registry": sorted(missing_reg),
            "ok": not missing_cat,  # gone-from-tree is expected on unstable
            "error": None,
            "note": "local tree scan; missing_from_registry ignored as soft on channel skew",
        }
        if missing_cat:
            report["drift"] = True
        print(
            f"[retired/nixpkgs] discovered={len(disc)} catalog={len(cataloged)} "
            f"new={len(missing_cat)}"
        )
    else:
        report["ecosystems"]["retired/nixpkgs"] = {
            "ok": True,
            "skipped": True,
            "note": "pass --nixpkgs-root to enable",
        }
        print("[retired/nixpkgs] skipped (no --nixpkgs-root)")

    return report


def format_issue_body(report: dict[str, Any]) -> str:
    lines = [
        "Automated registry scan found **catalog drift** against `data/packages.yaml`.",
        "",
        "This issue was opened by `scripts/scan_package_registries.py` (CI).",
        "Edit the catalog by hand; the scanner does not auto-merge names.",
        "",
        "## Drift",
        "",
    ]
    any_row = False
    for eid, eco in sorted((report.get("ecosystems") or {}).items()):
        if eco.get("skipped"):
            continue
        if eco.get("error"):
            any_row = True
            lines.append(f"### `{eid}` — scan error")
            lines.append(f"```\n{eco['error']}\n```")
            lines.append("")
            continue
        new = eco.get("missing_from_catalog") or []
        gone = eco.get("missing_from_registry") or []
        if eid == "retired/nixpkgs":
            if not new:
                continue
        elif not new and not gone:
            continue
        any_row = True
        lines.append(f"### `{eid}`")
        if new:
            lines.append("**In registry, not in catalog:**")
            for n in new:
                lines.append(f"- `{n}`")
        if gone and eid != "retired/nixpkgs":
            lines.append("**In catalog, not found in registry:**")
            for n in gone:
                lines.append(f"- `{n}`")
        if eco.get("note"):
            lines.append(f"_{eco['note']}_")
        lines.append("")
    if not any_row:
        lines.append("_No per-ecosystem rows (see JSON artifact)._")
    lines.append("## Next step")
    lines.append("")
    lines.append("1. Confirm the name is really yours / still relevant.")
    lines.append("2. Add or remove the row in `data/packages.yaml`.")
    lines.append(
        "3. Run `pixi run check-packages` (or `python scripts/check_packages_catalog.py`)."
    )
    lines.append("")
    return "\n".join(lines)


def find_open_issue(repo: str) -> int | None:
    if not isinstance(repo, str) or not REPO_RE.fullmatch(repo):
        raise ValueError(f"invalid repository slug: {repo!r}")
    list_cmd = [
        "gh",
        "issue",
        "list",
        "--repo",
        repo,
        "--state",
        "open",
        "--search",
        f'in:title "{ISSUE_TITLE}"',
        "--json",
        "number,title",
    ]
    raw = subprocess.check_output(list_cmd, text=True, timeout=SUBPROCESS_TIMEOUT)
    for it in json.loads(raw):
        if it.get("title") == ISSUE_TITLE:
            return it["number"]
    return None


def open_or_update_issue(repo: str, body: str) -> None:
    num = find_open_issue(repo)
    if num is None:
        cmd = [
            "gh",
            "issue",
            "create",
            "--repo",
            repo,
            "--title",
            ISSUE_TITLE,
            "--body-file",
            "-",
        ]
        # label optional
        try:
            subprocess.check_call(
                ["gh", "label", "create", ISSUE_LABEL, "--repo", repo, "--force"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=SUBPROCESS_TIMEOUT,
            )
            cmd.extend(["--label", ISSUE_LABEL])
        except Exception:
            pass
        res = subprocess.run(
            cmd,
            input=body,
            text=True,
            capture_output=True,
            check=True,
            timeout=SUBPROCESS_TIMEOUT,
        )
        print(res.stdout.strip())
    else:
        subprocess.run(
            [
                "gh",
                "issue",
                "comment",
                str(num),
                "--repo",
                repo,
                "--body-file",
                "-",
            ],
            input=body,
            text=True,
            check=True,
            timeout=SUBPROCESS_TIMEOUT,
        )
        print(f"commented on issue #{num}")


def close_issue(repo: str) -> None:
    num = find_open_issue(repo)
    if num is None:
        return
    subprocess.run(
        [
            "gh",
            "issue",
            "close",
            str(num),
            "--repo",
            repo,
            "--comment",
            "The catalog matches the registries again.",
        ],
        check=True,
        timeout=SUBPROCESS_TIMEOUT,
    )
    print(f"closed issue #{num}")


def _write_text_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    existing_mode: int | None = None
    try:
        existing_mode = stat.S_IMODE(path.stat().st_mode)
    except FileNotFoundError:
        existing_mode = None
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{path.name}.",
        suffix=".tmp",
        dir=path.parent,
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        if existing_mode is not None:
            os.chmod(tmp_path, existing_mode)
        os.replace(tmp_path, path)
    except BaseException:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--catalog", type=Path, default=DEFAULT_CATALOG)
    ap.add_argument("--json", type=Path, help="Write full JSON report")
    ap.add_argument(
        "--nixpkgs-root", type=Path, help="Local nixpkgs tree for retired scan"
    )
    ap.add_argument(
        "--open-issue",
        action="store_true",
        help="Open/comment GitHub issue on drift, and close it when there is none",
    )
    ap.add_argument(
        "--repo",
        default=os.environ.get("GITHUB_REPOSITORY", "HaoZeke/haozeke.github.io"),
    )
    args = ap.parse_args(argv)

    if not args.catalog.is_file():
        print(f"catalog missing: {args.catalog}", file=sys.stderr)
        return 2

    try:
        data = load_catalog(args.catalog)
    except (OSError, yaml.YAMLError, ValueError) as exc:
        print(f"failed to load catalog {args.catalog}: {exc}", file=sys.stderr)
        return 2

    report = run_scans(data, args.nixpkgs_root)
    report["catalog"] = str(args.catalog)

    if args.json:
        try:
            _write_text_atomic(args.json, json.dumps(report, indent=2) + "\n")
        except OSError as exc:
            print(f"failed to write {args.json}: {exc}", file=sys.stderr)
            return 2
        print(f"wrote {args.json}")

    if report.get("errors"):
        print(
            f"ERROR: {len(report['errors'])} registry scan(s) failed; "
            "skipping issue creation",
            file=sys.stderr,
        )
        for eid, err in sorted(report["errors"].items()):
            print(f"  - {eid}: {err}", file=sys.stderr)
        if report.get("drift"):
            print("--- partial drift summary ---")
            print(format_issue_body(report))
        return 2

    if report.get("drift"):
        body = format_issue_body(report)
        print("--- drift summary ---")
        print(body)
        if args.open_issue:
            try:
                open_or_update_issue(args.repo, body)
            except Exception as exc:  # noqa: BLE001
                print(f"issue open failed: {exc}", file=sys.stderr)
                return 2
        return 1

    print("OK: no registry drift against catalog")
    # A scan that skipped a registry does not know whether drift is left there.
    skipped = any(eco.get("skipped") for eco in report["ecosystems"].values())
    if args.open_issue and not skipped:
        try:
            close_issue(args.repo)
        except Exception as exc:  # noqa: BLE001
            print(f"issue close failed: {exc}", file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
