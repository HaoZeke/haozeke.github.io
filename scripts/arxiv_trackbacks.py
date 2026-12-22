#!/usr/bin/env python3

# /// script
# requires-python = ">=3.11"
# dependencies = [
#   "beautifulsoup4==4.12.3",
#   "click==8.1.8",
#   "requests==2.32.3",
#   "rich==14.0.0",
# ]
# ///

"""Send arXiv trackbacks for posts that link to arXiv papers.

Background -- the arXiv trackback protocol, distilled
=====================================================

arXiv's trackback receiver is the legacy MovableType-style trackback ping. This
is the only supported wire format for *submitting* trackbacks. The Open
Annotation / Turtle (RDF) format described on
https://info.arxiv.org/help/trackback.html is the *download* format for
already-accepted trackbacks (see export.arxiv.org/data/trackbacks/), not a
submission format. Verified by reading the arxiv-browse open-source code:

  arXiv/arxiv-browse/browse/routes/ui.py:226-230
      @blueprint.route("trackback/<path:arxiv_id>", methods=["GET", "POST"])
      def trackback(arxiv_id): raise InternalServerError("Not Yet Implemented")

  -- the public Flask code is a stub; production runs the older closed-source
  Perl trackback receiver at the same path. arXiv's own discovery template
  (arXiv/arxiv-browse/browse/templates/abs/trackback_rdf.html) advertises
  xmlns:trackback="http://madskills.com/public/xml/rss/module/trackback/",
  which is the MovableType trackback module namespace.

Wire format
-----------
POST https://arxiv.org/trackback/<arxiv_id>
    Content-Type: application/x-www-form-urlencoded

    title=<post-title>&url=<post-url>&blog_name=<our-blog>&excerpt=<short-excerpt>

Success response (per MovableType spec, confirmed by antieau's working
implementation at antieau/antieau.github.io _scripts/send_trackbacks.py):

    <?xml version="1.0" encoding="utf-8"?>
    <response><error>0</error></response>

Error response:

    <response><error>1</error><message>...</message></response>

CRITICAL: The previous implementation here treated "no <error>1</error>" as
success, which logs empty bodies and HTML pages as "sent" -- a silent failure
that poisons the dedup log. We require explicit <error>0</error> now.

Editorial queue
---------------
A successful POST does NOT mean the trackback is published. arxiv-base's DB
schema (arXiv/arxiv-base/arxiv/db/arxiv-db-metadata.yaml) shows the actual
state machine:

    arXiv_trackback_pings.status:  pending | pending2 | accepted | rejected | spam
    arXiv_trackback_sites.action:  neutral | accept | reject | spam

New blogs default to `neutral` and trackbacks land in `pending`. arxiv has a
manual editorial review for unknown sources to keep out spam. To verify a
specific paper's trackback page, GET https://arxiv.org/tb/<arxiv_id>; only
trackbacks with status=accepted are listed there. Sub-pages of the form
https://export.arxiv.org/data/trackbacks/trackback_<arxiv_id>.ttl are the
RDF/Turtle download mirror of the same accepted set.

If a trackback is stuck in pending forever, the blog identity (here:
"RG Musings") may need to be promoted from neutral->accept by emailing
help@arxiv.org. Until then, expect post-acceptance verification to 404.

Coverage
--------
This script scans rendered HTML in `public/` for <a href="...arxiv.org/abs/X">
anchor tags inside primary article bodies. It does NOT scan bib files or resolve
org-cite/citeproc citations to arxiv eprints; in this site's current setup
almost no posts use [cite:@key] syntax (only content-org/solutions/SR2/sol03.Rorg,
4 cite calls). If usage of bibliography citations grows, add a bib parser +
per-post key resolver here. For citations to render as clickable arxiv links in
HTML, the CSL style at content-org/biblio/csl/ieee.csl must emit
<text variable="URL"/> -- the upstream `ieee-with-url.csl` variant does this;
plain `ieee.csl` does not.

State files
-----------
.sent_trackbacks.log         -- (post_url|paper_id) pairs confirmed by an
                                explicit <error>0</error> response. Treated as
                                authoritative dedup state; never re-sent.
.unverified_trackbacks.log   -- (post_url|paper_id|http_status|YYYY-MM-DD|body_excerpt)
                                deduplicated rows for POSTs that returned
                                anything other than <error>0</error>. Retried
                                after --retry-cooldown-days.
"""

