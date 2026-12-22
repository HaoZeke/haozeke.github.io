#!/usr/bin/env python3
"""Refresh versions in data/packages.yaml from public registries.

Line-targeted rewrite: only a package's ``version:`` value changes, and the
top-level ``updated:`` date moves to today (UTC) when at least one version
changed. MELPA, containers, Spack, and rOpenSci are skipped. A failed lookup
leaves that entry as it was.

Exit codes:
  0  wrote updates, or no version drift
  1  ``--check`` and at least one version differs
  2  usage / unreadable catalog

Examples:
  python scripts/refresh_package_versions.py
  python scripts/refresh_package_versions.py --check
  python scripts/refresh_package_versions.py --write --json /tmp/versions.json
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import re
import socket
import stat
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML required", file=sys.stderr)
    sys.exit(2)

# crates.io rejects the default urllib agent; name the repo in the UA.
UA = (
    "haozeke.github.io refresh-package-versions/1.0 "
    "(+https://github.com/HaoZeke/haozeke.github.io; +https://rgoswami.me/packages/)"
)
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CATALOG = ROOT / "data" / "packages.yaml"

TIMEOUT_S = 15.0
MAX_RETRIES = 3
TOTAL_BUDGET_S = 240
HOST_FAILURE_LIMIT = 3
MAX_ATTEMPTS = MAX_RETRIES + 1  # first try plus at most 3 retries
BACKOFF_S = 0.5
PAUSE_S = 0.25
AUR_BATCH = 40

# MELPA versions are dates, container "versions" are pull counts, and the
# registry scanner has no version endpoint for Spack or rOpenSci.
SKIP_REASONS = {
    "melpa": "date versions",
    "containers": "pull counts, not versions",
    "spack": "no version source",
    "ropensci": "no version source",
}
SUPPORTED = frozenset({"aur", "conda-forge", "pypi", "crates", "cran"})

_ECO_START_RE = re.compile(r"^ecosystems:[ \t]*(?:#.*)?$")
_ECO_RE = re.compile(
    r"^- id:[ \t]*(?:'([^']*)'|\"([^\"]*)\"|([^\s#]+))[ \t]*(?:#.*)?$"
)
_NAME_RE = re.compile(
    r"^  - name:[ \t]*(?:'([^']*)'|\"([^\"]*)\"|([^\s#]+))[ \t]*(?:#.*)?$"
)
_VER_RE = re.compile(r"^(    version:)([ \t]*)(.*)$")
_UPDATED_RE = re.compile(r"^(updated:)([ \t]*)(.*)$")
_NEEDS_QUOTE_RE = re.compile(r"[:#{}[\],&*!|>%@`\"']")
_YAML_NUMBER_RE = re.compile(
    r"[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?"
)
_YAML_DATE_RE = re.compile(r"\d{4}-\d{2}-\d{2}")


def _prefer_ipv4() -> None:
    """Try IPv4 addresses first.

    urllib connects to each address in getaddrinfo order and waits out the
    timeout on each, so a host whose IPv6 route is broken costs TIMEOUT_S
    per request. Registries all serve IPv4; putting it first costs nothing
    where IPv6 works.
    """
    original = socket.getaddrinfo

    def ordered(*args: Any, **kwargs: Any) -> list[Any]:
        infos = original(*args, **kwargs)
        return sorted(infos, key=lambda info: info[0] != socket.AF_INET)

    socket.getaddrinfo = ordered  # type: ignore[assignment]


def http_json(url: str, timeout: float = TIMEOUT_S) -> Any:
    """GET JSON. Timeout is 15s. At most 3 retries, with exponential backoff."""
    delay = BACKOFF_S
    last: Exception | None = None
    for attempt in range(MAX_ATTEMPTS):
        try:
            req = urllib.request.Request(
                url,
                headers={"User-Agent": UA, "Accept": "application/json"},
            )
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read()
            return json.loads(raw.decode("utf-8"))
        except urllib.error.HTTPError as exc:
            last = exc
            retry = _retryable_status(exc.code) and attempt + 1 < MAX_ATTEMPTS
            if not retry:
                break
            time.sleep(delay)
            delay *= 2
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
            last = exc
            if attempt + 1 >= MAX_ATTEMPTS:
                break
            time.sleep(delay)
            delay *= 2
    if last is None:
        raise RuntimeError(f"no response for {url}")
    raise last


def _retryable_status(code: int) -> bool:
    return code == 429 or 500 <= code <= 599


def _as_version(value: Any, what: str) -> str:
    if value is None:
        raise LookupError(f"{what}: missing")
    text = str(value).strip()
    if not text:
        raise LookupError(f"{what}: missing")
    return text


def extract_version(eco: str, payload: Any) -> str:
    """Pull the registry's latest version string from a JSON body."""
    if not isinstance(payload, dict):
        raise LookupError(f"{eco}: response was not a JSON object")
    if eco == "crates":
        crate = payload.get("crate") or {}
        if not isinstance(crate, dict):
            raise LookupError("crates: crate was not an object")
        stable = crate.get("max_stable_version")
        if stable is None or str(stable).strip() == "":
            stable = crate.get("max_version")
        return _as_version(stable, "crates max_stable_version/max_version")
    if eco == "pypi":
        info = payload.get("info") or {}
        if not isinstance(info, dict):
            raise LookupError("pypi: info was not an object")
        return _as_version(info.get("version"), "pypi info.version")
    if eco == "conda-forge":
        return _as_version(payload.get("latest_version"), "conda-forge latest_version")
    if eco == "cran":
        return _as_version(payload.get("Version"), "cran Version")
    raise LookupError(f"no version source for {eco}")


