#!/usr/bin/env python3
"""
Standalone script to convert internal org-mode links to Hugo 'relref' shortcodes.

This script uses a hybrid approach:
1.  It calls Pandoc as a subprocess to reliably parse the source file into a
    JSON Abstract Syntax Tree (AST).
2.  It uses Panflute to load this JSON AST and build a map of slugs. The matching
    is case-insensitive and uses first-wins precedence.
3.  It then uses a regular expression to perform a precise, case-insensitive
    search-and-replace on the original raw text outside protected Org blocks.
"""

import io
import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

import panflute as pf

ORG_KEYWORDS = ("DONE", "TODO", "DRAFT")
HEADING_RE = re.compile(r"^(\*+)\s+(.*)$")
PLANNING_LINE_RE = re.compile(r"^[ \t]*(?:CLOSED|SCHEDULED|DEADLINE):[ \t]+")
PROP_LINE_RE = re.compile(r"^:([^:]+):\s*(.*)$")
FILE_TITLE_RE = re.compile(r"^[ \t]*#\+title:[ \t]+(.+?)[ \t]*$", re.IGNORECASE)
FILE_BUNDLE_RE = re.compile(r"^[ \t]*#\+hugo_bundle:[ \t]+(\S+)", re.IGNORECASE)
FILE_EFN_RE = re.compile(r"^[ \t]*#\+export_file_name:[ \t]+(\S+)", re.IGNORECASE)
_PROTECTED_BLOCK_RE = re.compile(
    r"(^[ \t]*#\+begin_(example|src|export|verse|quote)\b.*?^[ \t]*#\+end_\2\b)",
    re.MULTILINE | re.DOTALL | re.IGNORECASE,
)


def _normalize_slug(raw):
    if not raw:
        return None
    slug = str(raw).strip().strip("\"'")
    if slug.lower().endswith(".md"):
        slug = slug[:-3]
    return slug or None


def _meta_text(meta_val):
    if meta_val is None:
        return ""
    return pf.stringify(meta_val).strip()


def _strip_todo_and_tags(raw_title):
    title = raw_title.split(" @")[0].strip()
    title = re.sub(r"\s+:[^\s]+:\s*$", "", title).strip()
    parts = title.split(maxsplit=1)
    if len(parts) > 1 and parts[0] in ORG_KEYWORDS:
        return parts[1].strip()
    return title


def _read_immediate_properties(lines, heading_idx):
    j = heading_idx + 1
    while j < len(lines) and PLANNING_LINE_RE.match(lines[j]):
        j += 1
    if j >= len(lines) or lines[j].strip().upper() != ":PROPERTIES:":
        return {}, j
    k = j + 1
    props = {}
    while k < len(lines) and not HEADING_RE.match(lines[k]):
        stripped = lines[k].strip()
        if stripped.upper() == ":END:":
            return props, k + 1
        pm = PROP_LINE_RE.match(stripped)
        if pm:
            props[pm.group(1).upper()] = pm.group(2).strip()
        k += 1
    return {}, j + 1


def _extract_raw_org_slugs(path):
    """Return (file_entry, slug_map) from file headers and immediate drawers."""
    slug_map = {}
    lines = path.read_text(encoding="utf-8").splitlines()
    i = 0
    file_title = None
    file_bundle = None
    file_efn = None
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

    file_slug = _normalize_slug(file_bundle) or _normalize_slug(file_efn)
    file_entry = (file_title.lower(), file_slug) if (file_slug and file_title) else None
    if file_entry is not None:
        slug_map.setdefault(file_entry[0], file_entry[1])

    while i < len(lines):
        m = HEADING_RE.match(lines[i])
        if not m:
            i += 1
            continue
        title_key = _strip_todo_and_tags(m.group(2))
        props, next_i = _read_immediate_properties(lines, i)
        slug = _normalize_slug(props.get("EXPORT_HUGO_BUNDLE")) or _normalize_slug(
            props.get("EXPORT_FILE_NAME")
        )
        if slug and title_key:
            slug_map.setdefault(title_key.lower(), slug)
        i = next_i
    return file_entry, slug_map


def _find_content_org_dir(input_path):
    resolved = Path(input_path).resolve()
    for parent in resolved.parents:
        if parent.name == "content-org" and parent.is_dir():
            return parent
    return None


def _iter_segments(text):
    pos = 0
    for match in _PROTECTED_BLOCK_RE.finditer(text):
        if match.start() > pos:
            yield text[pos:match.start()], False
        yield match.group(1), True
        pos = match.end()
    if pos < len(text):
        yield text[pos:], False