from __future__ import annotations

import logging
import os
import re
import stat
import sys
import tempfile
import time
from datetime import date, datetime, timezone
from pathlib import Path
from urllib.parse import urljoin, urlsplit, urlunsplit

import click
import requests
from bs4 import BeautifulSoup, Tag
from rich.logging import RichHandler

BLOG_NAME = "RG Musings"

ARXIV_HOSTS = frozenset({"arxiv.org", "www.arxiv.org", "export.arxiv.org"})

# Match both new-style (YYMM.NNNNN) and old-style (archive[.class]/YYMMNNN)
# arXiv IDs anchored to parsed URL paths, supporting /abs/, /pdf/, and /html/.
# Negative lookahead (?!\d) rejects overlong numeric IDs.
ARXIV_PATH_RE = re.compile(
    r"^/(?:abs|pdf|html)/"
    r"(?P<id>"
    r"\d{4}\.\d{4,5}(?!\d)"  # new style: 2007.06090
    r"|"
    r"[a-z]+(?:-[a-z]+)*(?:\.[A-Za-z-]+)?/\d{7}(?!\d)"  # old style: gr-qc/9712019, math.GT/0309136
    r")"
    r"(?:v\d+)?(?:\.pdf|/index\.html)?/?$",
    re.IGNORECASE,
)

VERIFY_TTL_URL = "https://export.arxiv.org/data/trackbacks/trackback_{paper_id}.ttl"

DEFAULT_POST_TIMEOUT = (5, 15)
DEFAULT_VERIFY_TIMEOUT = (5, 10)
DEFAULT_RETRY_COOLDOWN_DAYS = 7
DEFAULT_POST_DELAY_S = 1.0

NON_ARTICLE_EXACT = frozenset({"index.html", "404.html", "404/index.html", "offline.html"})
NON_ARTICLE_PREFIXES = (
    "tags/",
    "categories/",
    "series/",
    "authors/",
    "search/",
    "feeds/",
    "blogroll/",
    "archives/",
    "page/",
)
EXCLUDED_SCOPE_TAGS = frozenset({"nav", "footer", "header", "aside"})
EXCLUDED_SCOPE_CLASSES = frozenset(
    {
        "webmentions-container",
        "post-series-bottom",
        "article-terms",
        "related-posts",
        "post-info",
    }
)
EXCLUDED_ARTICLE_CLASSES = frozenset({"webmention", "h-cite"})
ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
ERROR_ZERO_RE = re.compile(r"<error>\s*0\s*</error>", re.IGNORECASE)
ERROR_NONZERO_RE = re.compile(r"<error>\s*[1-9]\d*\s*</error>", re.IGNORECASE)


def squash_ws(text: str) -> str:
    """Collapse internal whitespace runs to single spaces and strip ends."""
    return re.sub(r"\s+", " ", text or "").strip()


def validate_site_url(site_url: str) -> str:
    """Validate and normalize the base site URL without relying on assert."""
    parsed = urlsplit(site_url.strip())
    if parsed.scheme.lower() not in ("http", "https") or not parsed.netloc:
        raise click.BadParameter(
            "site_url must be a valid http:// or https:// URL with a hostname.",
            param_hint="--site-url",
        )
    return site_url.strip()


def normalize_post_url(url: str) -> str:
    """Normalize a post URL for canonical output and backward-compatible dedup.

    Strips trailing `/index.html` -> `/` and drops query/fragment so legacy
    `.sent_trackbacks.log` entries match canonical directory URLs.
    """
    parsed = urlsplit(url.strip())
    path = parsed.path or "/"
    if path.endswith("/index.html"):
        path = path[: -len("index.html")]
    elif path == "index.html":
        path = "/"
    return urlunsplit((parsed.scheme.lower(), parsed.netloc.lower(), path, "", ""))