def registry_url(eco: str, name: str) -> str:
    slug = urllib.parse.quote(name, safe="")
    if eco == "crates":
        return f"https://crates.io/api/v1/crates/{slug}"
    if eco == "pypi":
        return f"https://pypi.org/pypi/{slug}/json"
    if eco == "conda-forge":
        return f"https://api.anaconda.org/package/conda-forge/{slug}"
    if eco == "cran":
        return f"https://crandb.r-pkg.org/{slug}"
    raise LookupError(f"no version source for {eco}")


def aur_info_url(names: list[str]) -> str:
    query = "&".join(
        "arg[]=" + urllib.parse.quote(name, safe="") for name in names
    )
    return "https://aur.archlinux.org/rpc/v5/info?" + query


def _chunks(items: list[str], size: int) -> list[list[str]]:
    return [items[i : i + size] for i in range(0, len(items), size)]


def _unique(names: list[str]) -> list[str]:
    out: list[str] = []
    seen: set[str] = set()
    for name in names:
        if name in seen:
            continue
        seen.add(name)
        out.append(name)
    return out


def _grab(match: re.Match[str]) -> str:
    for group in match.groups():
        if group is not None:
            return group
    raise RuntimeError("regex group missing")


def _split_nl(line: str) -> tuple[str, str]:
    if line.endswith("\r\n"):
        return line[:-2], "\r\n"
    if line.endswith("\n"):
        return line[:-1], "\n"
    return line, ""


def split_scalar(raw: str) -> tuple[str, str, str] | None:
    """Return (quote, value, tail) for a YAML scalar and whatever follows it."""
    if raw.startswith("'"):
        end = raw.find("'", 1)
        if end < 0:
            return None
        return "'", raw[1:end], raw[end + 1 :]
    if raw.startswith('"'):
        end = raw.find('"', 1)
        if end < 0:
            return None
        return '"', raw[1:end], raw[end + 1 :]
    matched = re.match(r"^(\S+)(.*)$", raw)
    if not matched:
        return None
    return "", matched.group(1), matched.group(2)


def _needs_quote(value: str) -> bool:
    if value == "" or value != value.strip():
        return True
    if any(ch.isspace() for ch in value):
        return True
    if _NEEDS_QUOTE_RE.search(value):
        return True
    if value[0] in "-?:":
        return True
    if value.lower() in {"null", "~", "true", "false", "yes", "no", "on", "off"}:
        return True
    if _YAML_DATE_RE.fullmatch(value):
        return True
    if _YAML_NUMBER_RE.fullmatch(value):
        return True
    return False


def render_scalar(quote: str, value: str, tail: str) -> str:
    """Write ``value`` back in the same quote style. ``tail`` is kept verbatim."""
    if quote == "'":
        return "'" + value.replace("'", "''") + "'" + tail
    if quote == '"':
        escaped = value.replace("\\", "\\\\").replace('"', '\\"')
        return '"' + escaped + '"' + tail
    if _needs_quote(value):
        return "'" + value.replace("'", "''") + "'" + tail
    return value + tail


