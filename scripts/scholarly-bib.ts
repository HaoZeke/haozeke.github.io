// Scholarly bibliographic parsing, BibTeX / CSL-JSON formatting, and FAIR Signposting links.
// Shared between functions/_middleware.ts and functions/mcp.ts.

export const SITE_ORIGIN = "https://rgoswami.me";
export const AUTHOR_ORCID = "https://orcid.org/0000-0002-2393-8056";
export const DEFAULT_LICENSE = "https://creativecommons.org/licenses/by-nc-sa/4.0/";
export const SITE_TITLE = "Rohit Goswami";

export const ARTICLE_MEDIA_TYPES = [
  "text/markdown",
  "application/ld+json",
  "application/x-bibtex",
  "text/x-bibtex",
  "application/vnd.citationstyles.csl+json",
  "application/x-research-info-systems",
  "application/linkset+json",
] as const;

export interface AuthorMetadata {
  name: string;
  orcid?: string;
}

export interface ArticleMetadata {
  title: string;
  url: string;
  description?: string;
  datePublished?: string;
  dateModified?: string;
  language: string;
  authors: AuthorMetadata[];
  keywords: string[];
  license: string;
  types: string[];
  series?: string;
  doi?: string;
}

const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

function extractDoi(raw: unknown): string | undefined {
  if (!raw) return undefined;
  if (typeof raw === "string") {
    const cleaned = raw.trim().replace(/^https?:\/\/(?:dx\.)?doi\.org\//i, "").replace(/^doi:\s*/i, "");
    return /^10\.\d{4,9}\/\S+$/.test(cleaned) ? cleaned : undefined;
  }
  if (typeof raw === "object") {
    const obj = raw as Record<string, unknown>;
    return extractDoi(obj.url) || extractDoi(obj.value);
  }
  return undefined;
}

function normalizeTypes(raw: unknown): string[] {
  const out: string[] = [];
  const items = Array.isArray(raw) ? raw : raw ? [raw] : [];
  for (const item of items) {
    if (typeof item === "string" && item.trim()) {
      out.push(item.trim());
    }
  }
  return out.length > 0 ? out : ["BlogPosting"];
}

function extractAuthors(raw: unknown): AuthorMetadata[] {
  const items = Array.isArray(raw) ? raw : raw ? [raw] : [];
  const out: AuthorMetadata[] = [];
  for (const item of items) {
    if (typeof item === "string" && item.trim()) {
      out.push({ name: item.trim() });
    } else if (item && typeof item === "object") {
      const obj = item as Record<string, unknown>;
      const name = typeof obj.name === "string" ? obj.name.trim() : "";
      if (!name) continue;
      const ident = typeof obj.identifier === "string" ? obj.identifier.trim() : "";
      out.push({
        name,
        ...(ident.startsWith("https://orcid.org/") ? { orcid: ident } : {}),
      });
    }
  }
  if (out.length === 0) {
    out.push({ name: "Rohit Goswami", orcid: AUTHOR_ORCID });
  }
  return out;
}

function extractSeries(raw: unknown): string | undefined {
  const items = Array.isArray(raw) ? raw : raw ? [raw] : [];
  for (const item of items) {
    if (item && typeof item === "object") {
      const obj = item as Record<string, unknown>;
      if (obj["@type"] === "CreativeWorkSeries" && typeof obj.name === "string" && obj.name.trim()) {
        return obj.name.trim();
      }
    }
  }
  return undefined;
}

export function parseArticleMetadata(rawJson: unknown, fallbackUrl: string): ArticleMetadata | null {
  if (!rawJson || typeof rawJson !== "object") return null;
  const root = rawJson as Record<string, unknown>;
  let node: Record<string, unknown> | undefined;
  if (Array.isArray(root["@graph"])) {
    node = root["@graph"].find((item): item is Record<string, unknown> => {
      if (!item || typeof item !== "object") return false;
      const t = (item as Record<string, unknown>)["@type"];
      const types = Array.isArray(t) ? t : [t];
      return types.includes("BlogPosting") || types.includes("ScholarlyArticle") || types.includes("Article");
    });
    if (!node && root["@graph"][0] && typeof root["@graph"][0] === "object") {
      node = root["@graph"][0] as Record<string, unknown>;
    }
  } else {
    node = root;
  }
  if (!node) return null;

  const title =
    (typeof node.headline === "string" && node.headline.trim()) ||
    (typeof node.name === "string" && node.name.trim()) ||
    fallbackUrl;
  const url = (typeof node.url === "string" && node.url.trim()) || fallbackUrl;
  const description = typeof node.description === "string" ? node.description.trim() : undefined;
  const datePublished = typeof node.datePublished === "string" ? node.datePublished.trim() : undefined;
  const dateModified = typeof node.dateModified === "string" ? node.dateModified.trim() : undefined;
  const language = (typeof node.inLanguage === "string" && node.inLanguage.trim()) || "en-us";
  const license = (typeof node.license === "string" && node.license.trim()) || DEFAULT_LICENSE;

  const rawKeywords = node.keywords;
  const keywords = Array.isArray(rawKeywords)
    ? rawKeywords.filter((k): k is string => typeof k === "string" && k.trim().length > 0).map((k) => k.trim())
    : typeof rawKeywords === "string"
      ? rawKeywords.split(/[,;]/).map((k) => k.trim()).filter(Boolean)
      : [];

  const doi = extractDoi(node.identifier);

  return {
    title,
    url,
    ...(description ? { description } : {}),
    ...(datePublished ? { datePublished } : {}),
    ...(dateModified ? { dateModified } : {}),
    language,
    authors: extractAuthors(node.author),
    keywords,
    license,
    types: normalizeTypes(node["@type"]),
    ...(extractSeries(node.isPartOf) ? { series: extractSeries(node.isPartOf) } : {}),
    ...(doi ? { doi } : {}),
  };
}

function parseIsoDateParts(iso?: string): [number, number, number] | null {
  if (!iso) return null;
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(iso.trim());
  if (!m) return null;
  return [Number(m[1]), Number(m[2]), Number(m[3])];
}

function splitAuthorName(fullName: string): { given: string; family: string } {
  const clean = fullName.replace(/\s*\([^)]*\)\s*/g, " ").replace(/\s+/g, " ").trim();
  if (!clean) return { given: "Rohit", family: "Goswami" };
  if (clean.includes(",")) {
    const [family, ...rest] = clean.split(",");
    return { family: (family || "").trim(), given: rest.join(",").trim() };
  }
  const parts = clean.split(" ");
  if (parts.length === 1) return { given: "", family: parts[0]! };
  return {
    given: parts.slice(0, -1).join(" "),
    family: parts[parts.length - 1]!,
  };
}

