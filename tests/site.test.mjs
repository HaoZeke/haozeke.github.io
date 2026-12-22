import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { checkSite } from "../scripts/check-site.mjs";

function site() {
  const base = "https://example.org";
  const group = "/series/letters/";
  const paths = ["/posts/a/", "/snippets/b/"];
  const tag = { title: "C++", kind: "tags", path: "/tags/cpp/" };
  const page = (title, body = "") => "<main><h1>" + title + "</h1>" + body + "</main>";
  const files = {
    "/": page("Home", '<a href="posts/a#one">Start</a>'),
    [group]: page("Letters", paths.map(p => '<a class=series-part href="' + p + '">Read</a>').join("")),
    [tag.path]: page(tag.title),
    "/chart.png": "plot",
  };
  const index = [], items = [];
  for (const [i, path] of paths.entries()) {
    const title = "Chapter " + (i + 1);
    const url = base + path;
    const content = '<p id=one>See <a href="#one">above</a>.</p><img alt="Plot" src="/chart.png">';
    const direction = i ? "Previous" : "Next";
    files[path] = page(title, content + '<nav class=series-position><a href="' + group +
      '">Letters</a> <span>Part ' + (i + 1) + ' of 2</span><a aria-label="' + direction +
      ' part, Chapter" href="' + paths[1-i] + '">Go</a></nav>' +
      '<nav class=article-terms><a href="/tags/cpp/">C++</a></nav>');
    const author = i ? "Emmy" : "Ada";
    const authors = [{ name: author }];
    const schema = { "@graph": [{ "@type": "BlogPosting", author: authors }] };
    files[path] = '<meta name=author content="' + author + '"><meta name=prism.genre content=blogentry>' +
      '<script type="application/ld+json">' + JSON.stringify(schema) + '</script>' +
      '<article class=h-entry><span class=p-author>' + author + '</span>' + files[path] + '</article>';
    index.push({ title, link: url, section: path.split("/")[1], terms: [tag] });
    items.push({ authors, id: url, url, title, date_published: "2026-04-0" + (2-i), content_html: content });
  }
  files["/sitemap.xml"] = '<urlset>' + Object.keys(files).filter(p => p.endsWith("/"))
    .map(p => "<url><loc>" + base + p + "</loc></url>").join("") + "</urlset>";
  files["/index.json"] = JSON.stringify(index);
  files["/feed.json"] = JSON.stringify({ items });
  files["/posts/index.xml"] = '<rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>' +
    '<item><title>Chapter 1</title><link>' + base + '/posts/a/</link><dc:creator>Ada</dc:creator></item>' +
    '</channel></rss>';
  return files;
}

const run = files => checkSite(path => files[path], path => Object.hasOwn(files, path));

// Errors after changing one file. The text has to be there, or the case would pass without testing anything.
function errorsAfter(path, from, to) {
  const files = site();
  assert.ok(files[path].includes(from), from);
  files[path] = files[path].replace(from, () => to);
  return run(files).errors;
}

test("a post and a snippet share their archive, article navigation, search and feed", () => {
  assert.deepEqual(run(site()), { pages: 5, articles: 2, feed: 2, errors: [] });
});

