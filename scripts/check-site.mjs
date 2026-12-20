// Check the pages Hugo publishes. No request should depend on a live server.
import { readFileSync, statSync } from "node:fs";
import { join, resolve, sep } from "node:path";
import { pathToFileURL } from "node:url";
import { parse, parseFragment } from "parse5";

const attr = (node, name) => node.attrs?.find(x => x.name === name)?.value;
const has = (node, name) => attr(node, "class")?.split(/\s+/).includes(name);
const content = node => node.value ?? (node.childNodes || []).map(content).join("");
const label = node => content(node).replace(/\s+/g, " ").trim();

function* elements(node) {
  if (node.tagName) yield node;
  for (const child of node.childNodes || []) yield* elements(child);
}

function links(node) {
  return [...elements(node)].filter(n => n.tagName === "a");
}

function localPath(url) {
  const path = decodeURIComponent(url.pathname);
  if (path.split("/").includes("..") || path.includes("\0")) throw Error("Unsafe URL " + url);
  return path;
}

// An Org export can put the two ends of a display in different paragraphs.
// Check the prose, including spans inserted by the reading controls, but
// leave literal TeX in code samples alone.
function splitDisplay(paragraph) {
  const text = node => node.tagName === "code" ? "" :
    node.value ?? (node.childNodes || []).map(text).join("");
  const stack = [];
  for (const token of text(paragraph).matchAll(/(?<!\\)\\(?:([\[\]])|(begin|end)\{([a-zA-Z*]+)\})/g)) {
    const [, bracket, action, env] = token;
    if (bracket === "[" || action === "begin") stack.push(env || "]");
    else if (stack.pop() !== (env || "]")) return true;
  }
  return stack.length !== 0;
}

function sourceRow(el, name, report) {
  const series = has(el, "series-entry");
  const fields = [...elements(el)];
  const titles = fields.filter(node => has(node, series ? "series-part" : "archive-title"));
  const sources = fields.filter(node => has(node, series ? "series-source" : "archive-source"));
  const title = titles[0];
  const path = title && (attr(title, "aria-current") === "page" ? name : attr(title, "href"));
  if (titles.length !== 1 || !path) report(name, "missing or ambiguous article link");
  for (const link of sources) {
    if (link.tagName !== "a" || attr(link, "href") !== path + "#article-code" ||
        !attr(link, "aria-label")?.startsWith("Code for ")) report(name, "wrong code link for " + path);
  }
  return { path, count: sources.length };
}

function checkAuthors(doc, name, report) {
  const names = [], metadata = new Map(), posts = [];
  let entries = 0;
  for (const el of elements(doc)) {
    if (has(el, "h-entry")) entries++;
    if (has(el, "p-author")) names.push(label(el));
    if (el.tagName === "meta") metadata.set(attr(el, "name"), attr(el, "content"));
    if (el.tagName === "script" && attr(el, "type") === "application/ld+json") {
      try {
        const schema = JSON.parse(content(el));
        for (const node of schema["@graph"] ?? [schema]) {
          if (node["@type"] === "BlogPosting") posts.push(node);
        }
      } catch {
        report(name, "invalid JSON-LD");
      }
    }
  }
  if (entries !== 1 || !names.length || names.some(n => !n) ||
      metadata.get("author") !== names.join(", ") || metadata.get("prism.genre") !== "blogentry")
    report(name, "inconsistent article byline or genre");
  if (posts.length !== 1 || !sameAuthors(posts[0].author, names)) report(name, "wrong BlogPosting author");
  return names;
}

function sameAuthors(authors, names) {
  return Array.isArray(authors) && authors.length === names.length &&
    authors.every((author, i) => author?.name === names[i]);
}

const labelable = new Set(["button", "input", "meter", "output", "progress", "select", "textarea"]);

