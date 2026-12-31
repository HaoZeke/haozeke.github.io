// Shared BM25 search engine and compact index loader for rgoswami.me
// Used by functions/.well-known/search.ts and functions/mcp.ts.

export interface AssetsBinding {
  fetch(request: Request): Promise<Response>;
}

export interface SearchIndexEntry {
  title?: string;
  permalink?: string;
  link?: string;
  url?: string;
  section?: string;
  date?: string;
  isoDate?: string;
  year?: string | number;
  tags?: string[];
  categories?: string[];
  series?: string[];
  readingTime?: number;
  snippet?: string;
  summary?: string;
  headings?: string;
  excerpt?: string;
  contents?: string;
  doi?: string;
  pdf?: string;
}

export interface SearchOptions {
  query: string;
  section?: string;
  tag?: string;
  category?: string;
  series?: string;
  year?: string;
  limit?: number;
}

export interface RankedSearchResult {
  entry: SearchIndexEntry;
  score: number;
  canonicalUrl: string;
  markdownUrl: string;
}

export interface SearchOutcome {
  total: number;
  results: RankedSearchResult[];
}

export interface TopicCount {
  name: string;
  count: number;
}

export interface TopicSummary {
  tags: TopicCount[];
  categories: TopicCount[];
  series: TopicCount[];
  totalEntries: number;
}

interface FieldTokens {
  title: string[];
  topics: string[];
  headings: string[];
  snippet: string[];
  body: string[];
  titleNorm: string;
  snippetNorm: string;
  tfTitle: Map<string, number>;
  tfTopics: Map<string, number>;
  tfHeadings: Map<string, number>;
  tfSnippet: Map<string, number>;
  tfBody: Map<string, number>;
}

export interface SearchCorpus {
  entries: SearchIndexEntry[];
  docs: FieldTokens[];
  df: Map<string, number>;
  avgLen: {
    title: number;
    topics: number;
    headings: number;
    snippet: number;
    body: number;
  };
}

export const SITE_ORIGIN = "https://rgoswami.me";
export const DEFAULT_LIMIT = 10;
export const MAX_LIMIT = 25;

const BM25_K1 = 1.5;
const BM25_B = 0.75;

const FIELD_WEIGHTS = {
  title: 4.0,
  topics: 2.5,
  headings: 2.0,
  snippet: 1.5,
  body: 1.0,
} as const;

let cachedCorpus: SearchCorpus | null = null;

export function resetSearchCache(): void {
  cachedCorpus = null;
}

export function normalizeText(value: string): string {
  return value.toLowerCase().replace(/\s+/g, " ").trim();
}