for (const [description, path, from, to, reason] of [
  ["missing landmark", "/", "<main>", "<div>", "one main"],
  ["duplicate heading", "/", "<main>", "<main><h1>Extra</h1>", "one named h1"],
  ["bad bookmark", "/", "#one", "#wrong", "missing /posts/a#wrong"],
  ["duplicate ID", "/posts/a/", "<img", "<img id=one", "duplicate #one"],
  ["missing figure", "/posts/a/", "chart.png", "foo.png", "missing /foo.png"],
  ["missing alternative", "/posts/a/", 'alt="Plot"', "", "missing alt"],
  ["split formula", "/posts/a/", "See", "\\[</p><p>See", "split display"],
  ["back link", "/snippets/b/", 'href="/posts/a/"', 'href="/snippets/b/"', "wrong reading order"],
  ["series count", "/posts/a/", "1 of 2", "1 of 3", "wrong reading order"],
  ["contents", "/series/letters/", "series-part", "unrelated", "absent from"],
  ["topic misspelling", "/index.json", "C++", "Cpp", "inconsistent topic"],
  ["byline", "/posts/a/", "p-author>Ada", "p-author>Other", "article byline"],
  ["article type", "/posts/a/", "blogentry", "journal", "article byline"],
  ["metadata", "/posts/a/", '"name":"Ada"', '"name":"Other"', "BlogPosting author"],
  ["feed author", "/feed.json", '"name":"Ada"', '"name":"Other"', "feed byline"],
  ["rss creator", "/posts/index.xml", "<dc:creator>Ada</dc:creator>", "<dc:creator>Other</dc:creator>", "wrong RSS creator"],
  ["missing rss creator", "/posts/index.xml", "<dc:creator>Ada</dc:creator>", "", "wrong RSS creator"],
  ["feed image", "/feed.json", 'alt=\\"Plot\\"', "", "missing alt"],
  ["feed order", "/feed.json", "2026-04-02", "2026-01-01", "invalid entry"],
]) {
  test("report " + description, () => {
    const errors = errorsAfter(path, from, to);
    assert.ok(errors.some(e => e.includes(reason)), errors.join("\n"));
  });
}

test("a missing search entry or feed item is an error", () => {
  const files = site();
  files["/index.json"] = "[]";
  files["/feed.json"] = '{"items":[]}';
  const { errors } = run(files);
  assert.equal(errors.filter(e => e.includes("index.json: missing")).length, 2);
  assert.ok(errors.includes("feed.json: unexpected entry count"));
});

test("a post can have a different position in two series containing the same chapters", () => {
  const files = site();
  const group = "/series/numbers/";
  files["/sitemap.xml"] = files["/sitemap.xml"].replace("</urlset>",
    "<url><loc>https://example.org/series/numbers/</loc></url></urlset>");
  files[group] = '<main><h1>Numbers</h1><a class=series-part href="/snippets/b/">B</a>' +
    '<a class=series-part href="/posts/a/">A</a></main>';
  const paths = ["/posts/a/", "/snippets/b/"];
  const list = (series, chapters, current) => '<nav class=series-index><a href="' + series + '">All</a>' +
    chapters.map(p => p === current ? '<span class=series-part aria-current=page>Here</span>' :
      '<a class=series-part href="' + p + '">Another chapter</a>').join("") + "</nav>";
  for (const [i, p] of paths.entries()) {
    const direction = i ? "Next" : "Previous";
    files[p] += '<nav class=series-position><a href="' + group + '">Numbers</a> <span>Part ' +
      (2-i) + ' of 2</span><a aria-label="' + direction + ' part, Chapter" href="' +
      paths[1-i] + '">Go</a></nav>' + list("/series/letters/", paths, p) +
      list(group, [...paths].reverse(), p);
  }
  assert.deepEqual(run(files).errors, []);
  files[paths[0]] = files[paths[0]].replace(list(group, [...paths].reverse(), paths[0]), list(group, paths, paths[0]));
  assert.ok(run(files).errors.includes("/posts/a/: wrong chapter list for " + group));
  files[paths[1]] = files[paths[1]].replace("aria-current=page", "aria-current=false");
  assert.ok(run(files).errors.includes("/snippets/b/: invalid reading list for /series/letters/"));
});

test("each paragraph contains a complete display, ignoring quoted TeX", () => {
  const files = site();
  const path = "/posts/a/";
  const original = files[path] + '<p><code>\\[</code> opens a display.</p>';
  const matrix = "\\begin{pmatrix}1 & 2\\\\3 & 4\\end{pmatrix}";
  files[path] = original + "<p>\\[\\left(" + matrix + "\\right)\\]</p>";
  assert.deepEqual(run(files).errors, []);
  for (const broken of [
    "\\[\\left(</p><p>" + matrix + "</p><p>\\right)\\]",
    "\\begin{align*}x</p><p>=1\\end{align*}",
    "\\begin{equation}" + matrix + "\\end{align}",
  ]) {
    files[path] = original + "<p>" + broken + "</p>";
    assert.ok(run(files).errors.includes(path + ": split display math delimiter"));
  }
});

