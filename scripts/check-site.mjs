// Check the pages Hugo publishes. No request should depend on a live server.
import { readFileSync, realpathSync, statSync } from "node:fs";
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

// Path of an absolute URL on this site, or undefined for anything else.
function ownPath(href, base) {
  try {
    const url = new URL(href);
    return url.origin === base.origin ? localPath(url) : undefined;
  } catch {
    return undefined;
  }
}

const isArticle = path => /^\/(?:posts|snippets)\/.+\/$/.test(path) && !/\/page\/\d+\/$/.test(path);

// Follow a link found on the page at `from`. Returns null when it leaves the
// site and throws when it is malformed. A plain http link to the same host is
// still ours, while another port is another server.
function localTarget(href, from, base) {
  const url = new URL(href, new URL(from.split("/").map(encodeURIComponent).join("/"), base));
  if (!/^https?:$/.test(url.protocol) || url.host !== base.host) return null;
  return { path: localPath(url), anchor: decodeURIComponent(url.hash.slice(1)).split(":~:text=")[0] };
}

// Pages are listed by their decoded path, but a template may link to them by
// full or percent-encoded URL. checkLinks reports the links this leaves alone.
function pagePath(href, from, base) {
  try {
    return (href && localTarget(href, from, base)?.path) || href;
  } catch {
    return href;
  }
}

// Candidates are separated by commas, but a URL may contain commas itself.
function srcsetUrls(srcset = "") {
  const urls = [];
  for (let rest = srcset; (rest = rest.replace(/^[\s,]+/, ""));) {
    const [token] = rest.match(/^\S+/);
    const url = token.replace(/,+$/, "");
    urls.push(url);
    rest = rest.slice(token.length);
    if (url === token) rest = rest.replace(/^(?:[^,(]|\([^)]*\)?)*/, "");
  }
  return urls;
}

// An Org export can put the two ends of a display in different paragraphs.
// Check the prose, including spans inserted by the reading controls, but
// leave literal TeX in code samples alone. Pairs of backslashes are line
// breaks, so only an odd run starts a delimiter.
function splitDisplay(paragraph) {
  const text = node => node.tagName === "code" ? "" :
    node.value ?? (node.childNodes || []).map(text).join("");
  const stack = [];
  for (const token of text(paragraph).matchAll(/(?<!\\)(?:\\\\)*\\(?:([\[\]])|(begin|end)\{([a-zA-Z*]+)\})/g)) {
    const [, bracket, action, env] = token;
    if (bracket === "[" || action === "begin") stack.push(env || "]");
    else if (stack.pop() !== (env || "]")) return true;
  }
  return stack.length !== 0;
}

function sourceRow(el, name, base, report) {
  const series = has(el, "series-entry");
  const fields = [...elements(el)];
  const titles = fields.filter(node => has(node, series ? "series-part" : "archive-title"));
  const sources = fields.filter(node => has(node, series ? "series-source" : "archive-source"));
  const title = titles[0];
  const path = title && (attr(title, "aria-current") === "page" ? name : pagePath(attr(title, "href"), name, base));
  if (titles.length !== 1 || !path) report(name, "missing or ambiguous article link");
  for (const link of sources) {
    const href = attr(link, "href");
    if (link.tagName !== "a" || !href?.endsWith("#article-code") || pagePath(href, name, base) !== path ||
        !attr(link, "aria-label")?.startsWith("Code for ")) report(name, "wrong code link for " + path);
  }
  return { path, count: sources.length };
}

// Properties of a microformats2 item. A nested item, such as the h-cite of a
// webmention, keeps its own.
function* properties(item, name) {
  for (const child of item.childNodes || []) {
    if (has(child, name)) yield child;
    if (!attr(child, "class")?.split(/\s+/).some(c => /^h-[a-z]/.test(c))) yield* properties(child, name);
  }
}