def extract_arxiv_id(href: str) -> str | None:
    """Extract a canonical arXiv paper ID from a host-anchored arXiv URL."""
    if not href:
        return None
    parsed = urlsplit(href.strip())
    if parsed.scheme.lower() not in ("http", "https"):
        return None
    if (parsed.hostname or "").lower() not in ARXIV_HOSTS:
        return None
    match = ARXIV_PATH_RE.match(parsed.path)
    if not match:
        return None
    return match.group("id")


def canonical_post_url(
    site_url: str,
    html_file: Path,
    public_dir: Path,
    soup: BeautifulSoup,
) -> str:
    """Determine the canonical public URL for a built HTML file."""
    base = site_url.rstrip("/") + "/"
    base_parts = urlsplit(base)
    base_origin = (base_parts.scheme.lower(), base_parts.netloc.lower())

    canon_tag = soup.find("link", attrs={"rel": lambda v: _has_rel(v, "canonical")})
    if isinstance(canon_tag, Tag) and canon_tag.get("href"):
        candidate = urljoin(base, str(canon_tag["href"]).strip())
        cand_parts = urlsplit(candidate)
        if (cand_parts.scheme.lower(), cand_parts.netloc.lower()) == base_origin:
            return normalize_post_url(candidate)

    relative_path = html_file.relative_to(public_dir).as_posix()
    if relative_path == "index.html":
        rel = ""
    elif relative_path.endswith("/index.html"):
        rel = relative_path[: -len("index.html")]
    else:
        rel = relative_path
    return normalize_post_url(urljoin(base, rel))


def _has_rel(value: object, token: str) -> bool:
    if isinstance(value, str):
        return token in value.lower().split()
    if isinstance(value, (list, tuple)):
        return any(token in str(item).lower().split() for item in value)
    return False


def _is_meta_refresh(soup: BeautifulSoup) -> bool:
    for meta in soup.find_all("meta"):
        http_equiv = meta.get("http-equiv")
        if isinstance(http_equiv, str) and http_equiv.strip().lower() == "refresh":
            return True
    return False


def _is_noindex(soup: BeautifulSoup) -> bool:
    for meta in soup.find_all("meta"):
        name = meta.get("name")
        if isinstance(name, str) and name.strip().lower() in ("robots", "googlebot"):
            content = str(meta.get("content") or "").lower()
            if "noindex" in content:
                return True
    return False


def _tag_classes(tag: Tag) -> set[str]:
    classes = tag.get("class") or []
    if isinstance(classes, str):
        return set(classes.split())
    return {str(item) for item in classes}


def _is_excluded_article(art: Tag) -> bool:
    if _tag_classes(art) & (EXCLUDED_ARTICLE_CLASSES | EXCLUDED_SCOPE_CLASSES):
        return True
    parent = art.parent
    while isinstance(parent, Tag):
        if _tag_classes(parent) & EXCLUDED_SCOPE_CLASSES:
            return True
        parent = parent.parent
    return False


def extract_article_scope(
    html_file: Path,
    public_dir: Path,
    soup: BeautifulSoup,
) -> Tag | None:
    """Return the primary article body scope for eligible post pages, else None."""
    relative_path = html_file.relative_to(public_dir).as_posix()
    if relative_path in NON_ARTICLE_EXACT:
        return None
    if any(relative_path.startswith(prefix) for prefix in NON_ARTICLE_PREFIXES):
        return None
    if "/page/" in f"/{relative_path}":
        return None
    if _is_meta_refresh(soup) or _is_noindex(soup):
        return None

    top_articles = [
        art
        for art in soup.find_all("article")
        if art.find_parent("article") is None and not _is_excluded_article(art)
    ]
    if len(top_articles) != 1:
        return None

    article = top_articles[0]
    body = article.find(
        class_=lambda classes: bool(
            classes
            and set(classes if isinstance(classes, list) else str(classes).split())
            & {"post-content", "e-content"}
        )
    )
    return body if isinstance(body, Tag) else article