function inspect(doc, name, report, fragment = false) {
  const ids = new Set(), byId = new Map(), refs = [], parts = [], positions = new Map(), topics = new Map();
  const readingLists = new Map(), rows = [], checkboxes = [], labelsFor = new Set(), wrapped = new Set();
  let hasCheckout = false;
  const archive = /^\/series\/[^/]+\/$/.test(name);
  let main = 0, headings = 0, title = "";
  for (const el of elements(doc)) {
    const tag = el.tagName;
    const id = attr(el, "id");
    if (id) {
      if (ids.has(id)) report(name, "duplicate #" + id);
      ids.add(id);
      byId.set(id, el);
    }
    if (tag === "label" && label(el)) {
      const target = attr(el, "for");
      if (target) labelsFor.add(target);
      else {
        const control = [...elements(el)].find(node =>
          labelable.has(node.tagName) && (node.tagName !== "input" || attr(node, "type")?.toLowerCase() !== "hidden"));
        if (control) wrapped.add(control);
      }
    }
    if (tag === "input" && attr(el, "type")?.toLowerCase() === "checkbox") checkboxes.push(el);
    if (tag === "aside" && id === "article-code" && has(el, "post-code")) hasCheckout = true;
    if (has(el, "archive-entry") || has(el, "series-entry")) rows.push(sourceRow(el, name, report));
    if (tag === "main") main++;
    if (tag === "h1") {
      title = label(el);
      headings++;
    }
    if (tag === "img" && !attr(el, "alt")?.trim() && attr(el, "role") !== "presentation" &&
        attr(el, "aria-hidden") !== "true") report(name, "missing alt for " + attr(el, "src"));
    if (tag === "p" && splitDisplay(el)) report(name, "split display math delimiter");
    const ref = tag === "a" ? attr(el, "href") :
      ["img", "source", "audio", "video"].includes(tag) ? attr(el, "src") : null;
    if (ref) refs.push(ref);
    if (archive && has(el, "series-part") && tag === "a") parts.push(ref);
    if (tag === "nav" && has(el, "series-index")) {
      const series = attr(links(el)[0] || {}, "href");
      const entries = [...elements(el)].filter(node => has(node, "series-part"));
      const current = node => attr(node, "aria-current") === "page";
      if (!series || readingLists.has(series) || entries.filter(current).length !== 1)
        report(name, "invalid reading list for " + series);
      readingLists.set(series, entries.map(node => current(node) ? name : attr(node, "href")));
    }
    if (has(el, "series-position")) {
      const group = links(el);
      const series = attr(group[0] || {}, "href");
      const adjacent = prefix => group.filter(a => attr(a, "aria-label")?.startsWith(prefix))
        .map(a => attr(a, "href"));
      if (!series || positions.has(series)) report(name, "invalid series navigation");
      positions.set(series, {
        position: label(el).match(/Part \d+ of \d+/)?.[0],
        previous: adjacent("Previous part,"),
        next: adjacent("Next part,"),
      });
    }
    if (has(el, "article-terms")) {
      for (const a of links(el)) topics.set(attr(a, "href"), label(a));
    }
  }
  for (const box of checkboxes) {
    const id = attr(box, "id");
    const labelledBy = (attr(box, "aria-labelledby") || "").trim().split(/\s+/).filter(Boolean);
    const named = Boolean(attr(box, "aria-label")?.trim() || attr(box, "title")?.trim() ||
      (id && labelsFor.has(id)) || wrapped.has(box) ||
      labelledBy.some(ref => byId.has(ref) && label(byId.get(ref))));
    if (!named) report(name, "unlabelled checkbox");
  }
  if (!fragment && (main !== 1 || headings !== 1 || !title)) report(name, "expected one main and one named h1");
  const authors = /^\/(?:posts|snippets)\/[^/]+\/$/.test(name) ? checkAuthors(doc, name, report) : [];
  return { ids, refs, parts, positions, topics, title, readingLists, rows, hasCheckout, authors };
}

function checkOrder(pages, report) {
  for (const [url, { parts, positions, readingLists, rows }] of pages) {
    for (const { path, count } of rows) {
      const target = pages.get(path);
      if (!target || count !== Number(target.hasCheckout)) report(url, "wrong code link count for " + path);
    }
    if (/^\/series\/[^/]+\/$/.test(url) && !parts.length) report(url, "empty series");
    if (new Set(parts).size !== parts.length) report(url, "duplicate series entry");
    parts.forEach((part, i) => {
      const nav = pages.get(part)?.positions.get(url);
      const number = "Part " + (i + 1) + " of " + parts.length;
      if (nav?.position !== number || nav.previous.join() !== (parts[i-1] || "") ||
          nav.next.join() !== (parts[i+1] || "")) report(url, "wrong reading order at " + part);
    });
    for (const series of positions.keys()) {
      if (!pages.get(series)?.parts.includes(url)) report(url, "absent from " + series);
    }
    for (const [series, list] of readingLists) {
      const archive = pages.get(series)?.parts;
      if (!positions.has(series) || !archive || archive.length !== list.length ||
          list.some((path, i) => path !== archive[i])) report(url, "wrong chapter list for " + series);
    }
  }
}

function checkIndex(index, articles, pages, base, report) {
  const seen = new Set();
  for (const entry of index) {
    const url = new URL(entry.link, base);
    const path = localPath(url);
    const page = pages.get(path);
    if (url.origin !== base.origin || !articles.has(path) || seen.has(path) || !entry.title ||
        entry.section !== path.split("/")[1]) report("index.json", "invalid entry " + path);
    seen.add(path);
    const links = new Set();
    for (const { kind, title, path: term } of entry.terms) {
      if (!term.startsWith("/" + kind + "/") || !title || links.has(term) ||
          pages.get(term)?.title !== title || page?.topics.get(term) !== title)
        report(path, "inconsistent topic " + term + " in search");
      links.add(term);
    }
    if (page && links.size !== page.topics.size) report(path, "missing topics in search");
  }
  for (const path of articles) if (!seen.has(path)) report("index.json", "missing " + path);
}

