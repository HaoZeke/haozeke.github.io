#!/usr/bin/env python3
"""Resolve a CSL style id to a local file.

Vendored styles in content-org/biblio/csl win. Any other id is read from
the pinned checkout at setup/.csl-styles. A dependent style, one whose
link rel is independent-parent, is followed to that parent in the same
trees. The dependent style's default-locale and info are written onto a
copy of that parent, so a German dependent style stays German.
Nothing is downloaded. A missing id exits non-zero.
"""

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VENDORED = ROOT / "content-org" / "biblio" / "csl"
PIN_FILE = ROOT / "setup" / "csl-styles.pin"
PINNED = ROOT / "setup" / ".csl-styles"
GIT_LOCAL_ENV_VARS = frozenset(
    {
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_IMPLICIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_COMMON_DIR",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_QUARANTINE_PATH",
        "GIT_GRAFT_FILE",
        "GIT_SHALLOW_FILE",
        "GIT_NO_REPLACE_OBJECTS",
        "GIT_REPLACE_REF_BASE",
        "GIT_PREFIX",
    }
)
PARENT_LINK = re.compile(r"<link\b[^>]*>", re.IGNORECASE)
REL_PARENT = re.compile(
    r"""rel\s*=\s*['"]independent-parent['"]""", re.IGNORECASE
)
HREF = re.compile(r"""href\s*=\s*['"]([^'"]+)['"]""", re.IGNORECASE)


def die(message):
    print(f"rg-csl: {message}", file=sys.stderr)
    sys.exit(1)


def read_pin():
    if not PIN_FILE.is_file():
        die(f"pin file is missing: {PIN_FILE}")
    line = ""
    for raw in PIN_FILE.read_text(encoding="utf-8").splitlines():
        word = raw.split()
        if word and not word[0].startswith("#"):
            line = word[0]
            break
    if not re.fullmatch(r"[0-9a-f]{40}", line or ""):
        die(f"pin file does not name a 40-character commit: {PIN_FILE}")
    return line


def git_env() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if k not in GIT_LOCAL_ENV_VARS}


def pinned_root():
    pin = read_pin()
    if not PINNED.is_dir():
        die(
            "pinned styles are not checked out at "
            f"{PINNED} (pin {pin}). Run scripts/fetch-csl-styles.sh"
        )
    try:
        head = subprocess.check_output(
            ["git", "-C", str(PINNED), "rev-parse", "HEAD"],
            text=True,
            stderr=subprocess.DEVNULL,
            env=git_env(),
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        die(f"pinned checkout {PINNED} has no commit. Run scripts/fetch-csl-styles.sh")
    if head != pin:
        die(
            f"pinned checkout {PINNED} is {head}, not {pin}. "
            "Run scripts/fetch-csl-styles.sh"
        )
    return PINNED


def style_token(spec):
    tail = spec.rstrip("/").split("/")[-1]
    if tail.endswith(".csl"):
        tail = tail[: -len(".csl")]
    if not tail or "/" in tail or "\\" in tail:
        die(f"style id is empty in {spec!r}")
    return tail


def parent_href(path):
    text = path.read_text(encoding="utf-8")
    for match in PARENT_LINK.finditer(text):
        tag = match.group(0)
        if REL_PARENT.search(tag):
            href = HREF.search(tag)
            if href is None:
                die(f"dependent style has no parent href: {path}")
            return href.group(1)
    return None


def lookup_id(token, seen):
    vendored = VENDORED / f"{token}.csl"
    if vendored.is_file():
        return unwrap(vendored, seen)
    root = pinned_root()
    for path in (root / f"{token}.csl", root / "dependent" / f"{token}.csl"):
        if path.is_file():
            return unwrap(path, seen)
    die(
        f"no style for id {token!r}. "
        f"Looked in {VENDORED} and in {root} (including dependent/). "
        f"Pin {read_pin()}."
    )


STYLE_TAG = re.compile(r"<style\b[^>]*>", re.IGNORECASE)
DEFAULT_LOCALE = re.compile(r"""\sdefault-locale\s*=\s*(['"])([^'"]*)\1""", re.IGNORECASE)
INFO = re.compile(r"<info\b[^>]*>.*?</info>", re.IGNORECASE | re.DOTALL)
LOCALE_TOKEN = re.compile(r"[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*")
RESOLVED = ROOT / "setup" / ".csl-resolved"


def style_tag(text, path):
    match = STYLE_TAG.search(text)
    if match is None:
        die(f"no style element in {path}")
    return match


def flatten(dependent, parent):
    """Write the parent style with the dependent style's locale and info."""
    dep = dependent.read_text(encoding="utf-8")
    par = parent.read_text(encoding="utf-8")
    dep_tag = style_tag(dep, dependent).group(0)
    par_match = style_tag(par, parent)
    par_tag = par_match.group(0)
    dep_locale = DEFAULT_LOCALE.search(dep_tag)
    if dep_locale:
        locale = dep_locale.group(2)
        if LOCALE_TOKEN.fullmatch(locale) is None:
            die(f"default-locale in {dependent} is not a locale tag: {locale}")
        if DEFAULT_LOCALE.search(par_tag):
            new_tag = DEFAULT_LOCALE.sub(f' default-locale="{locale}"', par_tag, count=1)
        else:
            new_tag = par_tag[:-1].rstrip() + f' default-locale="{locale}">'
        par = par[: par_match.start()] + new_tag + par[par_match.end():]
    dep_info = INFO.search(dep)
    par_info = INFO.search(par)
    if dep_info and par_info:
        info = re.sub(
            r"[ \t]*<link\b[^>]*>\n?",
            lambda m: "" if REL_PARENT.search(m.group(0)) else m.group(0),
            dep_info.group(0),
            flags=re.IGNORECASE,
        )
        par = par[: par_info.start()] + info + par[par_info.end():]
    RESOLVED.mkdir(parents=True, exist_ok=True)
    out = RESOLVED / f"{dependent.stem}.csl"
    if not out.is_file() or out.read_text(encoding="utf-8") != par:
        out.write_text(par, encoding="utf-8")
    return out.resolve()


def unwrap(path, seen):
    path = path.resolve()
    if path in seen:
        die(f"style parent cycle at {path}")
    seen.add(path)
    href = parent_href(path)
    if href is None:
        return path
    if href.startswith(("http://", "https://")):
        parent = lookup_id(style_token(href), seen)
    else:
        relative = (path.parent / href).resolve()
        if relative.is_file():
            parent = unwrap(relative, seen)
        else:
            parent = lookup_id(style_token(href), seen)
    return flatten(path, parent)


def existing_file(spec):
    candidates = []
    if spec.startswith("/"):
        candidates.append(Path(spec))
    else:
        candidates.append(ROOT / "content-org" / spec)
        candidates.append(ROOT / spec)
        candidates.append(Path(spec))
    for candidate in candidates:
        if candidate.is_file():
            return unwrap(candidate, set())
    return None


def resolve(spec):
    spec = spec.strip().strip('"').strip("'")
    if not spec:
        die("style id is empty")
    if spec.startswith(("http://", "https://")):
        return lookup_id(style_token(spec), set())
    found = existing_file(spec)
    if found is not None:
        return found
    if "/" in spec or spec.startswith("."):
        die(f"style file not found: {spec}")
    token = spec[:-4] if spec.endswith(".csl") else spec
    return lookup_id(token, set())


def main():
    if len(sys.argv) != 2:
        die("usage: resolve-csl.py STYLE-ID")
    print(resolve(sys.argv[1]))


if __name__ == "__main__":
    main()