def _is_excluded_ancestor(tag: Tag, scope: Tag) -> bool:
    parent = tag.parent
    while isinstance(parent, Tag) and parent is not scope:
        if parent.name in EXCLUDED_SCOPE_TAGS:
            return True
        classes = parent.get("class") or []
        if isinstance(classes, str):
            classes = classes.split()
        if set(classes) & EXCLUDED_SCOPE_CLASSES:
            return True
        parent = parent.parent
    return False


def extract_article_links(scope: Tag) -> list[str]:
    """Return hrefs from anchors inside the article scope, excluding chrome."""
    hrefs: list[str] = []
    for link in scope.find_all("a", href=True):
        if _is_excluded_ancestor(link, scope):
            continue
        hrefs.append(str(link["href"]))
    return hrefs


def extract_post_metadata(soup: BeautifulSoup, scope: Tag) -> tuple[str, str]:
    """Extract whitespace-squashed title and <=253-char excerpt for a post."""
    raw_title = ""
    if soup.title:
        raw_title = squash_ws(soup.title.get_text())
    if not raw_title:
        h1 = soup.find("h1")
        if h1:
            raw_title = squash_ws(h1.get_text())
    post_title = raw_title or "Untitled Page"

    post_excerpt = ""
    meta_desc = soup.find("meta", attrs={"name": lambda v: isinstance(v, str) and v.lower() == "description"})
    if isinstance(meta_desc, Tag) and meta_desc.get("content"):
        post_excerpt = squash_ws(str(meta_desc["content"]))
    if not post_excerpt:
        for p in scope.find_all("p"):
            if _is_excluded_ancestor(p, scope):
                continue
            candidate = squash_ws(p.get_text())
            if candidate:
                post_excerpt = candidate
                break
    if not post_excerpt:
        post_excerpt = "..."
    if len(post_excerpt) > 253:
        post_excerpt = post_excerpt[:250].rstrip() + "..."
    return post_title, post_excerpt


def load_log(log_file: Path) -> set[str]:
    """Load `post_url|paper_id` keys already confirmed in a dedup log.

    Stores both the verbatim URL key and the normalized canonical URL key so
    legacy `/index.html` entries prevent duplicate pings after canonicalization.
    """
    if not log_file.exists():
        return set()
    keys: set[str] = set()
    with log_file.open("r", encoding="utf-8") as f:
        for raw_line in f:
            line = raw_line.strip()
            if not line or "|" not in line:
                continue
            parts = line.split("|", 2)
            if len(parts) < 2:
                continue
            raw_url, paper_id = parts[0].strip(), parts[1].strip()
            if not raw_url or not paper_id:
                continue
            keys.add(f"{raw_url}|{paper_id}")
            keys.add(f"{normalize_post_url(raw_url)}|{paper_id}")
    return keys


def load_unverified(log_file: Path) -> dict[str, tuple[str, str, str, str, str]]:
    """Load deduplicated unverified rows keyed by `normalized_url|paper_id`.

    Supports both legacy 4-column (`url|paper_id|status|excerpt`) and 5-column
    (`url|paper_id|status|YYYY-MM-DD|excerpt`) rows, keeping the newest date per key.
    """
    records: dict[str, tuple[str, str, str, str, str]] = {}
    if not log_file.exists():
        return records
    with log_file.open("r", encoding="utf-8") as f:
        for raw_line in f:
            line = raw_line.strip()
            if not line or "|" not in line:
                continue
            parts = line.split("|", 4)
            if len(parts) < 4:
                continue
            raw_url = parts[0].strip()
            paper_id = parts[1].strip()
            status = parts[2].strip()
            if not raw_url or not paper_id:
                continue
            if len(parts) == 5 and ISO_DATE_RE.match(parts[3].strip()):
                recorded_date = parts[3].strip()
                excerpt = parts[4].strip()
            else:
                recorded_date = ""
                excerpt = "|".join(parts[3:]).strip()
            norm_url = normalize_post_url(raw_url)
            key = f"{norm_url}|{paper_id}"
            prev = records.get(key)
            if prev is None or recorded_date >= prev[3]:
                records[key] = (norm_url, paper_id, status, recorded_date, excerpt)
    return records


