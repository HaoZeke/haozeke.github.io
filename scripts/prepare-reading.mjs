// Add only whitespace offsets. Re-serializing a minified document would also
// rewrite scripts, code examples, and entities unrelated to the reading view.
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { parse } from "parse5";
import reader from "../themes/hello-friend-ng-hz/assets/js/sembr.js";

const skipTags = new Set(["header", "footer", "nav", "pre", "table", "figure", "script", "style"]);
const skipClasses = new Set([
  "no-sembr", "post-code", "byline", "packages-catalog", "search-container", "webmentions-container",
]);

export function annotate(source, format) {
  const doc = parse(source, { sourceCodeLocationInfo: true });
  const insertions = [];
  function visit(node, reading) {
    if (!node.childNodes || skipTags.has(node.tagName)) return;
    const attr = name => node.attrs?.find(item => item.name === name)?.value;
    const classes = (attr("class") || "").split(/\s+/);
    if (classes.some(name => skipClasses.has(name)) || attr("id") === "search-results") return;
    reading ||= node.tagName === "article" || classes.some(name => ["post-content", "content", "yue"].includes(name));
    if (reading && node.tagName === "p") {
      const tag = node.sourceCodeLocation?.startTag;
      if (!tag || attr("data-snapper-cuts") !== undefined) return;
      const { text } = reader.collect(node);
      if (!reader.maySplit(text)) return;
      const offsets = reader.sentenceBreaks(text, format);
      const value = [text.length, ...offsets].join(",");
      if (!reader.preparedBreaks(text, value)) throw Error("Invalid sentence boundary");
      insertions.push([tag.startOffset + 2, ' data-snapper-cuts="' + value + '"']);
      return;
    }
    for (const child of node.childNodes) visit(child, reading);
  }
  visit(doc, false);
  const chunks = [];
  let last = 0;
  for (const [at, value] of insertions.sort(([a], [b]) => a - b)) {
    chunks.push(source.slice(last, at), value);
    last = at;
  }
  chunks.push(source.slice(last));
  return { html: chunks.join(""), count: insertions.length };
}

export function mayNeedReadingMode(source) {
  return /<article[\s>]/i.test(source) ||
    /\bclass\s*=\s*(?:"(?:[^"]*\s)?(?:post-content|content|yue)(?=[\s"])|'(?:[^']*\s)?(?:post-content|content|yue)(?=[\s'])|(?:post-content|content|yue)(?=[\s/>]))/i.test(source);
}

async function prepare(directory) {
  const base = join(directory, "snapper-wasm", "snapper_fmt");
  const api = await import(pathToFileURL(base + ".js"));
  await api.default({ module_or_path: readFileSync(base + "_bg.wasm") });
  const config = new api.WasmConfig();
  config.set_format(api.WasmFormat.Plaintext);
  const format = text => api.formatText(text, config);
  let files = 0, total = 0;
  try {
    for (const name of readdirSync(directory, { recursive: true })) {
      if (!name.endsWith(".html")) continue;
      const path = join(directory, name);
      const source = readFileSync(path, "utf8");
      if (!mayNeedReadingMode(source)) continue;
      let result;
      try {
        result = annotate(source, format);
      } catch (err) {
        throw new Error(`Failed to prepare ${path}: ${err.message}`, { cause: err });
      }
      if (result.count) {
        writeFileSync(path, result.html);
        files++;
        total += result.count;
      }
    }
  } finally {
    config.free();
  }
  console.log(`Snapper prepared ${total} paragraphs across ${files} pages`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await prepare(resolve(process.argv[2] || "public"));
}