test("the archive and chapter lists link to the checkout of their own article", () => {
  const path = "/posts/a/";
  const source = '<aside id="article-code" class="post-code"></aside>';
  for (const section of ["archive", "series", "current"]) {
    const current = section === "current";
    const owner = current ? path : "/";
    const style = current ? "series" : section;
    const item = current ? '<span class=series-part aria-current=page>A</span>' :
      '<a class=' + style + (style === "series" ? "-part" : "-title") + ' href="' + path + '">A</a>';
    const code = '<a class=' + style + '-source href="' + path + '#article-code" aria-label="Code for A">Code</a>';
    const example = (links, panel = source) => {
      const files = site();
      files[path] += panel;
      files[owner] += '<div class="' + style + '-entry">' + item + links + '</div>';
      return run(files).errors;
    };
    assert.deepEqual(example(code), []);
    assert.deepEqual(example("", ""), []);
    for (const invalid of [example(""), example(code + code), example(code, "")])
      assert.ok(invalid.some(e => e.includes("code link count")));
    const wrong = example(code.replace(path, "/snippets/b/"));
    assert.ok(wrong.some(e => e.includes("wrong code link")));
  }
});

test("checkboxes require an accessible name", () => {
  const path = "/posts/a/";
  for (const valid of [
    '<label><input type="checkbox"> Posts</label>',
    '<label for="cb">Filter</label><input id="cb" type="checkbox">',
    '<input type="checkbox" aria-label="Include snippets">',
    '<span id="lbl">Notes</span><input type="checkbox" aria-labelledby="lbl">',
  ]) {
    const files = site();
    files[path] += valid;
    assert.deepEqual(run(files).errors, []);
  }
  for (const invalid of [
    '<li><input disabled="" type="checkbox"> Item</li>',
    '<input type="checkbox" aria-label="   ">',
    '<input type="checkbox" aria-labelledby="missing">',
  ]) {
    const files = site();
    files[path] += invalid;
    assert.ok(run(files).errors.includes(path + ": unlabelled checkbox"));
  }
});

test("a malformed link is reported and the rest is still checked", () => {
  for (const href of ["https://[", "/bad%ZZ", "#%E0%A4%A"]) {
    assert.deepEqual(errorsAfter("/posts/a/", 'href="#one"', 'href="' + href + '"'),
      ["/posts/a/: malformed URL " + href]);
  }
});

test("another port is another site, but plain http is not", () => {
  const link = href => errorsAfter("/posts/a/", 'href="#one"', 'href="' + href + '"');
  assert.deepEqual(link("https://example.org:8443/nowhere"), []);
  assert.deepEqual(link("http://example.org/nowhere"), ["/posts/a/: missing /nowhere"]);
});

const listed = (files, url) =>
  files["/sitemap.xml"].replace("</urlset>", "<url><loc>" + url + "</loc></url></urlset>");

test("a bad sitemap entry is reported and the rest is still checked", () => {
  for (const [url, reason] of [
    ["https://[", "invalid entry https://["],
    ["https://elsewhere.org/", "invalid entry https://elsewhere.org/"],
    ["https://example.org/posts/a/", "invalid entry https://example.org/posts/a/"],
    ["https://example.org/posts/gone/", "missing /posts/gone/"],
  ]) {
    const files = site();
    files["/sitemap.xml"] = listed(files, url);
    assert.deepEqual(run(files).errors, ["sitemap.xml: " + reason]);
  }
});

test("a further page of an archive is not an article", () => {
  const files = site();
  files["/posts/page/2/"] = "<main><h1>Posts</h1></main>";
  files["/sitemap.xml"] = listed(files, "https://example.org/posts/page/2/");
  assert.deepEqual(run(files), { pages: 6, articles: 2, feed: 2, errors: [] });
});

test("an invalid feed date does not hide a later entry that is out of order", () => {
  const files = site();
  const path = "/posts/c/";
  const url = "https://example.org" + path;
  files["/sitemap.xml"] = listed(files, url);
  files[path] = files["/posts/a/"].replace(/<nav class=series-position>.*?<\/nav>/, "");
  const index = JSON.parse(files["/index.json"]);
  files["/index.json"] = JSON.stringify([...index, { ...index[0], link: url }]);
  const { items: [first, second] } = JSON.parse(files["/feed.json"]);
  second.date_published = "soon";
  const third = { ...first, id: url, url, date_published: "2026-05-01" };
  files["/feed.json"] = JSON.stringify({ items: [first, second, third] });
  assert.deepEqual(run(files).errors,
    ["feed.json: invalid entry /snippets/b/", "feed.json: invalid entry /posts/c/"]);
});

