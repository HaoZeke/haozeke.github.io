// Splits llms-full.txt into context-budgeted archives (corpus-recent.txt, corpus-part-NN.txt,
// corpus-index.json), annotates llms.txt with exact token/byte counts, and materializes
// static FAIR Signposting Level 2 artifacts (linkset.json, citation.bib, citation.ris)
// beside every article metadata.json in the built site directory.

import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  SITE_ORIGIN,
  formatBibTeX,
  formatLinksetJson,
  formatRis,
  parseArticleMetadata,
} from "./scholarly-bib.ts";

export const DEFAULT_RECENT_COUNT = 20;
export const DEFAULT_MAX_TOKENS = 100_000;
const SECTION_HEADING = "## Context-Budgeted Archives";

export interface MarkdownArticle {
  relPath: string;
  title: string;
  date: string;
  url: string;
  text: string;
  bytes: number;
  estimatedTokens: number;
}

export interface ArchiveFileInfo {
  path: string;
  url: string;
  role: "index" | "recent" | "full" | keyof typeof collections;
  bytes: number;
  estimatedTokens: number;
  articleCount?: number;
  dateRange?: { newest: string; oldest: string };
}

export interface ArchivePartInfo {
  part: number;
  path: string;
  url: string;
  bytes: number;
  estimatedTokens: number;
  articleCount: number;
  dateRange: { newest: string; oldest: string };
  articles: Array<{
    title: string;
    url: string;
    date: string;
    estimatedTokens: number;
  }>;
}

export interface ArchiveManifest {
  site: string;
  generatedFrom: string;
  maxPartTokens: number;
  totalArticles: number;
  files: ArchiveFileInfo[];
  parts: ArchivePartInfo[];
}

export function estimateTokens(text: string): number {
  return Math.max(1, Math.ceil(text.length / 4));
}

function byteLength(text: string): number {
  return Buffer.byteLength(text, "utf8");
}