function escapeBibTeX(value: string): string {
  return value
    .replace(/\\/g, "\\textbackslash{}")
    .replace(/([&%$#_])/g, "\\$1")
    .replace(/\{/g, "\\{")
    .replace(/\}/g, "\\}")
    .replace(/\s+/g, " ")
    .trim();
}

function makeCiteKey(meta: ArticleMetadata, slug: string): string {
  const firstAuthor = splitAuthorName(meta.authors[0]?.name || "Rohit Goswami");
  const familyKey = firstAuthor.family.toLowerCase().replace(/[^a-z0-9]/g, "") || "goswami";
  const parts = parseIsoDateParts(meta.datePublished || meta.dateModified);
  const year = parts ? String(parts[0]) : "nd";
  const slugKey = slug
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 40);
  return `${familyKey}${year}${slugKey ? `_${slugKey}` : ""}`;
}

export function formatBibTeX(meta: ArticleMetadata, slug: string): string {
  const entryType = meta.doi || meta.types.includes("ScholarlyArticle") ? "article" : "misc";
  const key = makeCiteKey(meta, slug);
  const parts = parseIsoDateParts(meta.datePublished || meta.dateModified);
  const bibAuthors = meta.authors
    .map((a) => {
      const { given, family } = splitAuthorName(a.name);
      return given ? `${family}, ${given}` : family;
    })
    .join(" and ");

  const fields: string[] = [
    `  author = {${escapeBibTeX(bibAuthors)}}`,
    `  title = {{${escapeBibTeX(meta.title)}}}`,
  ];

  if (entryType === "article") {
    fields.push(`  journal = {${escapeBibTeX(SITE_TITLE)}}`);
  } else {
    fields.push(`  howpublished = {${escapeBibTeX(SITE_TITLE)}}`);
  }

  if (parts) {
    const [year, month, day] = parts;
    fields.push(`  year = {${year}}`);
    const monthMacro = MONTHS[month - 1];
    if (monthMacro) fields.push(`  month = ${monthMacro}`);
    fields.push(`  date = {${year}-${String(month).padStart(2, "0")}-${String(day).padStart(2, "0")}}`);
  }

  if (meta.series) fields.push(`  series = {${escapeBibTeX(meta.series)}}`);
  if (meta.doi) fields.push(`  doi = {${meta.doi}}`);
  fields.push(`  url = {${meta.url}}`);
  if (meta.keywords.length > 0) fields.push(`  keywords = {${escapeBibTeX(meta.keywords.join(", "))}}`);
  if (meta.description) fields.push(`  abstract = {${escapeBibTeX(meta.description)}}`);
  if (meta.license) fields.push(`  note = {License: ${meta.license}}`);

  return `@${entryType}{${key},\n${fields.join(",\n")}\n}\n`;
}

export function formatCslJson(meta: ArticleMetadata, slug: string): Record<string, unknown> {
  const parts = parseIsoDateParts(meta.datePublished || meta.dateModified);
  const csl: Record<string, unknown> = {
    id: makeCiteKey(meta, slug),
    type: meta.doi ? "article" : "post-weblog",
    title: meta.title,
    author: meta.authors.map((a) => {
      const { given, family } = splitAuthorName(a.name);
      return given ? { family, given } : { literal: family };
    }),
    "container-title": SITE_TITLE,
    publisher: SITE_TITLE,
    URL: meta.url,
    language: meta.language,
  };
  if (parts) csl.issued = { "date-parts": [parts] };
  if (meta.doi) csl.DOI = meta.doi;
  if (meta.description) csl.abstract = meta.description;
  if (meta.keywords.length > 0) csl.keyword = meta.keywords.join(", ");
  return csl;
}

export function formatRis(meta: ArticleMetadata, _slug: string): string {
  const ty = meta.doi || meta.types.includes("ScholarlyArticle") ? "JOUR" : "BLOG";
  const parts = parseIsoDateParts(meta.datePublished || meta.dateModified);
  const lines: string[] = [`TY  - ${ty}`, `TI  - ${meta.title}`];
  for (const author of meta.authors) {
    const { given, family } = splitAuthorName(author.name);
    lines.push(given ? `AU  - ${family}, ${given}` : `AU  - ${family}`);
  }
  if (parts) {
    const [year, month, day] = parts;
    lines.push(`PY  - ${year}`);
    lines.push(`DA  - ${year}/${String(month).padStart(2, "0")}/${String(day).padStart(2, "0")}/`);
  }
  lines.push(`T2  - ${SITE_TITLE}`);
  if (meta.series) lines.push(`T3  - ${meta.series}`);
  if (meta.doi) lines.push(`DO  - ${meta.doi}`);
  lines.push(`UR  - ${meta.url}`);
  for (const kw of meta.keywords) {
    lines.push(`KW  - ${kw}`);
  }
  if (meta.description) lines.push(`AB  - ${meta.description}`);
  lines.push("ER  -");
  return `${lines.join("\n")}\n`;
}

export function formatLinksetJson(
  pathname: string,
  meta: ArticleMetadata | null,
  pdfFile?: string,
): Record<string, unknown> {
  const basePath = pathname.endsWith("/") ? pathname : `${pathname}/`;
  const anchor = `${SITE_ORIGIN}${basePath}`;
  const orcid = meta?.authors.find((a) => a.orcid)?.orcid || AUTHOR_ORCID;
  const types = meta?.types?.length ? meta.types : ["BlogPosting"];
  const license = meta?.license || DEFAULT_LICENSE;

  const items: Array<{ href: string; type: string }> = [
    { href: `${SITE_ORIGIN}${basePath}index.md`, type: "text/markdown" },
  ];
  if (pdfFile) {
    items.push({ href: `${SITE_ORIGIN}/pdf/${pdfFile}`, type: "application/pdf" });
  }

  const describedby: Array<{ href: string; type: string; profile?: string }> = [
    {
      href: `${SITE_ORIGIN}${basePath}metadata.json`,
      type: "application/ld+json",
      profile: "https://schema.org/",
    },
    { href: `${SITE_ORIGIN}${basePath}citation.bib`, type: "application/x-bibtex" },
    { href: `${SITE_ORIGIN}${basePath}citation.ris`, type: "application/x-research-info-systems" },
  ];

  const entry: Record<string, unknown> = {
    anchor,
    author: [{ href: orcid }],
    type: types.map((t) => ({ href: `https://schema.org/${t}` })),
    license: [{ href: license }],
    describedby,
    item: items,
  };
  if (meta?.doi) {
    entry["cite-as"] = [{ href: `https://doi.org/${meta.doi}` }];
  }
  return { linkset: [entry] };
}

export function buildSignpostingLinks(
  pathname: string,
  meta: ArticleMetadata | null,
  pdfFile?: string,
): string[] {
  const basePath = pathname.endsWith("/") ? pathname : `${pathname}/`;
  const orcid = meta?.authors.find((a) => a.orcid)?.orcid || AUTHOR_ORCID;
  const types = meta?.types?.length ? meta.types : ["BlogPosting"];
  const license = meta?.license || DEFAULT_LICENSE;

  const links: string[] = [
    `<${SITE_ORIGIN}${basePath}metadata.json>; rel="describedby"; type="application/ld+json"; profile="https://schema.org/"`,
    `<${SITE_ORIGIN}${basePath}citation.bib>; rel="describedby"; type="application/x-bibtex"`,
    `<${SITE_ORIGIN}${basePath}citation.ris>; rel="describedby"; type="application/x-research-info-systems"`,
    `<${SITE_ORIGIN}${basePath}linkset.json>; rel="linkset"; type="application/linkset+json"`,
    `<${orcid}>; rel="author"`,
  ];

  for (const t of types) {
    links.push(`<https://schema.org/${t}>; rel="type"`);
  }

  links.push(`<${license}>; rel="license"`);
  links.push(`<${SITE_ORIGIN}${basePath}index.md>; rel="item"; type="text/markdown"`);

  if (pdfFile) {
    links.push(`<${SITE_ORIGIN}/pdf/${pdfFile}>; rel="item"; type="application/pdf"`);
  }
  if (meta?.doi) {
    links.push(`<https://doi.org/${meta.doi}>; rel="cite-as"`);
  }

  return links;
}