test("a malformed feed URL is reported", () => {
  assert.deepEqual(errorsAfter("/feed.json", '"url":"https://example.org/posts/a/"', '"url":"https://["'),
    ["feed.json: invalid entry https://["]);
});

test("an unreadable feed is one error, and the rest is still checked", () => {
  for (const feed of [undefined, "{", "null", '{"version":"1.1"}']) {
    const files = site();
    files["/feed.json"] = feed;
    files["/"] = files["/"].replace("#one", "#wrong");
    assert.deepEqual(run(files).errors, ["/: missing /posts/a#wrong", "feed.json: missing or invalid feed"]);
  }
});

test("every candidate in a srcset is checked, and a URL may contain commas", () => {
  for (const image of [
    '<img alt="Plot" src="/chart.png" srcset="SET">',
    '<picture><source srcset="SET"><img alt="Plot" src="/chart.png"></picture>',
  ]) {
    const example = srcset => {
      const files = site();
      files["/plot,wide.png"] = "plot";
      files["/posts/a/"] += image.replace("SET", srcset);
      return run(files).errors;
    };
    assert.deepEqual(example("/chart.png 1x, /plot,wide.png 2x"), []);
    assert.deepEqual(example("/chart.png, /gone.png 2x"), ["/posts/a/: missing /gone.png"]);
  }
});

test("an RSS creator may use character references and CDATA", () => {
  const creator = name => errorsAfter("/posts/index.xml", "<dc:creator>Ada<", "<dc:creator>" + name + "<");
  assert.deepEqual(creator("&#65;d&#x61;"), []);
  assert.deepEqual(creator("<![CDATA[Ada]]>"), []);
  for (const invalid of ["&#x110000;", "&#xD800;", "&#0;"])
    assert.deepEqual(creator("Ada" + invalid), ["/posts/index.xml /posts/a/: wrong RSS creator"]);
});

test("an RSS creator is not taken from markup quoted in the article", () => {
  const creator = "<dc:creator>Ada</dc:creator>";
  const quoted = "<content:encoded><![CDATA[</item><dc:creator>Other</dc:creator>]]></content:encoded>";
  assert.deepEqual(errorsAfter("/posts/index.xml", creator, quoted + creator), []);
  assert.deepEqual(errorsAfter("/posts/index.xml", creator, quoted), ["/posts/index.xml /posts/a/: wrong RSS creator"]);
});

test("an RSS item is an article on this site", () => {
  for (const link of ["https://example.org/about/", "https://elsewhere.org/posts/a/", "/posts/a/", "https://["])
    assert.deepEqual(errorsAfter("/posts/index.xml", "https://example.org/posts/a/", link),
      ["/posts/index.xml: invalid item " + link]);
});

test("the posts have a feed", () => {
  const files = site();
  delete files["/posts/index.xml"];
  assert.deepEqual(run(files).errors, ["/posts/index.xml: missing feed"]);
});

test("the byline belongs to the article and not to a webmention", () => {
  const mention = '<div class="p-comment h-cite"><a class="p-author h-card">Grace</a></div>';
  assert.deepEqual(errorsAfter("/posts/a/", "</article>", mention + "</article>"), []);
  assert.deepEqual(errorsAfter("/posts/a/", "class=p-author", 'class="p-author h-card"'), []);
});

test("JSON-LD can be a list instead of a graph", () => {
  const post = '{"@type":"BlogPosting","author":[{"name":"Ada"}]}';
  assert.deepEqual(errorsAfter("/posts/a/", '{"@graph":[' + post + "]}", "[" + post + "]"), []);
});

test("a display can end right after a line break", () => {
  assert.deepEqual(errorsAfter("/posts/a/", "See", "\\[x \\\\\\] See"), []);
  assert.deepEqual(errorsAfter("/posts/a/", "See", "\\[x \\\\] See"), ["/posts/a/: split display math delimiter"]);
});