function unescapeXml(text) {
  return text.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);/g, (_, entity) => {
    if (entity === "amp") return "&";
    if (entity === "lt") return "<";
    if (entity === "gt") return ">";
    if (entity === "quot") return '"';
    if (entity === "apos") return "'";
    if (entity.startsWith("#x")) return String.fromCodePoint(parseInt(entity.slice(2), 16));
    return String.fromCodePoint(parseInt(entity.slice(1), 10));
  }).trim();
}

function checkRss(xml, feedPath, articles, pages, base, report) {
  const items = [...xml.matchAll(/<item\b[^>]*>([\s\S]*?)<\/item>/g)];
  if (!items.length) {
    report(feedPath, "empty RSS feed");
    return;
  }
  for (const [, body] of items) {
    const linkMatch = body.match(/<link>([\s\S]*?)<\/link>/);
    if (!linkMatch) {
      report(feedPath, "missing item link");
      continue;
    }
    const url = new URL(unescapeXml(linkMatch[1]), base);
    const path = localPath(url);
    if (url.origin !== base.origin || !articles.has(path)) continue;
    const creators = [...body.matchAll(/<dc:creator>([\s\S]*?)<\/dc:creator>/g)].map(m => unescapeXml(m[1]));
    const expected = pages.get(path)?.authors || [];
    if (!creators.length || creators.length !== expected.length || creators.some((name, i) => name !== expected[i]))
      report(feedPath + " " + path, "wrong RSS creator");
  }
}

export function checkSite(read, exists) {
  const errors = new Set();
  const report = (name, reason) => errors.add(name + ": " + reason);
  const pages = new Map();
  const urls = [...elements(parseFragment(read("/sitemap.xml")))].filter(el => el.tagName === "loc");
  if (!urls.length) throw Error("No URLs in sitemap.xml");
  const base = new URL("/", label(urls[0]));
  for (const el of urls) {
    const url = new URL(label(el));
    const path = localPath(url);
    if (url.origin !== base.origin || pages.has(path)) report("sitemap.xml", "invalid entry " + url);
    pages.set(path, inspect(parse(read(path)), path, report));
  }

  function checkLinks(from, refs, name) {
    for (const href of refs) {
      const url = new URL(href, new URL(from, base));
      if (url.hostname !== base.hostname) continue;
      const path = localPath(url);
      const target = pages.get(path) ?? pages.get(path + "/");
      if (!target && !exists(path)) report(name, "missing " + path);
      const anchor = decodeURIComponent(url.hash.slice(1)).split(":~:text=")[0];
      if (target && anchor && !target.ids.has(anchor)) report(name, "missing " + path + "#" + anchor);
    }
  }
  for (const [path, page] of pages) checkLinks(path, page.refs, path);
  checkOrder(pages, report);
  const articles = new Set([...pages.keys()].filter(p => /^\/(posts|snippets)\/.+\/$/.test(p)));
  if (!pages.has("/") || !articles.size) report("sitemap.xml", "missing home or articles");
  checkIndex(JSON.parse(read("/index.json")), articles, pages, base, report);

  const feed = JSON.parse(read("/feed.json"));
  const seen = new Set();
  let last = Infinity;
  if (feed.items.length !== Math.min(20, articles.size)) report("feed.json", "unexpected entry count");
  for (const item of feed.items) {
    const url = new URL(item.url);
    const path = localPath(url);
    const date = Date.parse(item.date_published);
    if (url.origin !== base.origin || !articles.has(path) || seen.has(path) || item.id !== item.url ||
        !item.title || !item.content_html || !Number.isFinite(date) || date > last)
      report("feed.json", "invalid entry " + path);
    last = date;
    seen.add(path);
    const name = "feed.json " + path;
    if (!sameAuthors(item.authors, pages.get(path)?.authors || [])) report(name, "wrong feed byline");
    const fragment = inspect(parseFragment(item.content_html || ""), name, report, true);
    checkLinks(path, fragment.refs, name);
  }
  checkRss(read("/posts/index.xml"), "/posts/index.xml", articles, pages, base, report);
  for (const extraFeed of ["/snippets/index.xml", "/index.xml"]) {
    if (exists(extraFeed)) checkRss(read(extraFeed), extraFeed, articles, pages, base, report);
  }
  return { pages: pages.size, articles: articles.size, feed: seen.size, errors: [...errors] };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const root = resolve(process.argv[2] || "public");
  const file = path => {
    const name = join(root, path, path.endsWith("/") ? "index.html" : "");
    if (!name.startsWith(root + sep)) throw Error("Invalid site path " + name);
    return name;
  };
  const exists = path => statSync(file(path), { throwIfNoEntry: false })?.isFile();
  const result = checkSite(path => readFileSync(file(path), "utf8"), path => exists(path) || exists(path + "/"));
  console.log("Checked", result.pages, "pages,", result.articles, "search entries and", result.feed, "feed items");
  for (const message of result.errors) console.error(message);
  if (result.errors.length) process.exitCode = 1;
}