def is_in_cooldown(
    recorded_date: str,
    *,
    today: date,
    cooldown_days: int,
) -> bool:
    """Return True if an unverified attempt date is still within cooldown."""
    if cooldown_days <= 0 or not recorded_date or not ISO_DATE_RE.match(recorded_date):
        return False
    try:
        attempt_day = date.fromisoformat(recorded_date)
    except ValueError:
        return False
    age_days = (today - attempt_day).days
    return 0 <= age_days < cooldown_days


def append_log(log_file: Path, line: str) -> None:
    with log_file.open("a", encoding="utf-8") as f:
        f.write(line.rstrip("\n") + "\n")


def save_unverified(
    log_file: Path,
    records: dict[str, tuple[str, str, str, str, str]],
) -> None:
    """Atomically write deduplicated unverified trackback rows."""
    lines = [
        f"{url}|{paper_id}|{status}|{recorded_date}|{excerpt}\n"
        for _, (url, paper_id, status, recorded_date, excerpt) in sorted(records.items())
    ]
    log_file.parent.mkdir(parents=True, exist_ok=True)
    existing_mode: int | None = None
    try:
        existing_mode = stat.S_IMODE(log_file.stat().st_mode)
    except FileNotFoundError:
        existing_mode = None
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=log_file.parent,
            prefix=f".{log_file.name}.",
            suffix=".tmp",
            delete=False,
        ) as tmp:
            tmp_path = Path(tmp.name)
            tmp.writelines(lines)
        if existing_mode is not None:
            os.chmod(tmp_path, existing_mode)
        os.replace(tmp_path, log_file)
    except Exception:
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def send_trackback(
    paper_id: str,
    post_url: str,
    post_title: str,
    post_excerpt: str,
    site_url: str,
    *,
    session: requests.Session | None = None,
    timeout: tuple[float, float] | float = DEFAULT_POST_TIMEOUT,
) -> tuple[bool, int, str]:
    """POST a MovableType trackback to arXiv.

    Returns (verified_success, http_status, short_body_excerpt).
    `verified_success` is True only when the body explicitly contains
    <error>0</error> and no non-zero <error> tag. Anything else -- empty body,
    HTML, <error>1</error> -- is a non-success and the caller keeps the row out
    of the dedup log.
    """
    trackback_url = f"https://arxiv.org/trackback/{paper_id}"
    payload = {
        "title": post_title,
        "url": post_url,
        "blog_name": BLOG_NAME,
        "excerpt": post_excerpt,
    }
    headers = {
        "Content-Type": "application/x-www-form-urlencoded; charset=utf-8",
        "User-Agent": f"haozeke-trackback-bot/2.0 (+{site_url})",
        # Referer mirrors what CosmoCoffee (a long-running accepted sender)
        # passes; some MT trackback receivers spam-filter on missing Referer.
        "Referer": site_url,
    }
    poster = session.post if session is not None else requests.post
    try:
        logging.info(
            f"POST trackback paper=[bold cyan]{paper_id}[/] from "
            f"[link={post_url}]{post_url}[/link]"
        )
        response = poster(
            trackback_url, data=payload, headers=headers, timeout=timeout
        )
    except requests.exceptions.RequestException as e:
        logging.error(f"Network error for {paper_id}: {e}")
        return False, 0, squash_ws(f"network-error: {e}").replace("|", " ")[:200]

    body = response.text or ""
    excerpt = squash_ws(body).replace("|", " ")[:200]

    if response.status_code >= 400:
        logging.warning(
            f"HTTP {response.status_code} for {paper_id}: {excerpt!r}"
        )
        return False, response.status_code, excerpt

    if ERROR_ZERO_RE.search(body) and not ERROR_NONZERO_RE.search(body):
        logging.info(f"  [green]accepted[/] by arXiv: {paper_id}")
        return True, response.status_code, excerpt

    msg_match = re.search(r"<message>(.*?)</message>", body, re.DOTALL | re.IGNORECASE)
    msg = squash_ws(msg_match.group(1)) if msg_match else excerpt or "(empty body)"
    logging.warning(
        f"  [yellow]not-accepted[/] by arXiv ({response.status_code}): {msg}"
    )
    return False, response.status_code, excerpt


