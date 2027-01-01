// Search for Agents endpoint: GET /.well-known/search?q={query}
// BM25 ranking over compact /search-index.json (with /index.json fallback)
// supporting section, tag, category, series, year, limit, and format parameters.

import {
  type AssetsBinding,
  DEFAULT_LIMIT,
  MAX_LIMIT,
  formatSearchMarkdown,
  loadSearchCorpus,
  resetSearchCache,
  searchCorpus,
} from "../../scripts/agent-search.ts";

interface PagesContext {
  request: Request;
  env: { ASSETS?: AssetsBinding };
}

const CONTENT_SIGNAL = "search=yes, ai-input=yes, ai-train=yes";
const NO_VARY_SEARCH = 'params, except=("q", "section", "tag", "category", "series", "year", "limit", "format")';

export { resetSearchCache };

function wantsJson(request: Request, url: URL): boolean {
  const format = (url.searchParams.get("format") || "").trim().toLowerCase();
  if (format === "json") return true;
  if (format === "markdown" || format === "md") return false;
  const accept = (request.headers.get("Accept") || "").toLowerCase();
  if (!accept.includes("application/json")) return false;
  if (accept.includes("text/markdown")) {
    return accept.indexOf("application/json") < accept.indexOf("text/markdown");
  }
  return true;
}

function responseHeaders(contentType: string, body: string, cacheControl: string): Headers {
  const headers = new Headers({
    "Content-Type": contentType,
    "Accept-Query": "q",
    "Access-Control-Allow-Origin": "*",
    "Cross-Origin-Resource-Policy": "cross-origin",
    "No-Vary-Search": NO_VARY_SEARCH,
    "Cache-Control": cacheControl,
    "Content-Signal": CONTENT_SIGNAL,
    "X-Content-Type-Options": "nosniff",
    Vary: "Accept",
  });
  if (contentType.startsWith("text/markdown")) {
    headers.set("x-markdown-tokens", String(Math.max(1, Math.ceil(body.length / 4))));
  }
  return headers;
}

export async function onRequest({ request, env }: PagesContext): Promise<Response> {
  if (request.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: {
        Allow: "GET, HEAD, OPTIONS",
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
        "Access-Control-Allow-Headers": "Accept, Content-Type",
        "Cross-Origin-Resource-Policy": "cross-origin",
        "Cache-Control": "public, max-age=3600",
      },
    });
  }
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response("Method Not Allowed\n", {
      status: 405,
      headers: { Allow: "GET, HEAD, OPTIONS", "Content-Type": "text/plain; charset=utf-8" },
    });
  }

  const url = new URL(request.url);
  const query = (url.searchParams.get("q") || "").trim();
  const section = (url.searchParams.get("section") || "").trim();
  const tag = (url.searchParams.get("tag") || "").trim();
  const category = (url.searchParams.get("category") || "").trim();
  const series = (url.searchParams.get("series") || "").trim();
  const year = (url.searchParams.get("year") || "").trim();
  const jsonOutput = wantsJson(request, url);

  if (!query) {
    const body = jsonOutput
      ? `${JSON.stringify(
          {
            error: "Missing required query parameter 'q'.",
            example: "/.well-known/search?q=fortran+f2py&tag=fortran&limit=10",
            parameters: ["q", "section", "tag", "category", "series", "year", "limit", "format"],
          },
          null,
          2,
        )}\n`
      : [
          "# Search results",
          "",
          "Pass a non-empty `q` query parameter to search rgoswami.me.",
          "",
          "Supported filters: `section`, `tag`, `category`, `series`, `year`, `limit` (1-25, default 10), `format` (`markdown` or `json`).",
          "",
          "Example: `GET /.well-known/search?q=fortran+f2py&section=posts&limit=10`",
          "",
        ].join("\n");
    return new Response(request.method === "HEAD" ? null : body, {
      status: 400,
      headers: responseHeaders(
        jsonOutput ? "application/json; charset=utf-8" : "text/markdown; charset=utf-8",
        body,
        "public, max-age=60",
      ),
    });
  }

  const limitParam = (url.searchParams.get("limit") || "").trim();
  const rawLimit = limitParam ? Number(limitParam) : Number.NaN;
  const limit = Number.isFinite(rawLimit)
    ? Math.max(1, Math.min(MAX_LIMIT, Math.trunc(rawLimit)))
    : DEFAULT_LIMIT;

  const corpus = await loadSearchCorpus(url.origin, env?.ASSETS);
  const options = {
    query,
    ...(section ? { section } : {}),
    ...(tag ? { tag } : {}),
    ...(category ? { category } : {}),
    ...(series ? { series } : {}),
    ...(year ? { year } : {}),
    limit,
  };
  const outcome = searchCorpus(corpus, options);

  if (jsonOutput) {
    const payload = {
      query,
      filters: {
        ...(section ? { section } : {}),
        ...(tag ? { tag } : {}),
        ...(category ? { category } : {}),
        ...(series ? { series } : {}),
        ...(year ? { year } : {}),
      },
      total: outcome.total,
      shown: outcome.results.length,
      results: outcome.results.map(({ entry, score, canonicalUrl, markdownUrl }) => ({
        title: (entry.title || canonicalUrl).trim(),
        url: canonicalUrl,
        markdownUrl,
        section: entry.section || "",
        date: entry.isoDate || entry.date || "",
        tags: entry.tags || [],
        categories: entry.categories || [],
        series: entry.series || [],
        ...(entry.doi ? { doi: `https://doi.org/${entry.doi}` } : {}),
        ...(entry.pdf ? { pdf: entry.pdf } : {}),
        snippet: (entry.snippet || entry.summary || "").trim(),
        score,
      })),
    };
    const body = `${JSON.stringify(payload, null, 2)}\n`;
    return new Response(request.method === "HEAD" ? null : body, {
      status: 200,
      headers: responseHeaders("application/json; charset=utf-8", body, "public, max-age=300, must-revalidate"),
    });
  }

  const body = formatSearchMarkdown(options, outcome);
  return new Response(request.method === "HEAD" ? null : body, {
    status: 200,
    headers: responseHeaders("text/markdown; charset=utf-8", body, "public, max-age=300, must-revalidate"),
  });
}
