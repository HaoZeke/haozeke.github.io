import assert from "node:assert/strict";
import test from "node:test";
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
    const files = site();
    assert.ok(files[path].includes(from));
    files[path] = files[path].replace(from, to);
    const { errors } = run(files);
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