export function tokenize(text: string): string[] {
  return normalizeText(text)
    .split(/[^a-z0-9_+.#-]+/i)
    .filter((token) => token.length > 0);
}

function slugify(value: string): string {
  return normalizeText(value).replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
}

function termFreq(tokens: string[]): Map<string, number> {
  const map = new Map<string, number>();
  for (const token of tokens) {
    map.set(token, (map.get(token) ?? 0) + 1);
  }
  return map;
}

export function entryUrl(entry: SearchIndexEntry): string {
  const raw = entry.permalink || entry.link || entry.url || "/";
  if (raw.startsWith("http://") || raw.startsWith("https://")) return raw;
  return new URL(raw.startsWith("/") ? raw : `/${raw}`, SITE_ORIGIN).href;
}

export function markdownUrlFor(canonical: string): string {
  const url = new URL(canonical);
  if (url.pathname === "/" || url.pathname === "") return `${url.origin}/llms.txt`;
  if (url.pathname.endsWith(".md")) return url.href;
  return `${url.origin}${url.pathname.replace(/\/+$/, "")}/index.md`;
}

export function buildCorpus(entries: SearchIndexEntry[]): SearchCorpus {
  const docs: FieldTokens[] = [];
  const df = new Map<string, number>();
  let sumTitle = 0;
  let sumTopics = 0;
  let sumHeadings = 0;
  let sumSnippet = 0;
  let sumBody = 0;

  for (const entry of entries) {
    const titleNorm = normalizeText(entry.title || "");
    const topicsRaw = [...(entry.tags || []), ...(entry.categories || []), ...(entry.series || [])].join(" ");
    const headingsRaw = entry.headings || "";
    const snippetNorm = normalizeText(entry.snippet || entry.summary || "");
    const bodyRaw = entry.excerpt || entry.contents || "";

    const title = tokenize(titleNorm);
    const topics = tokenize(topicsRaw);
    const headings = tokenize(headingsRaw);
    const snippet = tokenize(snippetNorm);
    const body = tokenize(bodyRaw);

    const tfTitle = termFreq(title);
    const tfTopics = termFreq(topics);
    const tfHeadings = termFreq(headings);
    const tfSnippet = termFreq(snippet);
    const tfBody = termFreq(body);

    const seen = new Set<string>();
    for (const map of [tfTitle, tfTopics, tfHeadings, tfSnippet, tfBody]) {
      for (const term of map.keys()) {
        if (!seen.has(term)) {
          seen.add(term);
          df.set(term, (df.get(term) ?? 0) + 1);
        }
      }
    }

    sumTitle += title.length;
    sumTopics += topics.length;
    sumHeadings += headings.length;
    sumSnippet += snippet.length;
    sumBody += body.length;

    docs.push({
      title,
      topics,
      headings,
      snippet,
      body,
      titleNorm,
      snippetNorm,
      tfTitle,
      tfTopics,
      tfHeadings,
      tfSnippet,
      tfBody,
    });
  }

  const n = Math.max(1, entries.length);
  return {
    entries,
    docs,
    df,
    avgLen: {
      title: Math.max(1, sumTitle / n),
      topics: Math.max(1, sumTopics / n),
      headings: Math.max(1, sumHeadings / n),
      snippet: Math.max(1, sumSnippet / n),
      body: Math.max(1, sumBody / n),
    },
  };
}

export async function loadSearchCorpus(
  origin: string,
  assets?: AssetsBinding,
): Promise<SearchCorpus> {
  if (cachedCorpus) return cachedCorpus;
  if (!assets) return buildCorpus([]);

  for (const path of ["/search-index.json", "/index.json"]) {
    try {
      const res = await assets.fetch(new Request(new URL(path, origin).toString()));
      if (!res.ok) continue;
      const data: unknown = await res.json();
      if (Array.isArray(data)) {
        cachedCorpus = buildCorpus(data as SearchIndexEntry[]);
        return cachedCorpus;
      }
    } catch {
      // Try next fallback index path.
    }
  }
  return buildCorpus([]);
}

function bm25TermField(tf: number, docLen: number, avgLen: number): number {
  if (tf <= 0) return 0;
  return (tf * (BM25_K1 + 1)) / (tf + BM25_K1 * (1 - BM25_B + BM25_B * (docLen / avgLen)));
}

function entryYear(entry: SearchIndexEntry): string {
  if (entry.year !== undefined && entry.year !== null && String(entry.year).trim()) {
    return String(entry.year).trim();
  }
  const iso = (entry.isoDate || "").trim();
  if (/^\d{4}/.test(iso)) return iso.slice(0, 4);
  const match = /\b(19\d{2}|20\d{2})\b/.exec(entry.date || "");
  return match?.[1] ?? "";
}

function matchesTopic(values: string[] | undefined, filter: string): boolean {
  if (!values || values.length === 0) return false;
  const targetNorm = normalizeText(filter);
  const targetSlug = slugify(filter);
  return values.some((raw) => {
    const norm = normalizeText(raw);
    return norm === targetNorm || (targetSlug.length > 0 && slugify(raw) === targetSlug);
  });
}

function matchesSeries(values: string[] | undefined, filter: string): boolean {
  if (!values || values.length === 0) return false;
  const targetNorm = normalizeText(filter);
  const targetSlug = slugify(filter);
  return values.some((raw) => {
    const norm = normalizeText(raw);
    const slug = slugify(raw);
    return (
      norm === targetNorm ||
      (targetSlug.length > 0 && slug === targetSlug) ||
      norm.includes(targetNorm) ||
      (targetSlug.length > 0 && slug.includes(targetSlug))
    );
  });
}

export function searchCorpus(corpus: SearchCorpus, options: SearchOptions): SearchOutcome {
  const sectionFilter = normalizeText(options.section || "");
  const tagFilter = normalizeText(options.tag || "");
  const categoryFilter = normalizeText(options.category || "");
  const seriesFilter = normalizeText(options.series || "");
  const yearFilter = (options.year || "").trim();
  const limit = Math.max(1, Math.min(MAX_LIMIT, Math.trunc(options.limit ?? DEFAULT_LIMIT)));

  const phrase = normalizeText(options.query || "");
  const uniqueTokens = Array.from(new Set(tokenize(phrase)));
  const totalDocs = Math.max(1, corpus.entries.length);

  const scored: RankedSearchResult[] = [];

  for (let i = 0; i < corpus.entries.length; i += 1) {
    const entry = corpus.entries[i]!;
    const doc = corpus.docs[i]!;

    if (sectionFilter && normalizeText(entry.section || "") !== sectionFilter) continue;
    if (tagFilter && !matchesTopic(entry.tags, tagFilter)) continue;
    if (categoryFilter && !matchesTopic(entry.categories, categoryFilter)) continue;
    if (seriesFilter && !matchesSeries(entry.series, seriesFilter)) continue;
    if (yearFilter && entryYear(entry) !== yearFilter) continue;

    let score = 0;
    if (uniqueTokens.length === 0) {
      // Pure filter listing (e.g. via MCP tool filter without query terms)
      score = 1;
    } else {
      let matchedTokens = 0;
      for (const token of uniqueTokens) {
        const docFreq = corpus.df.get(token) ?? 0;
        const idf = Math.log(1 + (totalDocs - docFreq + 0.5) / (docFreq + 0.5));

        let termScore = 0;
        termScore +=
          FIELD_WEIGHTS.title * bm25TermField(doc.tfTitle.get(token) ?? 0, doc.title.length, corpus.avgLen.title);
        termScore +=
          FIELD_WEIGHTS.topics * bm25TermField(doc.tfTopics.get(token) ?? 0, doc.topics.length, corpus.avgLen.topics);
        termScore +=
          FIELD_WEIGHTS.headings *
          bm25TermField(doc.tfHeadings.get(token) ?? 0, doc.headings.length, corpus.avgLen.headings);
        termScore +=
          FIELD_WEIGHTS.snippet *
          bm25TermField(doc.tfSnippet.get(token) ?? 0, doc.snippet.length, corpus.avgLen.snippet);
        termScore +=
          FIELD_WEIGHTS.body * bm25TermField(doc.tfBody.get(token) ?? 0, doc.body.length, corpus.avgLen.body);

        // Prefix fallback for partial stems when exact token did not appear
        if (termScore === 0 && token.length >= 3) {
          if (doc.titleNorm.includes(token)) termScore += FIELD_WEIGHTS.title * 0.45;
          else if (doc.snippetNorm.includes(token)) termScore += FIELD_WEIGHTS.snippet * 0.35;
        }

        if (termScore > 0) {
          matchedTokens += 1;
          score += idf * termScore;
        }
      }

      if (matchedTokens === 0) continue;

      // Phrase proximity boost and multi-term coverage factor
      if (uniqueTokens.length > 1) {
        const coverage = matchedTokens / uniqueTokens.length;
        score *= 0.5 + 0.5 * coverage;
        if (phrase.length >= 3) {
          if (doc.titleNorm.includes(phrase)) score += 4.0;
          if (doc.snippetNorm.includes(phrase)) score += 1.5;
        }
      }
    }

    const canonicalUrl = entryUrl(entry);
    scored.push({
      entry,
      score: Math.round(score * 1000) / 1000,
      canonicalUrl,
      markdownUrl: markdownUrlFor(canonicalUrl),
    });
  }

  scored.sort(
    (a, b) => b.score - a.score || (b.entry.isoDate || "").localeCompare(a.entry.isoDate || ""),
  );

  return {
    total: scored.length,
    results: scored.slice(0, limit),
  };
}

export function listTopics(corpus: SearchCorpus, maxPerKind = 40): TopicSummary {
  const tags = new Map<string, number>();
  const categories = new Map<string, number>();
  const series = new Map<string, number>();

  for (const entry of corpus.entries) {
    for (const tag of entry.tags || []) {
      const clean = tag.trim();
      if (clean) tags.set(clean, (tags.get(clean) ?? 0) + 1);
    }
    for (const cat of entry.categories || []) {
      const clean = cat.trim();
      if (clean) categories.set(clean, (categories.get(clean) ?? 0) + 1);
    }
    for (const ser of entry.series || []) {
      const clean = ser.trim();
      if (clean) series.set(clean, (series.get(clean) ?? 0) + 1);
    }
  }

  const toSorted = (map: Map<string, number>): TopicCount[] =>
    Array.from(map.entries())
      .map(([name, count]) => ({ name, count }))
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name))
      .slice(0, maxPerKind);

  return {
    tags: toSorted(tags),
    categories: toSorted(categories),
    series: toSorted(series),
    totalEntries: corpus.entries.length,
  };
}

