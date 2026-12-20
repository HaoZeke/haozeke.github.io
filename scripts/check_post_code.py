"""Check the source links and Git commands attached to posts and snippets."""

import argparse
import os
import re
import subprocess
import sys
import tomllib
from collections import Counter, defaultdict
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOSTS = ("github.com", "gitlab.com")
FIELDS = {"repository", "host", "kind", "ref", "commit", "path", "label", "note", "submodules"}
COMPONENT = re.compile(r"[a-zA-Z0-9_][a-zA-Z0-9._-]*")
SHA = re.compile(r"[0-9a-f]{40}")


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


def published(source):
    counts = Counter()
    for file in source.rglob("*.*org"):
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
            properties = heading.partition("\n:END:")[0]
            for key in ("HUGO_BUNDLE", "FILE_NAME"):
                match = re.search(r"^:EXPORT_" + key + r":[ \t]+(\S+)", properties, re.M)
                if match:
                    counts[match.group(1).removesuffix(".md")] += 1
                    break
    return counts


def read_refs(repo, names):
    patterns = [suffix for name in sorted(names) for suffix in (name, name + "^{}")]
    result = subprocess.run(
        ["git", "ls-remote", repo + ".git", *patterns],
        stdout=subprocess.PIPE, text=True, timeout=60, check=True,
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
    )
    return {name: sha for sha, name in (line.split() for line in result.stdout.splitlines())}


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
    revision = row["commit"]
    objects = [(revision, "commit"), (revision + ":" + row.get("path", ""), "tree")]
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
        except ValueError as error:
            errors.append(f"{slug} — {error}")
    for repo in sorted(checkouts.keys() - seen):
        errors.append(f"No entries for checkout {repo}")
    for repo, group in repos.items():
        refs = read_refs(repo, {ref_name(row) for row in group.values()})
        for slug, row in group.items():
            try:
                check_ref(row, refs)
            except ValueError as error:
                errors.append(f"{slug} — {error}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--site", type=Path, help="Hugo output directory")
    parser.add_argument("--checkout", nargs=2, action="append", metavar=("URL", "DIRECTORY"),
                        help="Check the pinned commits and example directories in a local checkout")
    parser.add_argument("--check-remote", action="store_true", help="Check branch and tag names on the remote")
    parser.add_argument("--resolve", nargs=4, metavar=("SLUG", "OWNER/PROJECT", "KIND", "REF"),
                        help="Print a table for a branch or tag")
    parser.add_argument("--host", choices=HOSTS, default=HOSTS[0])
    args = parser.parse_args()
    try:
        if args.resolve:
            slug, repo, kind, ref = args.resolve
            row = dict(repository=repo, kind=kind, ref=ref, host=args.host)
            name = ref_name(row)
            row["commit"] = resolve(read_refs(repository(row), {name}), name)
            validate(slug, row)
            print(f'["{slug}"]')
            for key, value in row.items():
                print(f'{key} = "{value}"')
            return 0
        with (ROOT / "data/post_code.toml").open("rb") as f:
            rows = tomllib.load(f)
        errors = check(rows, ROOT / "content-org", args.site, args.check_remote, dict(args.checkout or []))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.error(str(error))
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Checked source links for {len(rows)} articles")
    return 0


if __name__ == "__main__":
    sys.exit(main())