def verify_accepted(
    paper_id: str,
    timeout: tuple[float, float] | float = DEFAULT_VERIFY_TIMEOUT,
    *,
    session: requests.Session | None = None,
) -> bool | None:
    """HEAD the public trackback export to see if arXiv has accepted any
    trackback for this paper. Returns True (something exists), False (404), or
    None (network error / inconclusive).
    """
    url = VERIFY_TTL_URL.format(paper_id=paper_id)
    header = session.head if session is not None else requests.head
    try:
        r = header(url, allow_redirects=True, timeout=timeout)
    except requests.exceptions.RequestException as e:
        logging.debug(f"verify HEAD {url} failed: {e}")
        return None
    if r.status_code == 200:
        return True
    if r.status_code == 404:
        return False
    return None


@click.command()
@click.option(
    "--site-url",
    required=True,
    help="The full base URL of the site (e.g., https://rgoswami.me).",
)
@click.option(
    "--public-dir",
    default="public",
    type=click.Path(exists=True, file_okay=False, path_type=Path),
    help="Path to the directory containing the built site.",
)
@click.option(
    "--log-file",
    default=".sent_trackbacks.log",
    type=click.Path(dir_okay=False, writable=True, path_type=Path),
    help="Path to the dedup log of confirmed-accepted (error=0) trackbacks.",
)
@click.option(
    "--unverified-log",
    default=".unverified_trackbacks.log",
    type=click.Path(dir_okay=False, writable=True, path_type=Path),
    help="Path to the deduplicated log of POSTs that did NOT return <error>0</error>.",
)
@click.option(
    "--retry-cooldown-days",
    default=DEFAULT_RETRY_COOLDOWN_DAYS,
    show_default=True,
    type=click.IntRange(min=0),
    help="Days to wait before retrying an entry already recorded in --unverified-log.",
)
@click.option(
    "--delay",
    default=DEFAULT_POST_DELAY_S,
    show_default=True,
    type=click.FloatRange(min=0.0),
    help="Seconds to pause between outgoing arXiv trackback POST requests.",
)
@click.option(
    "--dry-run",
    is_flag=True,
    help="Discover (post, paper) pairs and report, but do not POST anything.",
)
@click.option(
    "--verify",
    is_flag=True,
    help="After sending, HEAD export.arxiv.org for each paper in the dedup "
    "log and report how many are publicly visible vs. still-pending.",
)
@click.option(
    "-v", "--verbose", is_flag=True, help="Enable DEBUG level logging."
)
def main(
    site_url: str,
    public_dir: Path,
    log_file: Path,
    unverified_log: Path,
    retry_cooldown_days: int,
    delay: float,
    dry_run: bool,
    verify: bool,
    verbose: bool,
):
    """Scan a built static site for arXiv links and send trackbacks for new
    mentions.

    Only POSTs that return an explicit <error>0</error> body are recorded in
    the dedup log; everything else lands in --unverified-log for later inspection
    and will be retried once --retry-cooldown-days has elapsed.
    """
    log_level = "DEBUG" if verbose else "INFO"
    logging.basicConfig(
        level=log_level,
        format="%(message)s",
        datefmt="[%X]",
        handlers=[RichHandler(rich_tracebacks=True, markup=True)],
    )

    site_url = validate_site_url(site_url)
    today = datetime.now(timezone.utc).date()
    today_iso = today.isoformat()

    sent = load_log(log_file)
    unverified = load_unverified(unverified_log)
    # A run that stopped halfway can leave an accepted trackback in both logs.
    accepted = unverified.keys() & sent
    for key in accepted:
        del unverified[key]
    unverified_dirty = bool(accepted)
    logging.info(
        f"Loaded {len(sent)} previously-confirmed keys from {log_file} "
        f"and {len(unverified)} unverified rows from {unverified_log}."
    )

    new_sent = 0
    new_unverified = 0
    skipped_seen = 0
    skipped_cooldown = 0
    posted_count = 0

    logging.info(f"Scanning HTML files in [green]{public_dir}[/]...")
    html_files = sorted(public_dir.glob("**/*.html"))
    if not html_files:
        logging.warning(f"No HTML files found in '{public_dir}'. Exiting.")
        sys.exit(0)
    logging.info(f"Found {len(html_files)} HTML files.")

    with requests.Session() as session:
        for html_file in html_files:
            with html_file.open("r", encoding="utf-8") as f:
                soup = BeautifulSoup(f, "html.parser")

            scope = extract_article_scope(html_file, public_dir, soup)
            if scope is None:
                continue

            hrefs = extract_article_links(scope)
            if not hrefs:
                continue

            post_url = canonical_post_url(site_url, html_file, public_dir, soup)
            post_title, post_excerpt = extract_post_metadata(soup, scope)

            seen_in_this_post: set[str] = set()
            for href in hrefs:
                paper_id = extract_arxiv_id(href)
                if not paper_id or paper_id in seen_in_this_post:
                    continue
                seen_in_this_post.add(paper_id)

                key = f"{post_url}|{paper_id}"
                if key in sent:
                    skipped_seen += 1
                    logging.debug(f"Already accepted: {key}")
                    continue

                prev_unverified = unverified.get(key)
                if prev_unverified and is_in_cooldown(
                    prev_unverified[3], today=today, cooldown_days=retry_cooldown_days
                ):
                    skipped_cooldown += 1
                    logging.debug(
                        f"In cooldown ({prev_unverified[3]}): {key}"
                    )
                    continue

                if dry_run:
                    logging.info(f"[dry-run] would POST {paper_id} from {post_url}")
                    new_sent += 1
                    continue

                if posted_count > 0 and delay > 0:
                    time.sleep(delay)
                posted_count += 1

                ok, status, excerpt = send_trackback(
                    paper_id,
                    post_url,
                    post_title,
                    post_excerpt,
                    site_url,
                    session=session,
                )
                if ok:
                    append_log(log_file, key)
                    sent.add(key)
                    if key in unverified:
                        del unverified[key]
                        unverified_dirty = True
                    new_sent += 1
                else:
                    unverified[key] = (
                        post_url,
                        paper_id,
                        str(status),
                        today_iso,
                        excerpt,
                    )
                    unverified_dirty = True
                    new_unverified += 1

        if unverified_dirty and not dry_run:
            save_unverified(unverified_log, unverified)

        logging.info(
            f"[bold green]Done.[/] dedup-skipped=[cyan]{skipped_seen}[/] "
            f"cooldown-skipped=[cyan]{skipped_cooldown}[/] "
            f"newly-accepted=[green]{new_sent}[/] "
            f"unverified=[yellow]{new_unverified}[/]"
        )

        if verify and not dry_run:
            logging.info(
                f"Verifying confirmed papers from {log_file} against export.arxiv.org..."
            )
            unique_papers = sorted({k.split("|", 1)[1] for k in sent})
            visible = 0
            missing = 0
            inconclusive = 0
            for idx, pid in enumerate(unique_papers):
                if idx > 0 and delay > 0:
                    time.sleep(min(delay, 0.25))
                r = verify_accepted(pid, session=session)
                if r is True:
                    visible += 1
                elif r is False:
                    missing += 1
                else:
                    inconclusive += 1
            logging.info(
                f"verify: visible=[green]{visible}[/] "
                f"missing(404)=[yellow]{missing}[/] "
                f"inconclusive=[red]{inconclusive}[/]  "
                f"(missing>0 over many days suggests editorial-queue stuck; "
                f"consider emailing help@arxiv.org to whitelist {BLOG_NAME!r})"
            )


if __name__ == "__main__":
    main()
