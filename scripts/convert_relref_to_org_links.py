#!/usr/bin/env python3
"""Convert {{{relref(desc,slug)}}} macros back to normal Org links.

Uses a slug→title map from EXPORT_HUGO_BUNDLE / EXPORT_FILE_NAME drawers
and file-level headers (not Pandoc), then regex-replaces macros in the raw
Org text. Inverse of convert_links.py.
"""

from __future__ import annotations

import argparse
import os
import re
import stat
import sys
import tempfile
from pathlib import Path
from typing import Iterator

ROOT = Path(__file__).resolve().parents[1]

# Known slug renames / typos in old relref targets.
SLUG_ALIASES: dict[str, str] = {
    "types-fortran-python-cython": "cython-derivedtype-f2py",
    "types-fortran-python-cpython": "fortran-oop-python",
    # finalizers post not published under that slug yet — leave unresolved
}

HEADING_RE = re.compile(r"^(\*+)\s+(.*)$")
PLANNING_LINE_RE = re.compile(r"^[ \t]*(?:CLOSED|SCHEDULED|DEADLINE):[ \t]+")
PROP_LINE_RE = re.compile(r"^:([^:]+):\s*(.*)$")
FILE_TITLE_RE = re.compile(r"^[ \t]*#\+title:[ \t]+(.+?)[ \t]*$", re.IGNORECASE)
FILE_BUNDLE_RE = re.compile(r"^[ \t]*#\+hugo_bundle:[ \t]+(\S+)", re.IGNORECASE)
FILE_EFN_RE = re.compile(r"^[ \t]*#\+export_file_name:[ \t]+(\S+)", re.IGNORECASE)
# Allow newlines inside the macro args (seen for long desc/slug wraps).
RELREF_RE = re.compile(r"\{\{\{relref\((.*?)\)\}\}\}", re.DOTALL)
MACRO_DEF_RE = re.compile(
    r"^[ \t]*#\+macro:[ \t]+relref(?=[ \t\r\n]|$)[^\r\n]*(?:\r?\n)?",
    re.MULTILINE | re.IGNORECASE,
)


def _normalize_slug(raw: str | None) -> str | None:
    if not raw:
        return None
    slug = raw.strip().strip("\"'")
    if slug.lower().endswith(".md"):
        slug = slug[:-3]
    return slug or None


def strip_todo_and_tags(raw_title: str) -> str:
    title = re.sub(r"\s+:[^\s]+:\s*$", "", raw_title).strip()
    title = re.sub(r"^(TODO|DONE|DRAFT)\s+", "", title).strip()
    return title


def _read_immediate_properties(lines: list[str], heading_idx: int) -> tuple[dict[str, str], int]:
    """Read only the immediate :PROPERTIES: ... :END: drawer after heading_idx.

    Skips optional planning lines (CLOSED/SCHEDULED/DEADLINE). Returns
    (props_dict, next_line_index).
    """
    j = heading_idx + 1
    while j < len(lines) and PLANNING_LINE_RE.match(lines[j]):
        j += 1
    if j >= len(lines) or lines[j].strip().upper() != ":PROPERTIES:":
        return {}, j
    k = j + 1
    props: dict[str, str] = {}
    while k < len(lines) and not HEADING_RE.match(lines[k]):
        stripped = lines[k].strip()
        if stripped.upper() == ":END:":
            return props, k + 1
        pm = PROP_LINE_RE.match(stripped)
        if pm:
            props[pm.group(1).upper()] = pm.group(2).strip()
        k += 1
    # Unclosed drawer: ignore it and advance past :PROPERTIES:.
    return {}, j + 1


