"""Check the source links and Git commands attached to posts and snippets."""

import argparse
import os
import re
import subprocess
import sys
import time
import tomllib
from collections import Counter, defaultdict
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOSTS = ("github.com", "gitlab.com")
FIELDS = {"repository", "host", "kind", "ref", "commit", "path", "label", "note", "submodules"}
COMPONENT = re.compile(r"[a-zA-Z0-9_][a-zA-Z0-9._-]*")
SHA = re.compile(r"[0-9a-f]{40}")
PLANNING_LINE = re.compile(r"^[ \t]*(?:CLOSED|SCHEDULED|DEADLINE):[ \t]+")


def safe_path(value):
    return all(COMPONENT.fullmatch(p) and ".." not in p and not p.endswith((".", ".lock"))
               for p in value.split("/"))


def repository(row):
    host = row.get("host", HOSTS[0])
    repo = row.get("repository", "")
    if host not in HOSTS or not safe_path(repo) or "/" not in repo or repo.endswith(".git"):
        raise ValueError("expected a GitHub or GitLab repository such as HaoZeke/numpy")
    if host == HOSTS[0] and repo.count("/") != 1:
        raise ValueError("use owner/project for GitHub")
    return f"https://{host}/{repo}"


def ref_name(row):
    kind, ref = row.get("kind"), row.get("ref", "")
    if kind == "commit" and "ref" not in row:
        return None
    if kind not in ("branch", "tag") or not safe_path(ref):
        raise ValueError("use a branch or tag with a ref, or a commit without a ref")
    return ("refs/heads/" if kind == "branch" else "refs/tags/") + ref


def validate(slug, row):
    if not COMPONENT.fullmatch(slug) or not isinstance(row, dict):
        raise ValueError("use a table named for the exported post or bundle")
    extra = row.keys() - FIELDS
    if extra:
        raise ValueError(f"unknown fields {sorted(extra)}")
    if not isinstance(row.get("submodules", False), bool):
        raise ValueError("submodules takes true or false")
    for key, value in row.items():
        if key != "submodules" and (not isinstance(value, str) or not value.strip()):
            raise ValueError(f"{key} must be a nonempty string")
    repository(row)
    ref_name(row)
    if not SHA.fullmatch(row.get("commit", "")):
        raise ValueError("commit must contain all 40 lowercase hexadecimal digits")
    if "path" in row and not safe_path(row["path"]):
        raise ValueError("path must be a directory relative to the repository root")


def _immediate_properties(heading):
    lines = heading.splitlines()
    idx = 1
    while idx < len(lines) and PLANNING_LINE.match(lines[idx]):
        idx += 1
    if idx >= len(lines) or lines[idx].strip().upper() != ":PROPERTIES:":
        return ""
    drawer = []
    idx += 1
    while idx < len(lines):
        if lines[idx].strip().upper() == ":END:":
            return "\n".join(drawer)
        drawer.append(lines[idx])
        idx += 1
    return ""


def published(source):
    counts = Counter()
    for file in sorted(source.rglob("*.*org")):
        rel_dirs = file.relative_to(source).parts[:-1]
        if rel_dirs and (rel_dirs[0] == "tmp" or rel_dirs[:2] == ("content-org", "tmp")):
            continue
        text = file.read_text(encoding="utf-8")
        front = re.split(r"^\*+ ", text, maxsplit=1, flags=re.M)[0]
        if re.search(r"^#\+hugo_draft:[ \t]+(?:false|nil)[ \t]*$", front, re.M | re.I):
            for key in ("hugo_bundle", "export_file_name"):
                match = re.search(r"^#\+" + key + r":[ \t]+(\S+)", front, re.M | re.I)
                if match:
                    counts[match.group(1).removesuffix(".md")] += 1
                    break
        for heading in re.split(r"(?=^\*+ )", text, flags=re.M):
            if not re.match(r"^\*+ DONE ", heading):
                continue
            properties = _immediate_properties(heading)
            if not properties:
                continue
            for key in ("HUGO_BUNDLE", "FILE_NAME"):
                match = re.search(
                    r"^[ \t]*:EXPORT_" + key + r":[ \t]+(\S+)",
                    properties,
                    re.M | re.I,
                )
                if match:
                    counts[match.group(1).removesuffix(".md")] += 1
                    break
    return counts


def read_refs(repo, names):
    if not names:
        return {}
    patterns = [suffix for name in sorted(names) for suffix in (name, name + "^{}")]
    cmd = ["git", "ls-remote", "--", repo + ".git", *patterns]
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0"}
    last_error = None
    for attempt in range(3):
        try:
            result = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=60,
                check=True,
                env=env,
            )
            break
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            last_error = error
            if attempt < 2:
                time.sleep(attempt + 1)
    else:
        raise last_error
    refs = {}
    for line in result.stdout.splitlines():
        if not line:
            continue
        parts = line.split("\t", 1)
        if len(parts) != 2:
            raise ValueError(f"unexpected git ls-remote output: {line!r}")
        sha, name = parts
        refs[name] = sha
    return refs


def resolve(refs, name):
    # An annotated tag names a tag object. The peeled line points to the commit.
    sha = refs.get(name + "^{}", refs.get(name, ""))
    if not SHA.fullmatch(sha):
        raise ValueError(f"missing ref {name}")
    return sha


def check_ref(row, refs):
    name = ref_name(row)
    target = resolve(refs, name)
    if target != row["commit"]:
        if row["kind"] == "tag":
            raise ValueError(f"{name} points to {target} instead of {row['commit']}")
        print(f"{name} is at {target}. Keeping the example at {row['commit']}.")