def rewrite_catalog(
    text: str,
    versions: dict[tuple[str, str], str],
    *,
    today: str,
) -> tuple[str, list[dict[str, str]], set[tuple[str, str]]]:
    """Replace version tokens in active ecosystems. Returns text, changes, seen keys.

    ``seen`` is every ``(ecosystem, name)`` whose version line was found and
    was present in ``versions`` (whether or not the value differed).
    ``updated:`` is rewritten only when at least one version value changes.
    """
    lines = text.splitlines(keepends=True)
    in_ecosystems = False
    eco: str | None = None
    pkg: str | None = None
    ver_done = False
    updated_at: int | None = None
    changes: list[dict[str, str]] = []
    seen: set[tuple[str, str]] = set()

    for i, line in enumerate(lines):
        body, nl = _split_nl(line)
        if updated_at is None and _UPDATED_RE.match(body):
            updated_at = i
        if _ECO_START_RE.match(body):
            in_ecosystems = True
            eco = None
            pkg = None
            ver_done = False
            continue
        if not in_ecosystems:
            continue
        if body[:1].isalpha() or body[:1] == "_":
            in_ecosystems = False
            eco = None
            pkg = None
            ver_done = False
            continue
        eco_m = _ECO_RE.match(body)
        if eco_m:
            eco = _grab(eco_m)
            pkg = None
            ver_done = False
            continue
        name_m = _NAME_RE.match(body)
        if name_m:
            pkg = _grab(name_m)
            ver_done = False
            continue
        ver_m = _VER_RE.match(body)
        if not ver_m or not eco or not pkg or ver_done:
            continue
        ver_done = True
        key = (eco, pkg)
        if key not in versions:
            continue
        parsed = split_scalar(ver_m.group(3))
        if parsed is None:
            continue
        quote, old, tail = parsed
        seen.add(key)
        new = str(versions[key]).strip()
        if new == old:
            continue
        rendered = render_scalar(quote, new, tail)
        new_body = f"{ver_m.group(1)}{ver_m.group(2)}{rendered}"
        if new_body == body:
            continue
        lines[i] = new_body + nl
        changes.append({"ecosystem": eco, "name": pkg, "old": old, "new": new})

    if changes and updated_at is not None:
        body, nl = _split_nl(lines[updated_at])
        upd = _UPDATED_RE.match(body)
        if upd:
            parsed = split_scalar(upd.group(3))
            if parsed:
                quote, old_date, tail = parsed
                if old_date != today:
                    rendered = render_scalar(quote, today, tail)
                    new_body = f"{upd.group(1)}{upd.group(2)}{rendered}"
                    if new_body != body:
                        lines[updated_at] = new_body + nl

    return "".join(lines), changes, seen


def collect_targets(
    data: dict[str, Any],
) -> tuple[list[tuple[str, str]], dict[tuple[str, str], str], list[dict[str, str]]]:
    """Return fetch targets, current version strings, and skipped package rows."""
    targets: list[tuple[str, str]] = []
    currents: dict[tuple[str, str], str] = {}
    skipped: list[dict[str, str]] = []
    ecosystems = data.get("ecosystems") or []
    if not isinstance(ecosystems, list):
        return targets, currents, skipped
    for eco in ecosystems:
        if not isinstance(eco, dict):
            continue
        eid = eco.get("id")
        if not isinstance(eid, str) or not eid:
            continue
        packages = eco.get("packages") or []
        if not isinstance(packages, list):
            continue
        for pkg in packages:
            if not isinstance(pkg, dict):
                continue
            name = pkg.get("name")
            if not isinstance(name, str) or not name:
                continue
            if eid in SKIP_REASONS or eid not in SUPPORTED:
                skipped.append(
                    {
                        "ecosystem": eid,
                        "name": name,
                        "reason": SKIP_REASONS.get(eid, "no version source"),
                    }
                )
                continue
            if "version" not in pkg or pkg["version"] is None or pkg["version"] == "":
                skipped.append(
                    {"ecosystem": eid, "name": name, "reason": "no version field"}
                )
                continue
            key = (eid, name)
            targets.append(key)
            currents[key] = str(pkg["version"]).strip()
    return targets, currents, skipped


def _is_host_outage_error(exc: Exception) -> bool:
    """Return True when an error reflects host unavailability/throttling, not 4xx."""
    if isinstance(exc, urllib.error.HTTPError):
        return _retryable_status(exc.code)
    return isinstance(exc, (urllib.error.URLError, TimeoutError))