function checkAuthors(doc, name, report) {
  const entries = [], metadata = new Map(), posts = [];
  for (const el of elements(doc)) {
    if (has(el, "h-entry")) entries.push(el);
    if (el.tagName === "meta") metadata.set(attr(el, "name"), attr(el, "content"));
    if (el.tagName === "script" && attr(el, "type") === "application/ld+json") {
      try {
        for (const schema of [JSON.parse(content(el))].flat()) {
          for (const node of schema["@graph"] ?? [schema]) {
            if (node["@type"] === "BlogPosting") posts.push(node);
          }
        }
      } catch {
        report(name, "invalid JSON-LD");
      }
    }
  }
  const names = entries.length ? [...properties(entries[0], "p-author")].map(label) : [];
  if (entries.length !== 1 || !names.length || names.some(n => !n) ||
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

function inspect(doc, name, base, report, fragment = false) {
  const pathOf = href => pagePath(href, name, base);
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
    if (has(el, "archive-entry") || has(el, "series-entry")) rows.push(sourceRow(el, name, base, report));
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
    if (tag === "img" || tag === "source") refs.push(...srcsetUrls(attr(el, "srcset")));
    if (archive && has(el, "series-part") && tag === "a") parts.push(pathOf(ref));
    if (tag === "nav" && has(el, "series-index")) {
      const series = pathOf(attr(links(el)[0] || {}, "href"));
      const entries = [...elements(el)].filter(node => has(node, "series-part"));
      const current = node => attr(node, "aria-current") === "page";
      if (!series || readingLists.has(series) || entries.filter(current).length !== 1)
        report(name, "invalid reading list for " + (series || "a series without a link"));
      if (series) readingLists.set(series, entries.map(node => current(node) ? name : pathOf(attr(node, "href"))));
    }
    if (has(el, "series-position")) {
      const group = links(el);
      const series = pathOf(attr(group[0] || {}, "href"));
      const adjacent = prefix => group.filter(a => attr(a, "aria-label")?.startsWith(prefix))
        .map(a => pathOf(attr(a, "href")));
      if (!series || positions.has(series)) report(name, "invalid series navigation");
      if (series) positions.set(series, {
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
  const authors = isArticle(name) ? checkAuthors(doc, name, report) : [];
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
  return text.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);/g, (raw, entity) => {
    if (entity === "amp") return "&";
    if (entity === "lt") return "<";
    if (entity === "gt") return ">";
    if (entity === "quot") return '"';
    if (entity === "apos") return "'";
    const code = entity.startsWith("#x") ? parseInt(entity.slice(2), 16) : parseInt(entity.slice(1), 10);
    const scalar = code > 0 && code <= 0x10FFFF && (code < 0xD800 || code > 0xDFFF);
    return scalar ? String.fromCodePoint(code) : raw;
  }).trim();
}

// Escape CDATA sections, so markup quoted in an article is not taken for elements of the feed.
const escapeCdata = xml => xml.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, (_, text) =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;"));

function checkRss(xml, feedPath, articles, pages, base, report) {
  const items = [...escapeCdata(xml).matchAll(/<item\b[^>]*>([\s\S]*?)<\/item>/g)];
  if (!items.length) {
    report(feedPath, "empty RSS feed");
    return;
  }
  for (const [, item] of items) {
    const body = item.replace(/<(description|content:encoded)\b[^>]*>[\s\S]*?<\/\1>/g, "");
    const linkMatch = body.match(/<link>([\s\S]*?)<\/link>/);
    if (!linkMatch) {
      report(feedPath, "missing item link");
      continue;
    }
    const link = unescapeXml(linkMatch[1]);
    const path = ownPath(link, base);
    if (!articles.has(path)) {
      report(feedPath, "invalid item " + link);
      continue;
    }
    const creators = [...body.matchAll(/<dc:creator>([\s\S]*?)<\/dc:creator>/g)].map(m => unescapeXml(m[1]));
    const expected = pages.get(path)?.authors || [];
    if (!creators.length || creators.length !== expected.length || creators.some((name, i) => name !== expected[i]))
      report(feedPath + " " + path, "wrong RSS creator");
  }
}

// Sources by directive, from the Content-Security-Policy that _headers sends with every page.
function sitePolicy(headers) {
  const [, everyPage = ""] = headers.match(/^\/\*[ \t]*\n((?:[ \t]+\S.*\n?)+)/m) ?? [];
  const [, policy = ""] = everyPage.match(/^[ \t]+Content-Security-Policy:(.*)$/im) ?? [];
  return new Map(policy.split(";").map(part => part.trim().split(/\s+/))
    .map(([directive, ...sources]) => [directive.toLowerCase(), sources]));
}

function matchesSource(source, url, base) {
  if (source === "'self'") return url.origin === base.origin;
  if (source.endsWith(":")) return url.protocol === source;
  const [, scheme, host] = source.match(/^(?:([a-z]+:)\/\/)?([^/']+)/) ?? [];
  if (!host || (scheme && scheme !== url.protocol)) return false;
  return host === "*" || (host.startsWith("*.") ? url.host.endsWith(host.slice(1)) : url.host === host);
}

const governed = {
  audio: ["media-src", "src"], embed: ["object-src", "src"], form: ["form-action", "action"],
  iframe: ["frame-src", "src"], img: ["img-src", "src"], object: ["object-src", "data"],
  script: ["script-src", "src"], source: ["media-src", "src"], video: ["media-src", "src"],
};

// A browser drops what the policy leaves out, and the page itself shows no error.
function checkPolicy(doc, name, policy, base, report) {
  const blocks = (directive, permits) => {
    const sources = policy.get(directive) ?? (directive === "form-action" ? undefined : policy.get("default-src"));
    return sources !== undefined && !sources.some(permits);
  };
  for (const el of elements(doc)) {
    const isStyle = el.tagName === "link" && /(?:^|\s)stylesheet(?:\s|$)/i.test(attr(el, "rel"));
    const [directive, key] = isStyle ? ["style-src", "href"] : governed[el.tagName] ?? [];
    const address = directive && attr(el, key);
    const url = address && URL.parse(address, base);
    if (url && /^(?:https?|data|blob):$/.test(url.protocol) &&
        blocks(directive, source => matchesSource(source, url, base))) report(name, directive + " blocks " + address);
    const runs = el.tagName === "script" && !address &&
      /^(?:|module|importmap|.*\/(?:java|ecma)script)$/i.test(attr(el, "type") ?? "");
    if ((runs || el.attrs.some(a => a.name.startsWith("on"))) &&
        blocks("script-src", source => source === "'unsafe-inline'")) report(name, "script-src blocks inline code");
  }
}

export function checkSite(read, exists) {
  const errors = new Set();
  const report = (name, reason) => errors.add(name + ": " + reason);
  const pages = new Map();
  const urls = [...elements(parseFragment(read("/sitemap.xml")))].filter(el => el.tagName === "loc");
  if (!urls.length) throw Error("No URLs in sitemap.xml");
  const base = new URL("/", label(urls[0]));
  const policy = exists("/_headers") ? sitePolicy(read("/_headers")) : new Map();

  for (const el of urls) {
    const path = ownPath(label(el), base);
    if (!path || pages.has(path)) report("sitemap.xml", "invalid entry " + label(el));
    else if (!exists(path)) report("sitemap.xml", "missing " + path);
    else {
      const doc = parse(read(path));
      pages.set(path, inspect(doc, path, base, report));
      checkPolicy(doc, path, policy, base, report);
    }
  }

  function checkLinks(from, refs, name) {
    for (const href of refs) {
      let link;
      try {
        link = localTarget(href, from, base);
      } catch {
        report(name, "malformed URL " + href);
        continue;
      }
      if (!link) continue;
      const { path, anchor } = link;
      const target = pages.get(path) ?? pages.get(path + "/");
      if (!target && !exists(path)) report(name, "missing " + path);
      if (target && anchor && !target.ids.has(anchor)) report(name, "missing " + path + "#" + anchor);
    }
  }
  for (const [path, page] of pages) checkLinks(path, page.refs, path);
  checkOrder(pages, report);
  const articles = new Set([...pages.keys()].filter(isArticle));
  if (!pages.has("/") || !articles.size) report("sitemap.xml", "missing home or articles");
  checkIndex(JSON.parse(read("/index.json")), articles, pages, base, report);

  let items = [];
  try {
    ({ items } = JSON.parse(read("/feed.json")));
    if (items.length !== Math.min(20, articles.size)) report("feed.json", "unexpected entry count");
  } catch {
    items = [];
    report("feed.json", "missing or invalid feed");
  }
  const seen = new Set();
  let last = Infinity;
  for (const item of items) {
    const path = ownPath(item.url, base);
    const date = Date.parse(item.date_published);
    if (!articles.has(path) || seen.has(path) || item.id !== item.url ||
        !item.title || !item.content_html || !Number.isFinite(date) || date > last)
      report("feed.json", "invalid entry " + (path || item.url));
    if (Number.isFinite(date)) last = date;
    if (!path) continue;
    seen.add(path);
    const name = "feed.json " + path;
    if (!sameAuthors(item.authors, pages.get(path)?.authors || [])) report(name, "wrong feed byline");
    const fragment = inspect(parseFragment(item.content_html || ""), name, base, report, true);
    checkLinks(path, fragment.refs, name);
  }
  for (const path of ["/posts/index.xml", "/snippets/index.xml", "/index.xml"]) {
    if (exists(path)) checkRss(read(path), path, articles, pages, base, report);
    else if (path === "/posts/index.xml") report(path, "missing feed");
  }

  const manifest = "/site.webmanifest";
  if (exists(manifest)) {
    try {
      const { name, short_name: shortName, icons } = JSON.parse(read(manifest));
      if (!name?.trim() || !shortName?.trim()) report(manifest, "missing name or short_name");
      if (!icons?.length || icons.some(icon => !icon.src || !/^(?:any|\d+x\d+)(?: \d+x\d+)*$/.test(icon.sizes)))
        report(manifest, "missing or incomplete icons");
      checkLinks(manifest, (icons ?? []).map(icon => icon.src).filter(Boolean), manifest);
    } catch {
      report(manifest, "invalid manifest");
    }
  }
  return { pages: pages.size, articles: articles.size, feed: seen.size, errors: [...errors] };
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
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