function parseYamlString(frontmatter: string, key: string): string {
  const re = new RegExp(`^${key}:\\s*(.+)$`, "m");
  const match = re.exec(frontmatter);
  if (!match?.[1]) return "";
  const raw = match[1].trim();
  if (raw.startsWith('"') && raw.endsWith('"')) {
    try {
      const parsed: unknown = JSON.parse(raw);
      if (typeof parsed === "string") return parsed.trim();
    } catch {
      return raw.slice(1, -1).trim();
    }
  }
  return raw.replace(/^['"]|['"]$/g, "").trim();
}

export function parseMarkdownArticle(relPath: string, text: string): MarkdownArticle {
  let frontmatter = "";
  if (text.startsWith("---\n") || text.startsWith("---\r\n")) {
    const eol = text.startsWith("---\r\n") ? "\r\n" : "\n";
    const closeIdx = text.indexOf(`${eol}---${eol}`, 3);
    if (closeIdx > 0) {
      frontmatter = text.slice(3 + eol.length, closeIdx);
    }
  }
  const urlPath = `/${relPath.replace(/\\/g, "/").replace(/\/index\.md$/, "/")}`;
  const title =
    parseYamlString(frontmatter, "title") ||
    text.match(/^#\s+(.+)$/m)?.[1]?.trim() ||
    urlPath;
  const date = parseYamlString(frontmatter, "date").slice(0, 10);
  const url = parseYamlString(frontmatter, "url") || `${SITE_ORIGIN}${urlPath}`;
  const normalized = `${text.trim()}\n`;
  return {
    relPath: relPath.replace(/\\/g, "/"),
    title,
    date,
    url,
    text: normalized,
    bytes: byteLength(normalized),
    estimatedTokens: estimateTokens(normalized),
  };
}

function walkFiles(root: string, predicate: (fullPath: string) => boolean, out: string[] = []): string[] {
  if (!existsSync(root)) return out;
  for (const entry of readdirSync(root, { withFileTypes: true })) {
    const full = join(root, entry.name);
    if (entry.isDirectory()) {
      walkFiles(full, predicate, out);
    } else if (entry.isFile() && predicate(full)) {
      out.push(full);
    }
  }
  return out;
}

export function collectMarkdownArticles(siteDir: string, sections = ["posts", "snippets"]): MarkdownArticle[] {
  const articles: MarkdownArticle[] = [];
  for (const section of sections) {
    const sectionDir = join(siteDir, section);
    const mdFiles = walkFiles(sectionDir, (p) => p.endsWith("/index.md"));
    for (const fullPath of mdFiles) {
      const rel = relative(siteDir, fullPath);
      const raw = readFileSync(fullPath, "utf8");
      articles.push(parseMarkdownArticle(rel, raw));
    }
  }
  articles.sort((a, b) => b.date.localeCompare(a.date) || a.relPath.localeCompare(b.relPath));
  return articles;
}

function dateRangeOf(articles: MarkdownArticle[]): { newest: string; oldest: string } {
  const dated = articles.map((a) => a.date).filter(Boolean).sort();
  if (dated.length === 0) return { newest: "", oldest: "" };
  return { newest: dated[dated.length - 1]!, oldest: dated[0]! };
}

function extractIntro(indexText: string): string {
  const [intro = ""] = indexText.split(/^## /m);
  return `${intro.trim()}\n`;
}

export interface BudgetedArchiveBuild {
  recentText: string;
  parts: Array<{ filename: string; text: string; info: ArchivePartInfo }>;
  manifest: ArchiveManifest;
}

export function buildBudgetedArchives(
  indexText: string,
  fullText: string,
  articles: MarkdownArticle[],
  options?: { recentCount?: number; maxTokens?: number; siteOrigin?: string },
): BudgetedArchiveBuild {
  const recentCount = options?.recentCount ?? DEFAULT_RECENT_COUNT;
  const maxTokens = options?.maxTokens ?? DEFAULT_MAX_TOKENS;
  const maxChars = maxTokens * 4;
  const origin = (options?.siteOrigin ?? SITE_ORIGIN).replace(/\/+$/, "");
  const intro = extractIntro(indexText);

  // Build corpus-recent.txt: latest N articles within maxTokens.
  const recentSelected: MarkdownArticle[] = [];
  let recentText = `${intro}\n<!-- Latest articles (up to ${recentCount}), context-budgeted <= ${maxTokens.toLocaleString("en-US")} tokens -->\n`;
  for (const article of articles.slice(0, recentCount)) {
    const candidate = `${recentText}\n${article.text}`;
    if (recentSelected.length > 0 && candidate.length > maxChars) break;
    recentText = candidate;
    recentSelected.push(article);
  }
  recentText = `${recentText.trim()}\n`;

  // Partition all articles into part files strictly on article boundaries.
  const grouped: MarkdownArticle[][] = [];
  let currentGroup: MarkdownArticle[] = [];
  let currentChars = intro.length + 96;
  for (const article of articles) {
    const added = article.text.length + 1;
    if (currentGroup.length > 0 && currentChars + added > maxChars) {
      grouped.push(currentGroup);
      currentGroup = [article];
      currentChars = intro.length + 96 + added;
    } else {
      currentGroup.push(article);
      currentChars += added;
    }
  }
  if (currentGroup.length > 0) grouped.push(currentGroup);

  const totalParts = grouped.length;
  const parts: Array<{ filename: string; text: string; info: ArchivePartInfo }> = [];
  for (let i = 0; i < grouped.length; i += 1) {
    const group = grouped[i]!;
    const partNum = i + 1;
    const padded = String(partNum).padStart(2, "0");
    const filename = `corpus-part-${padded}.txt`;
    const range = dateRangeOf(group);
    const header = [
      intro.trim(),
      "",
      `> Archive part ${partNum} of ${totalParts} (${group.length} articles${range.oldest && range.newest ? `, ${range.oldest} to ${range.newest}` : ""}).`,
      "",
    ].join("\n");
    const body = `${header}${group.map((a) => a.text.trim()).join("\n\n")}\n`;
    const info: ArchivePartInfo = {
      part: partNum,
      path: `/${filename}`,
      url: `${origin}/${filename}`,
      bytes: byteLength(body),
      estimatedTokens: estimateTokens(body),
      articleCount: group.length,
      dateRange: range,
      articles: group.map((a) => ({
        title: a.title,
        url: a.url,
        date: a.date,
        estimatedTokens: a.estimatedTokens,
      })),
    };
    parts.push({ filename, text: body, info });
  }

  const manifest: ArchiveManifest = {
    site: `${origin}/`,
    generatedFrom: "llms-full.txt",
    maxPartTokens: maxTokens,
    totalArticles: articles.length,
    files: [
      {
        path: "/llms.txt",
        url: `${origin}/llms.txt`,
        role: "index",
        bytes: byteLength(indexText),
        estimatedTokens: estimateTokens(indexText),
      },
      {
        path: "/corpus-recent.txt",
        url: `${origin}/corpus-recent.txt`,
        role: "recent",
        bytes: byteLength(recentText),
        estimatedTokens: estimateTokens(recentText),
        articleCount: recentSelected.length,
        dateRange: dateRangeOf(recentSelected),
      },
      {
        path: "/llms-full.txt",
        url: `${origin}/llms-full.txt`,
        role: "full",
        bytes: byteLength(fullText),
        estimatedTokens: estimateTokens(fullText),
        articleCount: articles.length,
        dateRange: dateRangeOf(articles),
      },
    ],
    parts: parts.map((p) => p.info),
  };

  return { recentText, parts, manifest };
}

const collections = {
  posts: "Posts",
  snippets: "Snippets",
  research: "Research category",
} as const;

// A research article can be either a post or a snippet. Hugo already lists
// the categories of each page in the search index.
function researchPaths(siteDir: string): Set<string> {
  const path = join(siteDir, "index.json");
  const paths = new Set<string>();
  if (!existsSync(path)) return paths;
  const rows: unknown = JSON.parse(readFileSync(path, "utf8"));
  if (!Array.isArray(rows)) throw new Error("Expected a list of pages in index.json");
  for (const row of rows) {
    if (typeof row?.link !== "string" || !Array.isArray(row.categories)) continue;
    if (row.categories.some((name: unknown) => typeof name === "string" && name.toLowerCase() === "research")) {
      paths.add(row.link);
    }
  }
  return paths;
}

// Give only the generated downloads the same response headers as the full archive.
function collectionHeaders(siteDir: string, source: string, paths: string[]): void {
  const file = join(siteDir, "_headers");
  if (!existsSync(file)) return;
  const headers = readFileSync(file, "utf8");
  const lines = headers.split(/\r?\n/);
  const start = lines.indexOf("/" + source);
  if (start < 0) throw new Error("Missing response headers for " + source);
  let end = start + 1;
  while (end < lines.length && /^\s+\S/.test(lines[end]!)) end++;
  const rules = lines.slice(start + 1, end);
  if (!rules.length) throw new Error("Empty response headers for " + source);
  const extra = paths.filter((path) => !lines.includes(path)).map((path) => [path, ...rules].join("\n"));
  if (extra.length) writeFileSync(file, [headers.trimEnd(), ...extra].join("\n\n") + "\n", "utf8");
}

function writeCollections(siteDir: string, articles: MarkdownArticle[], manifest: ArchiveManifest): void {
  const research = researchPaths(siteDir);
  const paths: string[] = [];
  for (const role of Object.keys(collections) as Array<keyof typeof collections>) {
    const selected = articles.filter((article) =>
      role === "research"
        ? research.has("/" + article.relPath.replace(/index\.md$/, ""))
        : article.relPath.startsWith(role + "/"),
    );
    const filename = manifest.generatedFrom.replace(/-full\.txt$/, "-" + role + ".txt");
    if (filename === manifest.generatedFrom) throw new Error("Expected a full archive filename");
    paths.push("/" + filename);
    const body = selected.map((article) => article.text).join("\n");
    const text = "# " + collections[role] + "\n\n" + body;
    writeFileSync(join(siteDir, filename), text, "utf8");
    manifest.files.push({
      role,
      path: "/" + filename,
      url: manifest.site + filename,
      bytes: byteLength(text),
      estimatedTokens: estimateTokens(text),
      articleCount: selected.length,
      dateRange: dateRangeOf(selected),
    });
  }
  collectionHeaders(siteDir, manifest.generatedFrom, paths);
}

function formatSize(bytes: number): string {
  if (bytes >= 1_048_576) return `${(bytes / 1_048_576).toFixed(2)} MiB`;
  return `${Math.max(1, Math.round(bytes / 1024))} KiB`;
}

export function updateArchiveIndex(indexText: string, manifest: ArchiveManifest): string {
  const recent = manifest.files.find((f) => f.role === "recent");
  const full = manifest.files.find((f) => f.role === "full");
  const origin = manifest.site.replace(/\/+$/, "");

  const sectionLines: string[] = [
    SECTION_HEADING,
    "",
    `- [Archive manifest (JSON)](${origin}/corpus-index.json): Exact byte sizes, token estimates, and per-part article index.`,
  ];
  if (recent) {
    sectionLines.push(
      `- [Recent articles (${recent.articleCount ?? 0} latest)](${recent.url}): ~${recent.estimatedTokens.toLocaleString("en-US")} tokens (${formatSize(recent.bytes)}).`,
    );
  }
  for (const file of manifest.files) {
    if (file.role === "posts" || file.role === "snippets" || file.role === "research") {
      sectionLines.push(
        `- [${collections[file.role]}](${file.url}) (${file.articleCount} articles, ${file.bytes.toLocaleString("en-US")} bytes, ~${file.estimatedTokens.toLocaleString("en-US")} tokens)`,
      );
    }
  }
  for (const part of manifest.parts) {
    const span =
      part.dateRange.oldest && part.dateRange.newest
        ? `, ${part.dateRange.oldest} to ${part.dateRange.newest}`
        : "";
    sectionLines.push(
      `- [Archive part ${String(part.part).padStart(2, "0")}](${part.url}): ${part.articleCount} articles${span}, ~${part.estimatedTokens.toLocaleString("en-US")} tokens (${formatSize(part.bytes)}).`,
    );
  }
  if (full) {
    sectionLines.push(
      `- [Complete archive (all ${full.articleCount ?? manifest.totalArticles} articles)](${full.url}): ~${full.estimatedTokens.toLocaleString("en-US")} tokens (${formatSize(full.bytes)}).`,
    );
  }

  const block = `${sectionLines.join("\n")}\n`;
  const idx = indexText.search(/^## Context-Budgeted Archives$/m);
  if (idx >= 0) {
    const afterHeading = indexText.slice(idx + SECTION_HEADING.length);
    const nextHeadingOffset = afterHeading.search(/\r?\n## /);
    const before = indexText.slice(0, idx).trimEnd();
    const after = nextHeadingOffset >= 0 ? afterHeading.slice(nextHeadingOffset).trimStart() : "";
    const parts = [before, block.trimEnd(), after].filter(Boolean);
    return `${parts.join("\n\n")}\n`;
  }
  return `${indexText.trimEnd()}\n\n${block}`;
}

function loadPdfMapFromDisk(siteDir: string): Map<string, string> {
  const map = new Map<string, string>();
  const pdfIndexPath = join(siteDir, "pdf", "index.json");
  if (!existsSync(pdfIndexPath)) return map;
  try {
    const data = JSON.parse(readFileSync(pdfIndexPath, "utf8")) as {
      entries?: Record<string, { files?: { light?: string } }>;
    };
    for (const [slug, info] of Object.entries(data?.entries ?? {})) {
      const light = info?.files?.light;
      if (typeof light === "string" && light.trim()) {
        map.set(slug, light.trim());
      }
    }
  } catch {
    // Ignore malformed optional PDF index.
  }
  return map;
}

export function emitScholarlyArtifacts(siteDir: string): number {
  const pdfMap = loadPdfMapFromDisk(siteDir);
  const metadataFiles = walkFiles(siteDir, (p) => p.endsWith("/metadata.json"));
  let count = 0;

  for (const metaPath of metadataFiles) {
    const dir = dirname(metaPath);
    const relDir = relative(siteDir, dir).replace(/\\/g, "/");
    if (!relDir || relDir === ".") continue;
    const pathname = `/${relDir}/`;
    const slug = relDir.split("/").pop() || "article";
    const canonicalUrl = `${SITE_ORIGIN}${pathname}`;

    let rawJson: unknown;
    try {
      rawJson = JSON.parse(readFileSync(metaPath, "utf8"));
    } catch {
      continue;
    }

    const parsed = parseArticleMetadata(rawJson, canonicalUrl);
    if (!parsed) continue;
    const pdfFile = pdfMap.get(slug);

    writeFileSync(join(dir, "citation.bib"), formatBibTeX(parsed, slug), "utf8");
    writeFileSync(join(dir, "citation.ris"), formatRis(parsed, slug), "utf8");
    writeFileSync(
      join(dir, "linkset.json"),
      `${JSON.stringify(formatLinksetJson(pathname, parsed, pdfFile), null, 2)}\n`,
      "utf8",
    );
    count += 1;
  }

  return count;
}

export function processBuiltSite(
  siteDir: string,
  options?: { recentCount?: number; maxTokens?: number },
): { articles: number; parts: number; scholarly: number } {
  const resolved = resolve(siteDir);
  if (!existsSync(resolved) || !statSync(resolved).isDirectory()) {
    throw new Error(`Site directory not found: ${resolved}`);
  }

  const indexPath = join(resolved, "llms.txt");
  const fullPath = join(resolved, "llms-full.txt");
  const indexText = existsSync(indexPath) ? readFileSync(indexPath, "utf8") : "";
  const fullText = existsSync(fullPath) ? readFileSync(fullPath, "utf8") : "";

  const articles = collectMarkdownArticles(resolved);
  let partCount = 0;

  if (indexText && articles.length > 0) {
    const built = buildBudgetedArchives(indexText, fullText, articles, options);
    writeFileSync(join(resolved, "corpus-recent.txt"), built.recentText, "utf8");
    for (const part of built.parts) {
      writeFileSync(join(resolved, part.filename), part.text, "utf8");
    }
    writeCollections(resolved, articles, built.manifest);
    const updatedIndex = updateArchiveIndex(indexText, built.manifest);
    writeFileSync(indexPath, updatedIndex, "utf8");

    // Reflect the updated llms.txt byte/token counts inside the JSON manifest.
    const indexEntry = built.manifest.files.find((f) => f.role === "index");
    if (indexEntry) {
      indexEntry.bytes = byteLength(updatedIndex);
      indexEntry.estimatedTokens = estimateTokens(updatedIndex);
    }
    writeFileSync(join(resolved, "corpus-index.json"), `${JSON.stringify(built.manifest, null, 2)}\n`, "utf8");
    partCount = built.parts.length;
  }

  const scholarly = emitScholarlyArtifacts(resolved);
  return { articles: articles.length, parts: partCount, scholarly };
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const dir = process.argv[2] || "public";
  if (!existsSync(join(dir, "index.json"))) throw new Error("Build the search index before exporting the research category");
  const summary = processBuiltSite(dir);
  console.log(
    `Split ${summary.articles} Markdown articles into ${summary.parts} context-budgeted part(s) and wrote FAIR Signposting artifacts for ${summary.scholarly} article(s)`,
  );
}
