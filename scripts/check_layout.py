#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["playwright>=1.50,<2"]
# ///
"""Measure the post list and service links in Chromium, including the CSS without JS."""

import argparse
import mimetypes
import shutil
from pathlib import Path
from urllib.parse import unquote, urlsplit

from playwright.sync_api import sync_playwright


def serve(route, root, host):
    url = urlsplit(route.request.url)
    if url.netloc != host:
        return route.abort()
    if root is None:
        return route.continue_()
    path = root / unquote(url.path.lstrip("/"))
    if path.is_dir():
        path /= "index.html"
    path = path.resolve()
    if not path.is_relative_to(root) or not path.is_file():
        return route.fulfill(status=404, body="")
    mime = mimetypes.guess_type(path)[0] or "application/octet-stream"
    return route.fulfill(path=path, content_type=mime)


MEASURE = """() => {
  const all = selector => [...document.querySelectorAll(selector)];
  const box = node => node.getBoundingClientRect();
  const size = node => parseFloat(getComputedStyle(node).fontSize);
  const spread = values => values.length ? Math.max(...values) - Math.min(...values) : 0;
  const entries = all('.archive-entry');
  const links = all('.site-services a');
  const sources = all('.archive-source');
  const columns = ['time', '.archive-title', '.archive-duration', '.archive-source'];
  const h1 = document.querySelector('main h1');
  const titleSizes = all('.archive-title').map(size);
  return {
    background: getComputedStyle(document.body).backgroundColor,
    width: document.documentElement.scrollWidth,
    body: size(document.body),
    heading: h1 ? size(h1) : 0,
    title: titleSizes.length ? Math.max(...titleSizes) : 0,
    visible: entries.filter(e => box(e).bottom + scrollY <= innerHeight).length,
    shifts: columns.map(s => spread(all('.archive-entry ' + s).map(e => box(e).x))),
    mismatches: sources.filter(a => {
      const target = a.closest('li')?.querySelector('.archive-title')?.href;
      return !target || a.href !== target + '#article-code';
    }).map(e => e.href),
    links: links.map(a => [size(a), box(a).width, box(a).height,
                           a.querySelector('svg')?.getBBox().width ?? 0]),
    clipped: all('.archive-entry > *, header a, footer a').filter(e =>
      e.offsetWidth && e.scrollWidth > e.offsetWidth + 2 && getComputedStyle(e).display !== 'inline'
    ).map(e => e.innerText),
  };
}"""


def problems(data, width):
    if data["width"] != width or data["clipped"]:
        yield f"page width {data['width']}, clipped {data['clipped']}"
    if data["title"] > data["body"] * 1.1 or data["title"] >= data["heading"] * 0.7:
        yield f"archive titles measure {data['title']}px"
    if data["visible"] < (6 if width >= 900 else 3):
        yield f"only {data['visible']} rows visible"
    if max(data["shifts"]) > 1:
        yield f"columns displaced by {data['shifts']}px"
    if data["mismatches"]:
        yield f"code link points to a different post {data['mismatches']}"
    links = data["links"]
    if len(links) != 4 or any(icon < 10 or height < 44 for _, _, height, icon in links):
        yield f"missing service link, icon or small hit area {links}"
    if links and any(max(col) - min(col) > 1 for col in list(zip(*links))[:3]):
        yield f"inconsistent service links {links}"


def check(browser, args, width, scripts):
    name = str(width) if scripts else f"{width}-nojs"
    ctx = browser.new_context(
        viewport={"width": width, "height": 910},
        java_script_enabled=scripts,
        reduced_motion="reduce",
        color_scheme="dark",
    )
    try:
        host = urlsplit(args.url).netloc
        ctx.route("**/*", lambda route: serve(route, args.root, host))
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda err: errors.append(f"{name} {err}"))
        page.goto(args.url.rstrip("/") + "/posts/", wait_until="load")
        page.locator(".archive-entry").first.wait_for()
        page.evaluate("document.fonts.ready")
        previous = None
        for scheme in ("dark", "light") if scripts else ("default",):
            if scripts:
                toggle = page.locator("#toggleTheme")
                if toggle.get_attribute("aria-pressed") != str(scheme == "dark").lower():
                    toggle.click()
            label = f"{name}-{scheme}"
            page.evaluate("window.scrollTo(0, 0)")
            data = page.evaluate(MEASURE)
            if previous == data["background"]:
                errors.append(f"{label} unchanged background {previous}")
            previous = data["background"]
            errors.extend(f"{label} {problem}" for problem in problems(data, width))
            print(
                f"{label}   {data['visible']} rows   {data['title']}px   {previous}",
                flush=True,
            )
            if args.screenshots:
                page.screenshot(path=args.screenshots / f"{label}.png")
                page.locator("footer.footer").screenshot(
                    path=args.screenshots / f"{label}-footer.png"
                )
        return errors
    finally:
        ctx.close()


def _find_chromium() -> str | None:
    for name in ("chromium", "chromium-browser", "google-chrome"):
        found = shutil.which(name)
        if found:
            return found
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group()
    target.add_argument(
        "--root", type=Path, help="Hugo output directory (default public)"
    )
    target.add_argument("--url", help="test a deployed site instead")
    parser.add_argument("--screenshots", type=Path)
    args = parser.parse_args()
    if not args.url:
        args.root = (args.root or Path("public")).resolve()
        if not (args.root / "posts/index.html").is_file():
            parser.error(f"Missing {args.root}/posts/index.html")
        args.url = "https://rgoswami.me"
    if args.screenshots:
        args.screenshots.mkdir(parents=True, exist_ok=True)

    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=_find_chromium())
        for width in (320, 375, 700, 900, 975, 1440, 1545):
            errors.extend(check(browser, args, width, True))
        for width in (375, 1545):
            errors.extend(check(browser, args, width, False))
        browser.close()
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    main()