export function formatSearchMarkdown(
  options: SearchOptions,
  outcome: SearchOutcome,
): string {
  const safeQuery = (options.query || "").replace(/"/g, "'");
  const filterParts: string[] = [];
  if (options.section) filterParts.push(`in section \`${options.section}\``);
  if (options.tag) filterParts.push(`tagged \`${options.tag}\``);
  if (options.category) filterParts.push(`in category \`${options.category}\``);
  if (options.series) filterParts.push(`in series \`${options.series}\``);
  if (options.year) filterParts.push(`from year \`${options.year}\``);
  const filterSuffix = filterParts.length > 0 ? ` ${filterParts.join(", ")}` : "";

  const lines: string[] = [
    `# Search results for "${safeQuery}"`,
    "",
    `Found ${outcome.total} matching ${outcome.total === 1 ? "page" : "pages"} on rgoswami.me${filterSuffix} (showing ${outcome.results.length}).`,
    "",
  ];

  if (outcome.results.length === 0) {
    lines.push(
      "No matching articles found. Try broader keywords, relax filters, or consult `/llms.txt` for the full site map.",
      "",
    );
    return lines.join("\n");
  }

  for (let i = 0; i < outcome.results.length; i += 1) {
    const { entry, canonicalUrl, markdownUrl } = outcome.results[i]!;
    const title = (entry.title || canonicalUrl).trim();
    const date = (entry.isoDate || entry.date || "").trim();
    const tags = (entry.tags || []).filter(Boolean);
    const series = (entry.series || []).filter(Boolean);
    const excerpt = (entry.snippet || entry.summary || entry.excerpt || entry.contents || "")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, 260);
    lines.push(`## ${i + 1}. [${title}](${canonicalUrl})`);
    const meta = [
      date ? `Date: ${date}` : "",
      entry.section ? `Section: ${entry.section}` : "",
      series.length ? `Series: ${series.join(", ")}` : "",
      tags.length ? `Tags: ${tags.join(", ")}` : "",
      entry.doi ? `DOI: <https://doi.org/${entry.doi}>` : "",
      `Markdown: <${markdownUrl}>`,
    ].filter(Boolean);
    lines.push(`- ${meta.join(" | ")}`);
    if (excerpt) lines.push("", excerpt);
    lines.push("");
  }

  return lines.join("\n");
}