test("a reading list without a link to its series is one error", () => {
  const files = site();
  files["/posts/a/"] += "<nav class=series-index><span class=series-part aria-current=page>Here</span></nav>";
  assert.deepEqual(run(files).errors, ["/posts/a/: invalid reading list for a series without a link"]);
});

test("series links may be absolute or percent-encoded", () => {
  const example = (paths, from, to) => {
    const files = site();
    for (const path of paths) {
      assert.ok(files[path].includes(from), path);
      files[path] = files[path].replaceAll(from, to);
    }
    return run(files).errors;
  };
  const host = "https://example.org";
  assert.deepEqual(example(["/series/letters/", "/posts/a/"], 'href="/snippets/', 'href="' + host + "/snippets/"), []);
  assert.deepEqual(example(["/posts/a/", "/snippets/b/"], 'href="/series/', 'href="' + host + "/series/"), []);
  assert.deepEqual(example(["/series/letters/", "/snippets/b/"], "/posts/a/", "/posts/%61/"), []);
});

test("the web manifest names the site and its icons", () => {
  const path = "/site.webmanifest";
  const icon = { src: "/icon.png", sizes: "192x192" };
  const valid = { name: "Example", short_name: "Ex", icons: [icon] };
  const example = text => run({ ...site(), "/icon.png": "icon", [path]: text }).errors;
  assert.deepEqual(example(JSON.stringify(valid)), []);
  for (const [change, reason] of [
    [{ name: " " }, "missing name or short_name"],
    [{ short_name: undefined }, "missing name or short_name"],
    [{ icons: [] }, "missing or incomplete icons"],
    [{ icons: [{ src: icon.src }] }, "missing or incomplete icons"],
    [{ icons: [{ ...icon, src: "/gone.png" }] }, "missing /gone.png"],
  ]) assert.deepEqual(example(JSON.stringify({ ...valid, ...change })), [path + ": " + reason]);
  assert.deepEqual(example("{"), [path + ": invalid manifest"]);
});

test("a page only loads what the policy in _headers permits", () => {
  const policy = "default-src 'self'; script-src 'self' https://*.example.net; " +
    "img-src 'self' data: https:; frame-src https://video.example";
  const headers = "/css/*\n  Cache-Control: public\n\n/*\n  X-Frame-Options: DENY\n  Content-Security-Policy: " +
    policy + "\n\n/slides/*\n  Content-Security-Policy: default-src *\n";
  const example = (html, rules = headers) => {
    const files = { ...site(), "/_headers": rules };
    files["/posts/a/"] += html;
    return run(files).errors;
  };
  for (const permitted of [
    '<script src="/app.js"></script><script src="https://cdn.example.net/app.js"></script>',
    '<iframe src="https://video.example/1"></iframe><iframe src="about:blank"></iframe>',
    '<img alt="Dot" src="data:image/png;base64,AA=="><img alt="Map" src="https://tiles.example/1.png">',
    '<script type="application/json">{}</script>',
    '<form action="https://elsewhere.example/send"></form>',
  ]) assert.deepEqual(example(permitted), []);
  for (const [html, reason] of [
    ['<iframe src="https://talks.example/1"></iframe>', "frame-src blocks https://talks.example/1"],
    ['<script src="https://example.net/app.js"></script>', "script-src blocks https://example.net/app.js"],
    ['<link rel="stylesheet" href="https://fonts.example/a.css">', "style-src blocks https://fonts.example/a.css"],
    ["<script>start()</script>", "script-src blocks inline code"],
    ['<button onclick="start()">Go</button>', "script-src blocks inline code"],
  ]) {
    assert.deepEqual(example(html), ["/posts/a/: " + reason]);
    assert.deepEqual(example(html, "/*\n  X-Frame-Options: DENY\n"), []);
  }
});

test("the command also runs through a symbolic link", () => {
  const dir = mkdtempSync(join(tmpdir(), "check-site-"));
  try {
    const link = join(dir, "check.mjs");
    symlinkSync(fileURLToPath(new URL("../scripts/check-site.mjs", import.meta.url)), link);
    const { status, stderr } = spawnSync(process.execPath, [link, dir], { encoding: "utf8" });
    assert.notEqual(status, 0);
    assert.match(stderr, /sitemap\.xml/);
  } finally {
    rmSync(dir, { recursive: true });
  }
});