def _atomic_write_text(path: Path, content: str) -> None:
    """Atomically replace `path` via a sibling temp file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    existing_mode: int | None = None
    try:
        existing_mode = stat.S_IMODE(path.stat().st_mode)
    except FileNotFoundError:
        existing_mode = None
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=path.parent,
            prefix=f".{path.name}.",
            suffix=".tmp",
            delete=False,
        ) as tmp:
            tmp_path = Path(tmp.name)
            tmp.write(content)
        if existing_mode is not None:
            os.chmod(tmp_path, existing_mode)
        os.replace(tmp_path, path)
    except Exception:
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def fetch_targets(
    targets: list[tuple[str, str]],
) -> tuple[dict[tuple[str, str], str], list[dict[str, str]]]:
    """Look up latest versions. Failures are reported; successes are returned."""
    order: list[str] = []
    grouped: dict[str, list[str]] = {}
    for eco, name in targets:
        if eco not in grouped:
            order.append(eco)
            grouped[eco] = []
        grouped[eco].append(name)

    paced_hosts: set[str] = set()
    state_lock = threading.Lock()

    # A nightly build must not wait on one slow registry: the whole run has
    # a time budget, and a host that failed three times in a row is skipped.
    deadline = time.monotonic() + TOTAL_BUDGET_S
    host_failures: dict[str, int] = {}

    def call(url: str) -> Any:
        host = urllib.parse.urlsplit(url).netloc
        with state_lock:
            tripped = host_failures.get(host, 0) >= HOST_FAILURE_LIMIT
        if tripped:
            raise RuntimeError(f"skipped: {host} failed {HOST_FAILURE_LIMIT} times")
        if time.monotonic() > deadline:
            raise TimeoutError(f"skipped: {TOTAL_BUDGET_S}s refresh budget spent")
        with state_lock:
            seen = host in paced_hosts
            paced_hosts.add(host)
        if seen:
            time.sleep(PAUSE_S)
        try:
            payload = http_json(url, timeout=TIMEOUT_S)
        except Exception as exc:
            with state_lock:
                if _is_host_outage_error(exc):
                    host_failures[host] = host_failures.get(host, 0) + 1
                elif isinstance(exc, urllib.error.HTTPError):
                    host_failures[host] = 0
            raise
        with state_lock:
            host_failures[host] = 0
        return payload

    def run_ecosystem(
        eco: str,
    ) -> tuple[dict[tuple[str, str], str], list[dict[str, str]]]:
        found_part: dict[tuple[str, str], str] = {}
        failures_part: list[dict[str, str]] = []

        def fail(name: str, error: str) -> None:
            failures_part.append(
                {"ecosystem": eco, "name": name, "old": "", "error": error}
            )

        names = _unique(grouped[eco])
        if eco == "aur":
            for batch in _chunks(names, AUR_BATCH):
                url = aur_info_url(batch)
                try:
                    payload = call(url)
                except Exception as exc:  # noqa: BLE001
                    for name in batch:
                        fail(name, f"{url}: {exc}")
                    continue
                rows = []
                if isinstance(payload, dict):
                    raw_rows = payload.get("results") or []
                    if isinstance(raw_rows, list):
                        rows = raw_rows
                    else:
                        for name in batch:
                            fail(name, "AUR info results was not a list")
                        continue
                got: dict[str, str] = {}
                for row in rows:
                    if not isinstance(row, dict):
                        continue
                    row_name = row.get("Name")
                    row_version = row.get("Version")
                    if (
                        isinstance(row_name, str)
                        and row_version is not None
                        and str(row_version).strip()
                    ):
                        got[row_name] = str(row_version).strip()
                for name in batch:
                    if name in got:
                        found_part[(eco, name)] = got[name]
                    else:
                        fail(name, "not in AUR info results")
            return found_part, failures_part

        for name in names:
            url = registry_url(eco, name)
            try:
                payload = call(url)
                found_part[(eco, name)] = extract_version(eco, payload)
            except Exception as exc:  # noqa: BLE001
                fail(name, f"{url}: {exc}")
        return found_part, failures_part

    found: dict[tuple[str, str], str] = {}
    failures: list[dict[str, str]] = []
    # Registries are queried in parallel, each host still paced one request
    # at a time, so one slow registry delays only its own packages.
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(order))) as pool:
        results = list(pool.map(run_ecosystem, order))
    for found_part, failures_part in results:
        found.update(found_part)
        failures.extend(failures_part)

    return found, failures


def refresh_text(text: str, *, today: str) -> dict[str, Any]:
    """Refresh ``text``. Network failures stay in ``failures`` and do not raise."""
    try:
        data = yaml.safe_load(text)
    except yaml.YAMLError as exc:
        raise ValueError(f"catalog YAML: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError("catalog root must be a mapping")
    targets, currents, skipped = collect_targets(data)
    found, failures = fetch_targets(targets)
    new_text, changes, seen = rewrite_catalog(text, found, today=today)
    changed_keys = {(c["ecosystem"], c["name"]) for c in changes}
    for key in found:
        if key not in seen:
            eco, name = key
            failures.append(
                {
                    "ecosystem": eco,
                    "name": name,
                    "old": currents.get(key, ""),
                    "error": "version line not found",
                }
            )
    for failure in failures:
        key = (failure["ecosystem"], failure["name"])
        if key in currents:
            failure["old"] = currents[key]
    failures.sort(key=lambda row: (row["ecosystem"], row["name"]))
    unchanged = len(seen - changed_keys)
    return {
        "text": new_text,
        "changes": changes,
        "failures": failures,
        "skipped": skipped,
        "unchanged": unchanged,
    }


def print_report(report: dict[str, Any]) -> None:
    changes = report["changes"]
    failures = report["failures"]
    counts = report["counts"]
    rows: list[tuple[str, str, str, str, str]] = []
    for change in changes:
        rows.append(
            (
                change["ecosystem"],
                change["name"],
                change["old"],
                change["new"],
                "update",
            )
        )
    for failure in failures:
        err = " ".join(str(failure.get("error", "")).split())
        if len(err) > 64:
            err = err[:61] + "..."
        rows.append(
            (
                failure["ecosystem"],
                failure["name"],
                str(failure.get("old", "")),
                "",
                f"fail: {err}",
            )
        )
    if rows:
        header = ("ecosystem", "package", "old", "new", "status")
        widths = [len(cell) for cell in header]
        for row in rows:
            for i, cell in enumerate(row):
                widths[i] = max(widths[i], len(cell))

        def fmt(cells: tuple[str, ...]) -> str:
            return "  ".join(cells[i].ljust(widths[i]) for i in range(len(cells)))

        print(fmt(header))
        print(fmt(tuple("-" * width for width in widths)))
        for row in rows:
            print(fmt(row))
    else:
        print("no version changes")
    suffix = " (wrote)" if report.get("wrote") else " (not written)"
    print(
        f"{counts['changed']} changed, {counts['failed']} failed, "
        f"{counts['unchanged']} unchanged, {counts['skipped']} skipped{suffix}"
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--catalog", type=Path, default=DEFAULT_CATALOG)
    parser.add_argument("--json", type=Path, help="Write a JSON report to this path")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--check",
        action="store_true",
        help="Report drift, write nothing, exit 1 if any version differs",
    )
    mode.add_argument(
        "--write",
        action="store_true",
        help="Rewrite version lines in the catalog (default)",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    _prefer_ipv4()
    args = build_parser().parse_args(argv)
    path: Path = args.catalog
    if not path.is_file():
        print(f"catalog missing: {path}", file=sys.stderr)
        return 2
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        print(f"ERROR: failed to read {path}: {exc}", file=sys.stderr)
        return 2
    today = datetime.now(timezone.utc).date().isoformat()
    try:
        result = refresh_text(text, today=today)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    wrote = False
    if not args.check and result["text"] != text:
        try:
            _atomic_write_text(path, result["text"])
        except OSError as exc:
            print(f"ERROR: failed to write {path}: {exc}", file=sys.stderr)
            return 2
        wrote = True

    report = {
        "catalog": str(path),
        "date": today,
        "mode": "check" if args.check else "write",
        "wrote": wrote,
        "updated": today if result["changes"] else None,
        "changes": result["changes"],
        "failures": result["failures"],
        "skipped": result["skipped"],
        "counts": {
            "changed": len(result["changes"]),
            "failed": len(result["failures"]),
            "unchanged": result["unchanged"],
            "skipped": len(result["skipped"]),
        },
    }
    print_report(report)
    if args.json:
        try:
            _atomic_write_text(args.json, json.dumps(report, indent=2) + "\n")
        except OSError as exc:
            print(f"ERROR: failed to write {args.json}: {exc}", file=sys.stderr)
            return 2
        print(f"wrote {args.json}")
    if args.check and result["changes"]:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