def build_slug_maps(
    org_paths: list[Path],
) -> tuple[dict[str, str], dict[tuple[str, str], str]]:
    """Return (slug→title, (slug, anchor)→link-target).

    Anchor targets prefer :CUSTOM_ID: (as ``#id``), else a matching heading
    title under that post (as a fuzzy ``Title`` link, not ``#slug``).
    Uses first-wins precedence consistently with convert_links.py.
    """
    slug_to_title: dict[str, str] = {}
    # (slug, anchor_lower) -> org link path (with or without leading #)
    anchor_targets: dict[tuple[str, str], str] = {}
    for path in org_paths:
        lines = path.read_text(encoding="utf-8").splitlines()
        i = 0
        file_title: str | None = None
        file_bundle: str | None = None
        file_efn: str | None = None
        while i < len(lines) and not HEADING_RE.match(lines[i]):
            line = lines[i]
            if file_title is None:
                tm = FILE_TITLE_RE.match(line)
                if tm:
                    file_title = tm.group(1).strip()
            if file_bundle is None:
                bm = FILE_BUNDLE_RE.match(line)
                if bm:
                    file_bundle = bm.group(1).strip()
            if file_efn is None:
                em = FILE_EFN_RE.match(line)
                if em:
                    file_efn = em.group(1).strip()
            i += 1

        current_slug: str | None = None
        current_slug_level = 0
        file_slug = _normalize_slug(file_bundle) or _normalize_slug(file_efn)
        if file_slug:
            if file_title:
                slug_to_title.setdefault(file_slug, file_title)
            current_slug = file_slug
            current_slug_level = 0

        while i < len(lines):
            m = HEADING_RE.match(lines[i])
            if not m:
                i += 1
                continue
            level = len(m.group(1))
            title = strip_todo_and_tags(m.group(2))
            props, next_i = _read_immediate_properties(lines, i)
            slug = _normalize_slug(props.get("EXPORT_HUGO_BUNDLE")) or _normalize_slug(
                props.get("EXPORT_FILE_NAME")
            )
            if slug:
                if title:
                    slug_to_title.setdefault(slug, title)
                current_slug = slug
                current_slug_level = level
            elif current_slug is not None and level <= current_slug_level:
                current_slug = None
                current_slug_level = 0

            cid = props.get("CUSTOM_ID")
            if current_slug and cid:
                anchor_targets.setdefault(
                    (current_slug, cid.lower()), f"#{cid}"
                )
            # Heading text as fuzzy anchor (e.g. ** i3 → #i3 in Hugo)
            if current_slug and title:
                slug_guess = re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")
                for key in (title, title.lower(), slug_guess):
                    if key:
                        anchor_targets.setdefault(
                            (current_slug, key.lower()), title
                        )
            i = next_i
    for alias, real in SLUG_ALIASES.items():
        if real in slug_to_title:
            slug_to_title.setdefault(alias, slug_to_title[real])
            # copy anchors
            for (slug, anc), tgt in list(anchor_targets.items()):
                if slug == real:
                    anchor_targets.setdefault((alias, anc), tgt)
    return slug_to_title, anchor_targets


def org_link(target: str, desc: str) -> str:
    """Build [[target][desc]] with minimal escaping."""
    # Org link targets must not contain unescaped ].
    if "]" in target or "[" in target:
        raise ValueError(f"cannot encode target with brackets: {target!r}")
    # Descriptions can contain most text; ] would break the link.
    if "]" in desc:
        desc = desc.replace("]", "\\]")
    return f"[[{target}][{desc}]]"


# Do not rewrite macros inside literal example/src blocks (historical docs).
_PROTECTED_BLOCK_RE = re.compile(
    r"(^[ \t]*#\+begin_(example|src|export|verse|quote)\b.*?^[ \t]*#\+end_\2\b)",
    re.MULTILINE | re.DOTALL | re.IGNORECASE,
)


def _iter_segments(text: str) -> Iterator[tuple[str, bool]]:
    """Yield (segment, is_protected) pairs covering ``text``."""
    pos = 0
    for match in _PROTECTED_BLOCK_RE.finditer(text):
        if match.start() > pos:
            yield text[pos:match.start()], False
        yield match.group(1), True
        pos = match.end()
    if pos < len(text):
        yield text[pos:], False


def _split_macro_args(raw: str) -> tuple[str, str] | None:
    """Split ``desc,target`` on the last unescaped comma."""
    idx = len(raw) - 1
    while idx >= 0:
        if raw[idx] == ",":
            bs = 0
            k = idx - 1
            while k >= 0 and raw[k] == "\\":
                bs += 1
                k -= 1
            if bs % 2 == 0:
                return raw[:idx], raw[idx + 1:]
        idx -= 1
    return None


