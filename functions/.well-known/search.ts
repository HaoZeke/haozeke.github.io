// Search for Agents endpoint: GET /.well-known/search?q={query}
// Returns Markdown search results backed by the static Hugo /index.json index.

interface PagesContext {
  request: Request;
  env: { ASSETS?: { fetch(request: Request): Promise<Response> } };
}

interface IndexEntry {
  title?: string;
  permalink?: string;
  link?: string;
  url?: string;
  section?: string;
  date?: string;
  isoDate?: string;
  tags?: string[];
  categories?: string[];
  snippet?: string;
  summary?: string;
  contents?: string;
}

const SITE_ORIGIN = "https://rgoswami.me";
const CONTENT_SIGNAL = "search=yes, ai-input=yes, ai-train=yes";
const DEFAULT_LIMIT = 10;
const MAX_LIMIT = 25;

let cachedEntries: IndexEntry[] | null = null;

export function resetSearchCache(): void {
  cachedEntries = null;
}

function normalize(value: string): string {
  return value.toLowerCase().replace(/\s+/g, " ").trim();
}

function tokenize(query: string): string[] {
  return normalize(query)
    .split(/[^a-z0-9_+.#-]+/i)
    .filter((token) => token.length > 0);
}

function entryUrl(entry: IndexEntry): string {
  const raw = entry.permalink || entry.link || entry.url || "/";
  if (raw.startsWith("http://") || raw.startsWith("https://")) return raw;
  return new URL(raw.startsWith("/") ? raw : `/${raw}`, SITE_ORIGIN).href;
}

function markdownUrlFor(canonical: string): string {
  const url = new URL(canonical);
  if (url.pathname === "/" || url.pathname === "") return `${url.origin}/llms.txt`;
  if (url.pathname.endsWith(".md")) return url.href;
  return `${url.origin}${url.pathname.replace(/\/+$/, "")}/index.md`;
}

function scoreEntry(entry: IndexEntry, phrase: string, tokens: string[]): number {
  const title = normalize(entry.title || "");
  const topics = normalize([...(entry.tags || []), ...(entry.categories || [])].join(" "));
  const snippet = normalize(entry.snippet || entry.summary || "");
  const contents = normalize(entry.contents || "");
  let score = 0;

  if (phrase.length >= 2) {
    if (title.includes(phrase)) score += 12;
    if (topics.includes(phrase)) score += 6;
    if (snippet.includes(phrase)) score += 4;
    if (contents.includes(phrase)) score += 2;
  }

  for (const token of tokens) {
    let matched = false;
    if (title.includes(token)) {
      score += 6;
      matched = true;
    }
    if (topics.includes(token)) {
      score += 3;
      matched = true;
    }
    if (snippet.includes(token)) {
      score += 2;
      matched = true;
    }
    if (contents.includes(token)) {
      score += 1;
      matched = true;
    }
    if (!matched && tokens.length > 1) {
      score -= 1;
    }
  }
  return score;
}

function markdownHeaders(body: string, cacheControl: string): Headers {
  return new Headers({
    "Content-Type": "text/markdown; charset=utf-8",
    "Accept-Query": "q",
    "Access-Control-Allow-Origin": "*",
    "Cross-Origin-Resource-Policy": "cross-origin",
    "No-Vary-Search": 'params, except=("q", "section", "limit")',
    "Cache-Control": cacheControl,
    "Content-Signal": CONTENT_SIGNAL,
    "X-Content-Type-Options": "nosniff",
    "x-markdown-tokens": String(Math.max(1, Math.ceil(body.length / 4))),
  });
}

async function loadEntries(origin: string, env: PagesContext["env"]): Promise<IndexEntry[]> {
  if (cachedEntries) return cachedEntries;
  if (!env?.ASSETS) return [];
  const res = await env.ASSETS.fetch(new Request(new URL("/index.json", origin).toString()));
  if (!res.ok) return [];
  const data: unknown = await res.json();
  const entries = Array.isArray(data) ? (data as IndexEntry[]) : [];
  cachedEntries = entries;
  return entries;
}

export async function onRequest({ request, env }: PagesContext): Promise<Response> {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response("Method Not Allowed\n", {
      status: 405,
      headers: { Allow: "GET, HEAD", "Content-Type": "text/plain; charset=utf-8" },
    });
  }

  const url = new URL(request.url);
  const query = (url.searchParams.get("q") || "").trim();
  if (!query) {
    const body = [
      "# Search results",
      "",
      "Pass a non-empty `q` query parameter to search rgoswami.me.",
      "",
      "Example: `GET /.well-known/search?q=fortran+f2py&limit=10`",
      "",
    ].join("\n");
    return new Response(request.method === "HEAD" ? null : body, {
      status: 400,
      headers: markdownHeaders(body, "public, max-age=60"),
    });
  }

  const section = (url.searchParams.get("section") || "").trim().toLowerCase();
  const limitParam = (url.searchParams.get("limit") || "").trim();
  const rawLimit = limitParam ? Number(limitParam) : Number.NaN;
  const limit = Number.isFinite(rawLimit)
    ? Math.max(1, Math.min(MAX_LIMIT, Math.trunc(rawLimit)))
    : DEFAULT_LIMIT;

  const entries = await loadEntries(url.origin, env);
  const phrase = normalize(query);
  const tokens = tokenize(query);
  const ranked = entries
    .filter((entry) => !section || normalize(entry.section || "") === section)
    .map((entry) => ({ entry, score: scoreEntry(entry, phrase, tokens) }))
    .filter((item) => item.score > 0)
    .sort((a, b) => b.score - a.score || (b.entry.isoDate || "").localeCompare(a.entry.isoDate || ""));

  const shown = ranked.slice(0, limit);
  const lines: string[] = [
    `# Search results for "${query.replace(/"/g, "'")}"`,
    "",
    `Found ${ranked.length} matching ${ranked.length === 1 ? "page" : "pages"} on rgoswami.me${section ? ` in section \`${section}\`` : ""} (showing ${shown.length}).`,
    "",
  ];

  if (shown.length === 0) {
    lines.push("No matching articles found. Try broader keywords or consult `/llms.txt` for the full site map.", "");
  } else {
    for (let i = 0; i < shown.length; i += 1) {
      const { entry } = shown[i]!;
      const canonical = entryUrl(entry);
      const mdUrl = markdownUrlFor(canonical);
      const title = (entry.title || canonical).trim();
      const date = (entry.isoDate || entry.date || "").trim();
      const tags = (entry.tags || []).filter(Boolean);
      const excerpt = (entry.snippet || entry.summary || entry.contents || "")
        .replace(/\s+/g, " ")
        .trim()
        .slice(0, 260);
      lines.push(`## ${i + 1}. [${title}](${canonical})`);
      const meta = [
        date ? `Date: ${date}` : "",
        entry.section ? `Section: ${entry.section}` : "",
        tags.length ? `Tags: ${tags.join(", ")}` : "",
        `Markdown: <${mdUrl}>`,
      ].filter(Boolean);
      lines.push(`- ${meta.join(" | ")}`);
      if (excerpt) lines.push("", excerpt);
      lines.push("");
    }
  }

  const body = lines.join("\n");
  return new Response(request.method === "HEAD" ? null : body, {
    status: 200,
    headers: markdownHeaders(body, "public, max-age=300, must-revalidate"),
  });
}