def build_slug_map_with_panflute(input_path):
    """
    Uses Pandoc + Panflute to robustly parse the document and build the slug map.
    """
    def build_map_action(elem, doc):
        if isinstance(elem, pf.Header):
            raw_slug = (
                elem.attributes.get("export_hugo_bundle")
                or elem.attributes.get("EXPORT_HUGO_BUNDLE")
                or elem.attributes.get("export_file_name")
                or elem.attributes.get("EXPORT_FILE_NAME")
            )
            slug = _normalize_slug(raw_slug)
            if not slug:
                return
            full_title = pf.stringify(elem).strip()
            title_key = _strip_todo_and_tags(full_title)
            if title_key:
                doc.slug_map.setdefault(title_key.lower(), slug)

    try:
        print("--> [Stage 1a: Pandoc] Parsing org-mode file to JSON...")
        command = ["pandoc", "--from", "org", "--to", "json", "--", str(input_path)]
        result = subprocess.run(
            command,
            capture_output=True,
            text=True,
            check=True,
            encoding="utf-8",
            timeout=60,
        )
        pandoc_json_output = result.stdout

        print("--> [Stage 1b: Panflute] Loading JSON AST...")
        with io.StringIO(pandoc_json_output) as f:
            doc = pf.load(f)

        print("--> [Stage 1c: Panflute] Building slug map from AST...")
        doc.slug_map = {}

        input_p = Path(input_path)
        raw_file_entry, raw_input_slugs = _extract_raw_org_slugs(input_p)

        meta_title = _meta_text(doc.metadata.get("title"))
        meta_slug = _normalize_slug(
            _meta_text(
                doc.metadata.get("hugo_bundle")
                or doc.metadata.get("export_hugo_bundle")
            )
        ) or _normalize_slug(_meta_text(doc.metadata.get("export_file_name")))
        if meta_title and meta_slug:
            doc.slug_map.setdefault(meta_title.lower(), meta_slug)
        elif raw_file_entry is not None:
            doc.slug_map.setdefault(raw_file_entry[0], raw_file_entry[1])

        doc.walk(build_map_action)

        # Include any remaining raw entries from input_path and sibling *.org / *.Rorg
        # when operating inside a content-org tree.
        for k, v in raw_input_slugs.items():
            doc.slug_map.setdefault(k, v)

        content_org = _find_content_org_dir(input_p)
        if content_org is not None:
            for sibling in sorted(
                {*content_org.rglob("*.org"), *content_org.rglob("*.Rorg")}
            ):
                try:
                    _, sib_slugs = _extract_raw_org_slugs(sibling)
                    for k, v in sib_slugs.items():
                        doc.slug_map.setdefault(k, v)
                except OSError:
                    continue

        print(f"--> [Panflute] Built map with {len(doc.slug_map)} entries.")
        return doc.slug_map

    except FileNotFoundError:
        print("\nError: 'pandoc' command not found.", file=sys.stderr)
        print(
            "Please ensure Pandoc is installed and in your system's PATH.",
            file=sys.stderr,
        )
        sys.exit(1)
    except subprocess.TimeoutExpired:
        print("\nError: Pandoc timed out while parsing the input file.", file=sys.stderr)
        sys.exit(1)
    except subprocess.CalledProcessError as e:
        print("\nError: Pandoc failed to parse the input file.", file=sys.stderr)
        print(f"Pandoc's error output (stderr):\n{e.stderr}", file=sys.stderr)
        sys.exit(1)
    except Exception as e:
        print(
            f"\nAn unexpected error occurred during the Panflute stage: {e}",
            file=sys.stderr,
        )
        sys.exit(1)


def replace_links_with_regex(text, slug_map):
    """
    STAGE 2: Use regex to safely edit the raw text outside protected Org blocks.
    """
    link_regex = re.compile(
        r"\[\[(?!https?://|file:|fig:|tbl:|#)([^\]]+?)\]\[([^\]]+?)\]\]"
    )
    replacements_made = 0

    def replacer(match):
        nonlocal replacements_made
        link_target = match.group(1).strip()
        link_desc = match.group(2).strip()

        link_target_lower = link_target.lower()
        if link_target_lower in slug_map:
            slug = slug_map[link_target_lower]
            escaped_desc = link_desc.replace(",", r"\,")
            replacements_made += 1
            return "{{{relref(" + escaped_desc + "," + slug + ")}}}"
        return match.group(0)

    out = []
    for seg, protected in _iter_segments(text):
        if protected:
            out.append(seg)
        else:
            out.append(link_regex.sub(replacer, seg))
    new_text = "".join(out)
    print(f"--> [Stage 2: Regex] Made {replacements_made} replacements.")
    return new_text


def _write_text_atomic(path, text):
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    existing_mode = None
    try:
        existing_mode = stat.S_IMODE(target.stat().st_mode)
    except FileNotFoundError:
        existing_mode = None
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{target.name}.",
        suffix=".tmp",
        dir=target.parent,
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        if existing_mode is not None:
            os.chmod(tmp_path, existing_mode)
        os.replace(tmp_path, target)
    except BaseException:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def main():
    if len(sys.argv) != 3:
        print(
            "Usage: python3 convert_links.py <input_file.org> <output_file.org>",
            file=sys.stderr,
        )
        sys.exit(1)

    input_path = sys.argv[1]
    output_path = sys.argv[2]

    if not os.path.exists(input_path):
        print(f"Error: Input file not found at '{input_path}'", file=sys.stderr)
        sys.exit(1)

    slug_map = build_slug_map_with_panflute(input_path)

    try:
        with open(input_path, "r", encoding="utf-8") as f:
            content = f.read()
        new_content = replace_links_with_regex(content, slug_map)
        _write_text_atomic(output_path, new_content)
    except OSError as exc:
        print(f"Error: I/O failure: {exc}", file=sys.stderr)
        sys.exit(1)

    print("Done.")


if __name__ == "__main__":
    main()