def count_unprotected_relrefs(text: str) -> int:
    return sum(
        len(RELREF_RE.findall(seg))
        for seg, protected in _iter_segments(text)
        if not protected
    )


def strip_relref_macro_defs(text: str) -> str:
    return "".join(
        seg if protected else MACRO_DEF_RE.sub("", seg)
        for seg, protected in _iter_segments(text)
    )


def convert_text(
    text: str,
    slug_to_title: dict[str, str],
    anchor_targets: dict[tuple[str, str], str],
) -> tuple[str, list[str], int]:
    unresolved: list[str] = []
    count = 0

    def repl(match: re.Match[str]) -> str:
        nonlocal count
        raw = match.group(1)
        split = _split_macro_args(raw)
        if split is None:
            unresolved.append(raw)
            return match.group(0)
        desc_raw, target_raw = split
        desc = re.sub(r"\s+", " ", desc_raw.strip()).replace(r"\,", ",")
        target = target_raw.strip()
        slug, _, anchor = target.partition("#")
        slug = slug.strip()
        anchor = anchor.strip()
        title = slug_to_title.get(slug)
        if not title:
            unresolved.append(raw.replace("\n", " "))
            return match.group(0)
        try:
            if anchor:
                link_target = anchor_targets.get((slug, anchor.lower()))
                if not link_target:
                    # Fall back to whole-post title if the fragment is unknown.
                    link_target = title
                link = org_link(link_target, desc)
            else:
                link = org_link(title, desc)
        except ValueError as exc:
            unresolved.append(f"{raw} ({exc})")
            return match.group(0)
        count += 1
        return link

    out: list[str] = []
    for seg, protected in _iter_segments(text):
        if protected:
            out.append(seg)
        else:
            out.append(RELREF_RE.sub(repl, seg))
    return "".join(out), unresolved, count


def _write_text_atomic(path: Path, text: str) -> None:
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


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "files",
        nargs="+",
        type=Path,
        help="Org files to convert in place (use --dry-run to preview without writing)",
    )
    ap.add_argument(
        "--map-from",
        nargs="+",
        type=Path,
        default=None,
        help=(
            "Extra org files to scan for EXPORT_HUGO_BUNDLE / EXPORT_FILE_NAME "
            "(default: all content-org/**/*.{org,Rorg})"
        ),
    )
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument(
        "--keep-macro",
        action="store_true",
        help="Do not remove #+macro: relref lines even when none remain",
    )
    ap.add_argument(
        "--strict",
        action="store_true",
        help="Exit non-zero if any relref target slug is unknown",
    )
    args = ap.parse_args()

    if args.map_from:
        map_paths = args.map_from
    else:
        content_org = ROOT / "content-org"
        if content_org.is_dir():
            map_paths = sorted(
                {*content_org.rglob("*.org"), *content_org.rglob("*.Rorg")}
            )
        else:
            map_paths = []
        if not map_paths:
            map_paths = list(args.files)

    slug_to_title, anchor_targets = build_slug_maps(map_paths)
    print(
        f"slug map: {len(slug_to_title)} entries, "
        f"{len(anchor_targets)} anchors from {len(map_paths)} files"
    )

    total = 0
    all_unresolved: list[str] = []
    for path in args.files:
        text = path.read_text(encoding="utf-8")
        new_text, unresolved, count = convert_text(
            text, slug_to_title, anchor_targets
        )
        remaining = count_unprotected_relrefs(new_text)
        if not args.keep_macro and remaining == 0:
            new_text2 = strip_relref_macro_defs(new_text)
            if new_text2 != new_text:
                print(f"{path}: removed #+macro: relref definition")
                new_text = new_text2
        print(f"{path}: converted {count}, remaining relref macros {remaining}")
        for u in unresolved:
            print(f"  unresolved: {u}")
            all_unresolved.append(f"{path}: {u}")
        total += count
        if not args.dry_run and new_text != text:
            _write_text_atomic(path, new_text)
            print(f"  wrote {path}")

    print(f"total converted: {total}")
    if all_unresolved:
        print(
            "unresolved (left as relref macros): %d" % len(all_unresolved),
            file=sys.stderr,
        )
        if args.strict:
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
