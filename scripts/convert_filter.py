#!/usr/bin/env python3
"""
Panflute filter to convert internal org-mode-style links to Hugo 'relref' shortcodes.

Correctly identifies that Pandoc parses certain internal org-mode
links as `Span` elements with the class 'spurious-link', and targets them
for replacement.

pandoc content-org/all-posts.org --from org --to org --filter ./scripts/convert_filter.py -o all-posts-converted.org
"""

import re
from pathlib import Path

import panflute as pf

ROOT = Path(__file__).resolve().parents[1]
ORG_KEYWORDS = ("DONE", "TODO", "DRAFT")
HEADING_RE = re.compile(r"^(\*+)\s+(.*)$")
PLANNING_LINE_RE = re.compile(r"^[ \t]*(?:CLOSED|SCHEDULED|DEADLINE):[ \t]+")
PROP_LINE_RE = re.compile(r"^:([^:]+):\s*(.*)$")
FILE_TITLE_RE = re.compile(r"^[ \t]*#\+title:[ \t]+(.+?)[ \t]*$", re.MULTILINE | re.IGNORECASE)
FILE_BUNDLE_RE = re.compile(r"^[ \t]*#\+hugo_bundle:[ \t]+(\S+)", re.MULTILINE | re.IGNORECASE)
FILE_EFN_RE = re.compile(r"^[ \t]*#\+export_file_name:[ \t]+(\S+)", re.MULTILINE | re.IGNORECASE)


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
    if file_slug and file_title:
        slug_map.setdefault(file_title.lower(), file_slug)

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
    return slug_map


def _extract_doc_file_slug(doc):
    title = _meta_text(doc.metadata.get("title"))
    bundle = _meta_text(
        doc.metadata.get("hugo_bundle") or doc.metadata.get("export_hugo_bundle")
    )
    efn = _meta_text(doc.metadata.get("export_file_name"))
    if not (bundle or efn) or not title:
        for block in doc.content:
            if isinstance(block, pf.Header):
                break
            if isinstance(block, pf.RawBlock) and block.format == "org":
                if not title:
                    m = FILE_TITLE_RE.search(block.text)
                    if m:
                        title = m.group(1).strip()
                if not bundle:
                    m = FILE_BUNDLE_RE.search(block.text)
                    if m:
                        bundle = m.group(1).strip()
                if not efn:
                    m = FILE_EFN_RE.search(block.text)
                    if m:
                        efn = m.group(1).strip()
    slug = _normalize_slug(bundle) or _normalize_slug(efn)
    return title, slug


def prepare(doc):
    """
    Builds the slug map by cleaning header text of both keywords and tags.
    Prefers EXPORT_HUGO_BUNDLE over EXPORT_FILE_NAME (stripping .md) and
    includes file-level headers plus content-org *.org / *.Rorg files.
    """
    doc.slug_map = {}

    file_title, file_slug = _extract_doc_file_slug(doc)
    if file_title and file_slug:
        doc.slug_map.setdefault(file_title.lower(), file_slug)

    def build_map(elem, doc):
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

    doc.walk(build_map)

    content_org = ROOT / "content-org"
    if content_org.is_dir():
        for path in sorted({*content_org.rglob("*.org"), *content_org.rglob("*.Rorg")}):
            try:
                for k, v in _extract_raw_org_slugs(path).items():
                    doc.slug_map.setdefault(k, v)
            except OSError:
                continue


def action(elem, doc):
    """
    Replaces spurious-link Span elements with the correct relref shortcode.
    """
    if isinstance(elem, pf.Span) and "spurious-link" in elem.classes:
        link_target = elem.attributes.get("target", "").strip()
        slug = doc.slug_map.get(link_target.lower())
        if slug:
            link_text = pf.stringify(elem).replace(",", r"\,")
            hugo_shortcode = "{{{relref(" + link_text + "," + slug + ")}}}"
            return pf.RawInline(hugo_shortcode, format="org")
    return None


def finalize(doc):
    """
    Clean up the slug_map from the doc object after the filter has run.
    """
    if hasattr(doc, "slug_map"):
        del doc.slug_map


def main(doc=None):
    """
    Main function to run the filter.
    """
    return pf.run_filter(action, prepare=prepare, finalize=finalize, doc=doc)


if __name__ == "__main__":
    main()