class CodePanel(HTMLParser):
    def __init__(self):
        super().__init__()
        self.pins = []
        self.links = set()
        self.command = ""
        self.panel = False
        self.code = False

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "aside" and "data-code-commit" in attrs:
            self.panel = True
            self.pins.append(attrs["data-code-commit"])
        if self.panel and tag == "a":
            self.links.add(attrs.get("href"))
        if self.panel and tag == "code" and "data-code-checkout" in attrs:
            self.code = True

    def handle_data(self, data):
        if self.code:
            self.command += data

    def handle_endtag(self, tag):
        if tag == "code":
            self.code = False
        if tag == "aside":
            self.panel = False


def check_html(html, row):
    panel = CodePanel()
    panel.feed(html)
    repo = repository(row)
    root = repo + ("/-" if row.get("host") == "gitlab.com" else "")
    sha = row["commit"]
    if panel.pins != [sha]:
        raise ValueError(f"expected one source panel pinned to {sha}, found {panel.pins}")
    urls = {f"{root}/commit/{sha}", f"{root}/tree/{sha}" + ("/" + row["path"] if "path" in row else "")}
    if "ref" in row:
        urls.add(f"{root}/tree/{row['ref']}")
    if missing := urls - panel.links:
        raise ValueError(f"missing links {sorted(missing)}")
    commands = [f"git clone --filter=blob:none {repo}.git",
                "cd " + repo.split("/")[-1], f"git switch --detach {sha}"]
    if row.get("submodules"):
        commands.append("git submodule update --init --recursive")
    if panel.command.strip().splitlines() != commands:
        raise ValueError("checkout commands differ from the recorded revision")


def check_tree(row, directory):
    revision = row.get("commit", "")
    if not isinstance(revision, str) or not SHA.fullmatch(revision):
        raise ValueError("commit must contain all 40 lowercase hexadecimal digits")
    path = row.get("path", "")
    if path and (not isinstance(path, str) or not safe_path(path)):
        raise ValueError("path must be a directory relative to the repository root")
    objects = [(revision, "commit"), (revision + ":" + path, "tree")]
    for name, kind in objects:
        result = subprocess.run(
            ["git", "-C", str(directory), "cat-file", "-t", name],
            text=True, capture_output=True, timeout=30,
        )
        if result.returncode or result.stdout.strip() != kind:
            raise ValueError(f"expected {name} to be a {kind} in {directory}")


def check(rows, source, site=None, remote=False, checkouts=None):
    names = published(source)
    errors = []
    repos = defaultdict(dict)
    checkouts = checkouts or {}
    seen = set()
    for slug, row in rows.items():
        try:
            validate(slug, row)
            if names[slug] != 1:
                raise ValueError(f"found {names[slug]} published Org entries, expected one")
            if site:
                paths = [site / section / slug.lower() / "index.html" for section in ("posts", "snippets")]
                pages = [path for path in paths if path.is_file()]
                if len(pages) != 1:
                    raise ValueError(f"expected one rendered page in {site}, found {len(pages)}")
                check_html(pages[0].read_text(encoding="utf-8"), row)
            repo = repository(row)
            if repo in checkouts:
                seen.add(repo)
                check_tree(row, checkouts[repo])
            if remote and ref_name(row):
                repos[repository(row)][slug] = row
        except (ValueError, subprocess.SubprocessError) as error:
            errors.append(f"{slug} — {error}")
    for repo in sorted(checkouts.keys() - seen):
        errors.append(f"No entries for checkout {repo}")
    for repo, group in repos.items():
        try:
            refs = read_refs(repo, {ref_name(row) for row in group.values()})
        except (subprocess.SubprocessError, ValueError) as error:
            errors.append(f"{repo} — {error}")
            continue
        for slug, row in group.items():
            try:
                check_ref(row, refs)
            except ValueError as error:
                errors.append(f"{slug} — {error}")
    return errors


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--site", type=Path, help="Hugo output directory")
    parser.add_argument("--checkout", nargs=2, action="append", metavar=("URL", "DIRECTORY"),
                        help="Check the pinned commits and example directories in a local checkout")
    parser.add_argument("--check-remote", action="store_true", help="Check branch and tag names on the remote")
    parser.add_argument("--resolve", nargs=4, metavar=("SLUG", "OWNER/PROJECT", "KIND", "REF"),
                        help="Print a table for a branch or tag")
    parser.add_argument("--host", choices=HOSTS, default=HOSTS[0])
    args = parser.parse_args(argv)
    try:
        if args.resolve:
            slug, repo, kind, ref = args.resolve
            if not COMPONENT.fullmatch(slug):
                raise ValueError("use a table named for the exported post or bundle")
            row = dict(repository=repo, kind=kind, ref=ref, host=args.host)
            repo_url = repository(row)
            name = ref_name(row)
            if name is None:
                raise ValueError("use a branch or tag with a ref")
            row["commit"] = resolve(read_refs(repo_url, {name}), name)
            validate(slug, row)
            print(f'["{slug}"]')
            for key, value in row.items():
                print(f'{key} = "{value}"')
            return 0
        checkouts = {}
        for url, directory in args.checkout or []:
            if url in checkouts:
                raise ValueError(f"duplicate --checkout URL: {url}")
            checkouts[url] = directory
        with (ROOT / "data/post_code.toml").open("rb") as f:
            rows = tomllib.load(f)
        errors = check(rows, ROOT / "content-org", args.site, args.check_remote, checkouts)
    except (OSError, ValueError, tomllib.TOMLDecodeError, subprocess.SubprocessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 2
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Checked source links for {len(rows)} articles")
    return 0


if __name__ == "__main__":
    sys.exit(main())
