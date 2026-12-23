#!/usr/bin/env python3
"""Validate data/packages.yaml shape for the packages inventory page.

Offline-friendly: no network. Asserts each ecosystem key is present and every
package has name + registry_url with a host matching the ecosystem registry.
Notable repositories must also be in static/data/write-access.json, the export
that leaves out private ones, and the figures and their date must be its own.
Exit 0 on success; non-zero with messages on failure.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlparse

try:
    import yaml
except ImportError:  # stdlib-only fallback via a tiny subset is not enough
    print(
        "ERROR: PyYAML required (pip install pyyaml | conda install pyyaml)",
        file=sys.stderr,
    )
    sys.exit(2)

# Required ecosystem ids for the public inventory
REQUIRED_ECOSYSTEMS = (
    "aur",
    "conda-forge",
    "pypi",
    "crates",
    "spack",
    "melpa",
    "containers",
    "cran",
    "ropensci",
)

# registry_url host must match one of these (substring / exact host rules)
HOST_RULES: dict[str, tuple[str, ...]] = {
    "aur": ("aur.archlinux.org",),
    "conda-forge": ("prefix.dev", "anaconda.org", "conda-forge.org", "github.com"),
    "pypi": ("pypi.org", "pypi.python.org"),
    "crates": ("crates.io",),
    "spack": ("packages.spack.io", "spack.io", "github.com"),
    "melpa": ("melpa.org",),
    "containers": ("hub.docker.com", "docker.io", "github.com", "ghcr.io"),
    "cran": ("cran.r-project.org", "r-project.org", "r-pkg.org", "cranlogs.r-pkg.org"),
    "ropensci": ("ropensci.org", "docs.ropensci.org", "r-universe.dev", "github.com"),
}

HTTP_URL_RE = re.compile(r"^https?://", re.IGNORECASE)
OPTIONAL_PKG_URL_FIELDS = ("homepage", "feedstock_url", "stats_url", "recipe_url")


def load_catalog(path: Path) -> dict:
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"catalog root must be a mapping, got {type(data).__name__}")
    return data


def _is_pos_int(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 1


def _validate_http_url(url: object, label: str) -> tuple[str | None, str | None]:
    """Validate an http(s) URL string without userinfo.

    Returns (hostname_lower, error_message).
    """
    if not isinstance(url, str) or not url.strip():
        return None, f"{label}: must be a non-empty http(s) URL string"
    if not HTTP_URL_RE.match(url):
        return None, f"{label}: must be http(s)"
    try:
        parsed = urlparse(url)
        _ = parsed.port
    except ValueError as exc:
        return None, f"{label}: invalid URL ({exc})"
    if parsed.scheme.lower() not in ("http", "https"):
        return None, f"{label}: must be http(s)"
    if "@" in parsed.netloc or parsed.username is not None or parsed.password is not None:
        return None, f"{label}: URL must not contain userinfo (@)"
    host = (parsed.hostname or "").lower()
    if not host:
        return None, f"{label}: URL missing host"
    return host, None


def host_ok(eco_id: str, url: str) -> bool:
    host, err = _validate_http_url(url, "url")
    if err or not host:
        return False
    allowed = HOST_RULES.get(eco_id, ())
    return any(host == a or host.endswith("." + a) for a in allowed)


def validate(data: dict) -> list[str]:
    errors: list[str] = []
    if not isinstance(data, dict):
        return ["catalog root must be a mapping"]

    if "source_url" in data and data["source_url"] is not None:
        _, err = _validate_http_url(data["source_url"], "source_url")
        if err:
            errors.append(err)

    ecosystems = data.get("ecosystems")
    if not isinstance(ecosystems, list) or not ecosystems:
        return ["ecosystems must be a non-empty list"]

    by_id: dict[str, dict] = {}
    seen_ids: set[str] = set()
    for i, eco in enumerate(ecosystems):
        if not isinstance(eco, dict):
            errors.append(f"ecosystems[{i}] must be a mapping")
            continue
        eid = eco.get("id")
        if not isinstance(eid, str) or not eid.strip():
            errors.append(f"ecosystems[{i}] missing string id")
            continue
        eid_key = eid.lower()
        if eid_key in seen_ids:
            errors.append(f"duplicate ecosystem id: {eid!r}")
            continue
        seen_ids.add(eid_key)
        by_id[eid] = eco
        if "hub_url" in eco and eco["hub_url"] is not None:
            _, err = _validate_http_url(eco["hub_url"], f"{eid}.hub_url")
            if err:
                errors.append(err)
        pkgs = eco.get("packages")
        if not isinstance(pkgs, list) or len(pkgs) < 1:
            errors.append(f"ecosystem {eid!r}: need ≥1 package")
            continue
        seen_pkgs: set[str] = set()
        for j, pkg in enumerate(pkgs):
            if not isinstance(pkg, dict):
                errors.append(f"{eid}[{j}]: package must be a mapping")
                continue
            name = pkg.get("name")
            url = pkg.get("registry_url")
            if not isinstance(name, str) or not name.strip():
                errors.append(f"{eid}[{j}]: missing name")
            else:
                name_key = name.lower()
                if name_key in seen_pkgs:
                    errors.append(f"{eid}: duplicate package name {name!r}")
                else:
                    seen_pkgs.add(name_key)
            host, url_err = _validate_http_url(url, f"{eid}/{name}: registry_url")
            if url_err:
                errors.append(url_err)
            elif not host_ok(eid, url):
                errors.append(
                    f"{eid}/{name}: registry_url host not allowed for ecosystem "
                    f"(got {host!r})"
                )
            for field in OPTIONAL_PKG_URL_FIELDS:
                if field in pkg and pkg[field] is not None:
                    _, opt_err = _validate_http_url(
                        pkg[field], f"{eid}/{name}: {field}"
                    )
                    if opt_err:
                        errors.append(opt_err)

    for req in REQUIRED_ECOSYSTEMS:
        if req not in by_id:
            errors.append(f"missing required ecosystem id: {req!r}")

    upstream = data.get("upstream")
    if upstream is not None:
        if not isinstance(upstream, dict):
            errors.append("upstream must be a mapping when present")
        else:
            if not _is_pos_int(upstream.get("total")):
                errors.append("upstream.total must be a positive int")
            if not _is_pos_int(upstream.get("org_count")):
                errors.append("upstream.org_count must be a positive int")
            if "forge_count" in upstream and upstream["forge_count"] is not None:
                if not _is_pos_int(upstream["forge_count"]):
                    errors.append("upstream.forge_count must be a positive int")
            data_url = upstream.get("data_url")
            if not isinstance(data_url, str) or not data_url.strip():
                errors.append("upstream.data_url required for lazy-loaded full list")
            elif not (data_url.startswith("/") and not data_url.startswith("//")):
                _, err = _validate_http_url(data_url, "upstream.data_url")
                if err:
                    errors.append(err)
            notables = upstream.get("notables")
            if not isinstance(notables, list) or len(notables) < 1:
                errors.append("upstream.notables must be a non-empty list")
            else:
                for j, repo in enumerate(notables):
                    if not isinstance(repo, dict):
                        errors.append(f"upstream.notables[{j}]: must be a mapping")
                        continue
                    rname = repo.get("name")
                    if not isinstance(rname, str) or not rname.strip():
                        errors.append(f"upstream.notables[{j}]: need name")
                    _, url_err = _validate_http_url(
                        repo.get("url"), f"upstream.notables[{j}].url"
                    )
                    if url_err:
                        errors.append(url_err)
            forges = upstream.get("forge_summary")
            if not isinstance(forges, list) or len(forges) < 1:
                errors.append("upstream.forge_summary must be a non-empty list")
            else:
                for j, forge in enumerate(forges):
                    if not isinstance(forge, dict):
                        errors.append(f"upstream.forge_summary[{j}]: must be a mapping")
                        continue
                    for int_field in ("total", "org_count"):
                        if int_field in forge and not _is_pos_int(forge[int_field]):
                            errors.append(
                                f"upstream.forge_summary[{j}].{int_field} must be a positive int"
                            )

    retired = data.get("retired")
    if retired is not None:
        if not isinstance(retired, dict):
            errors.append("retired must be a mapping when present")
        else:
            regs = retired.get("registries")
            if not isinstance(regs, list) or len(regs) < 1:
                errors.append("retired.registries must be a non-empty list")
            else:
                seen_rids: set[str] = set()
                for i, reg in enumerate(regs):
                    if not isinstance(reg, dict):
                        errors.append(f"retired.registries[{i}]: must be a mapping")
                        continue
                    rid = reg.get("id")
                    rname = reg.get("name")
                    if (
                        not isinstance(rid, str)
                        or not rid.strip()
                        or not isinstance(rname, str)
                        or not rname.strip()
                    ):
                        errors.append(f"retired.registries[{i}]: need id + name")
                        continue
                    rid_key = rid.lower()
                    if rid_key in seen_rids:
                        errors.append(f"retired.registries: duplicate id {rid!r}")
                        continue
                    seen_rids.add(rid_key)
                    if "hub_url" in reg and reg["hub_url"] is not None:
                        _, err = _validate_http_url(
                            reg["hub_url"], f"retired[{rid}].hub_url"
                        )
                        if err:
                            errors.append(err)
                    pkgs = reg.get("packages")
                    if not isinstance(pkgs, list) or len(pkgs) < 1:
                        errors.append(f"retired.registries[{i}]: need ≥1 package")
                        continue
                    seen_rpkgs: set[str] = set()
                    for j, pkg in enumerate(pkgs):
                        if not isinstance(pkg, dict):
                            errors.append(f"retired[{rid}][{j}]: mapping required")
                            continue
                        pname = pkg.get("name")
                        if not isinstance(pname, str) or not pname.strip():
                            errors.append(f"retired[{rid}][{j}]: need name")
                        else:
                            pkey = pname.lower()
                            if pkey in seen_rpkgs:
                                errors.append(
                                    f"retired[{rid}]: duplicate package name {pname!r}"
                                )
                            else:
                                seen_rpkgs.add(pkey)
                        _, url_err = _validate_http_url(
                            pkg.get("registry_url"),
                            f"retired[{rid}]/{pname}: registry_url",
                        )
                        if url_err:
                            errors.append(url_err)
                        for field in OPTIONAL_PKG_URL_FIELDS:
                            if field in pkg and pkg[field] is not None:
                                _, opt_err = _validate_http_url(
                                    pkg[field], f"retired[{rid}]/{pname}: {field}"
                                )
                                if opt_err:
                                    errors.append(opt_err)
                        if not pkg.get("last_touched"):
                            errors.append(
                                f"retired[{rid}]/{pname}: need last_touched"
                            )

    return errors


def check_notables(data: dict, export: dict) -> list[str]:
    """Report catalog notables that the public export does not name."""
    public = {repo.get("url") for repo in export.get("notables") or []}
    return [
        f"upstream.notables: {repo.get('name')} is not in the public export"
        for repo in (data.get("upstream") or {}).get("notables") or []
        if repo.get("url") not in public
    ]


def check_figures(data: dict, export: dict) -> list[str]:
    """Report catalog figures that are not those of the public export."""
    upstream = data.get("upstream") or {}
    fields = {
        "updated": "generated",
        "total": "total",
        "org_count": "org_count",
        "forge_count": "forge_count",
    }
    return [
        f"upstream.{field}: {upstream.get(field)!r}, but the public export says {export.get(key)!r}"
        for field, key in fields.items()
        if upstream.get(field) != export.get(key)
    ]


def check_owners(export: dict) -> list[str]:
    """Report owners in the public export that have nothing public to list, without their names."""
    owners = [owner for forge in export.get("forges") or [] for owner in forge.get("orgs") or []]
    count = sum(1 for owner in owners if not owner.get("repos"))
    return [f"the public export names {count} owner(s) without a public repository"] if count else []


def main(argv: list[str] | None = None) -> int:
    root = Path(__file__).resolve().parents[1]
    default_catalog = root / "data" / "packages.yaml"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "catalog",
        nargs="?",
        type=Path,
        default=default_catalog,
        help="Path to packages catalog YAML (default: data/packages.yaml)",
    )
    args = parser.parse_args(argv)
    path: Path = args.catalog
    if not path.is_file():
        print(f"ERROR: catalog not found: {path}", file=sys.stderr)
        return 2
    try:
        data = load_catalog(path)
    except (OSError, yaml.YAMLError, ValueError) as exc:
        print(f"ERROR: failed to load {path}: {exc}", file=sys.stderr)
        return 2
    errors = validate(data)
    export = path.resolve().parents[1] / "static" / "data" / "write-access.json"
    if not errors and export.is_file():
        try:
            public = json.loads(export.read_text(encoding="utf-8"))
            errors = check_notables(data, public) + check_figures(data, public) + check_owners(public)
        except (OSError, ValueError) as exc:
            errors = [f"failed to load {export}: {exc}"]
    if errors:
        print(f"FAIL: {path} ({len(errors)} issue(s))", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1
    n_eco = len(data["ecosystems"])
    n_pkg = sum(len(e.get("packages") or []) for e in data["ecosystems"])
    print(f"OK: {path}")
    print(f"  ecosystems: {n_eco} ({', '.join(e['id'] for e in data['ecosystems'])})")
    print(f"  packages:   {n_pkg}")
    for e in data["ecosystems"]:
        print(f"    {e['id']}: {len(e['packages'])}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
