// RFC 9110 Content Negotiation (text/markdown, application/ld+json, application/x-bibtex,
// application/vnd.citationstyles.csl+json), Content-Signal, x-markdown-tokens,
// and complete FAIR Signposting Level 1 HTTP Link headers for rgoswami.me.

import {
  type ArticleMetadata,
  SITE_ORIGIN,
  buildSignpostingLinks,
  formatBibTeX,
  formatCslJson,
  formatLinksetJson,
  formatRis,
  parseArticleMetadata,
} from "../scripts/scholarly-bib.ts";

interface PagesContext {
  request: Request;
  env: { ASSETS?: { fetch(request: Request): Promise<Response> } };
  next: () => Promise<Response>;
}

const CONTENT_SIGNAL = "search=yes, ai-input=yes, ai-train=yes";
const HOME_MARKDOWN = "/llms.txt";
const AGENT_SEARCH_ENDPOINT = `${SITE_ORIGIN}/.well-known/search?q={query}`;
const AGENT_SEARCH_DOCS = "https://developers.cloudflare.com/ai-search/how-to/search-for-agents/";
const AGENT_SEARCH_INSTRUCTIONS =
  "Use this search API to find relevant content across rgoswami.me with keywords or natural-language queries, instead of crawling individual pages. Results are returned in Markdown.";

const STATIC_EXT_RE =
  /\.(?:avif|bib|capnp|cff|css|epub|gif|gz|ico|jpe?g|js|json|map|md|mjs|opml|pdf|pf_meta|pagefind|png|svg|toml|ttf|txt|wasm|webmanifest|webp|woff2?|xml)$/i;

const ARTICLE_PATH_RE = /^\/(?:posts|snippets)\/([^/]+)\/?$/;

export type NegotiatedType =
  | "text/html"
  | "text/markdown"
  | "application/ld+json"
  | "application/x-bibtex"
  | "application/vnd.citationstyles.csl+json"
  | "application/x-research-info-systems"
  | "application/linkset+json";

const NEGOTIABLE_ALT_TYPES: readonly Exclude<NegotiatedType, "text/html">[] = [
  "text/markdown",
  "application/ld+json",
  "application/x-bibtex",
  "application/vnd.citationstyles.csl+json",
  "application/x-research-info-systems",
  "application/linkset+json",
];

interface MediaRange {
  type: string;
  q: number;
  index: number;
}

interface PdfIndexFile {
  entries?: Record<string, { files?: { light?: string } }>;
}

let cachedPdfMap: Map<string, string> | null = null;

export function resetMiddlewareCache(): void {
  cachedPdfMap = null;
}

function parseAccept(header: string): MediaRange[] {
  const ranges: MediaRange[] = [];
  const parts = header.split(",");
  for (let i = 0; i < parts.length; i += 1) {
    const raw = parts[i]?.trim();
    if (!raw) continue;
    const segments = raw.split(";").map((part) => part.trim());
    const type = (segments[0] ?? "").toLowerCase();
    if (!type || !type.includes("/")) continue;
    let q = 1;
    for (let j = 1; j < segments.length; j += 1) {
      const param = segments[j] ?? "";
      const match = /^q\s*=\s*([0-9.]+)$/i.exec(param);
      if (match?.[1]) {
        const parsed = Number(match[1]);
        if (Number.isFinite(parsed)) q = Math.max(0, Math.min(1, parsed));
      }
    }
    ranges.push({ type, q, index: i });
  }
  return ranges;
}

/**
 * Negotiates among text/html and explicit non-HTML scholarly/agent representations
 * following RFC 9110 q-values and order tie-breaking. Wildcards never override HTML.
 */
export function negotiateMediaType(acceptHeader: string | null): NegotiatedType {
  if (!acceptHeader) return "text/html";
  const ranges = parseAccept(acceptHeader);
  if (ranges.length === 0) return "text/html";

  let htmlExact: MediaRange | undefined;
  let htmlWildcardQ = 0;
  const bestAlt = new Map<Exclude<NegotiatedType, "text/html">, MediaRange>();

  for (const range of ranges) {
    if (range.type === "text/html") {
      if (!htmlExact || range.q > htmlExact.q) htmlExact = range;
    } else if (range.type === "text/*" || range.type === "*/*") {
      if (range.q > htmlWildcardQ) htmlWildcardQ = range.q;
    } else if ((NEGOTIABLE_ALT_TYPES as readonly string[]).includes(range.type)) {
      const key = range.type as Exclude<NegotiatedType, "text/html">;
      const prev = bestAlt.get(key);
      if (!prev || range.q > prev.q || (range.q === prev.q && range.index < prev.index)) {
        bestAlt.set(key, range);
      }
    }
  }

  let winner: { type: Exclude<NegotiatedType, "text/html">; q: number; index: number } | undefined;
  for (const [type, range] of bestAlt.entries()) {
    if (range.q <= 0) continue;
    if (!winner || range.q > winner.q || (range.q === winner.q && range.index < winner.index)) {
      winner = { type, q: range.q, index: range.index };
    }
  }

  if (!winner) return "text/html";
  if (htmlExact) {
    if (winner.q > htmlExact.q) return winner.type;
    if (winner.q < htmlExact.q) return "text/html";
    return winner.index < htmlExact.index ? winner.type : "text/html";
  }
  return winner.q >= htmlWildcardQ ? winner.type : "text/html";
}

/**
 * Returns true when an RFC 9110 Accept header explicitly requests text/markdown
 * with non-zero quality at least as high as text/html (breaking ties by order).
 */
export function prefersMarkdown(acceptHeader: string | null): boolean {
  return negotiateMediaType(acceptHeader) === "text/markdown";
}

export function markdownCandidateFor(pathname: string): string | null {
  if (pathname === "/" || pathname === "/index.html") return HOME_MARKDOWN;
  if (pathname.startsWith("/.well-known/") || pathname === "/mcp") return null;
  if (pathname.endsWith("/index.html")) return `${pathname.slice(0, -10)}index.md`;
  if (pathname.endsWith(".html")) return `${pathname.slice(0, -5)}.md`;
  if (STATIC_EXT_RE.test(pathname)) return null;
  const normalized = pathname.replace(/\/+$/, "");
  if (!normalized) return HOME_MARKDOWN;
  return `${normalized}/index.md`;
}

function articleMatch(pathname: string): { slug: string; basePath: string } | null {
  const match = ARTICLE_PATH_RE.exec(pathname);
  if (!match?.[1]) return null;
  const basePath = pathname.endsWith("/") ? pathname : `${pathname}/`;
  return { slug: match[1], basePath };
}

function appendVary(headers: Headers, token: string): void {
  const existing = headers.get("Vary");
  if (!existing) {
    headers.set("Vary", token);
    return;
  }
  const tokens = existing
    .split(",")
    .map((part) => part.trim().toLowerCase())
    .filter(Boolean);
  if (!tokens.includes(token.toLowerCase())) {
    headers.set("Vary", `${existing}, ${token}`);
  }
}

async function loadPdfMap(origin: string, assets?: PagesContext["env"]["ASSETS"]): Promise<Map<string, string>> {
  if (cachedPdfMap) return cachedPdfMap;
  const map = new Map<string, string>();
  if (!assets) return map;
  try {
    const res = await assets.fetch(new Request(new URL("/pdf/index.json", origin).toString()));
    if (res.ok) {
      const data = (await res.json()) as PdfIndexFile;
      const entries = data?.entries || {};
      for (const [slug, info] of Object.entries(entries)) {
        const light = info?.files?.light;
        if (typeof light === "string" && light.trim()) {
          map.set(slug, light.trim());
        }
      }
      cachedPdfMap = map;
    }
  } catch {
    // Graceful fallback when /pdf/index.json is unavailable.
  }
  return map;
}

async function fetchArticleMetadata(
  origin: string,
  basePath: string,
  assets?: PagesContext["env"]["ASSETS"],
): Promise<{ rawText: string; parsed: ArticleMetadata | null } | null> {
  if (!assets) return null;
  try {
    const res = await assets.fetch(new Request(new URL(`${basePath}metadata.json`, origin).toString()));
    if (!res.ok) return null;
    const rawText = await res.text();
    const json: unknown = JSON.parse(rawText);
    return { rawText, parsed: parseArticleMetadata(json, `${SITE_ORIGIN}${basePath}`) };
  } catch {
    return null;
  }
}

function injectAgentFrontmatter(markdown: string): string {
  if (!markdown.startsWith("---\n") && !markdown.startsWith("---\r\n")) return markdown;
  const eol = markdown.startsWith("---\r\n") ? "\r\n" : "\n";
  const closingMarker = `${eol}---${eol}`;
  const closeIdx = markdown.indexOf(closingMarker, 3);
  if (closeIdx < 0) return markdown;
  const frontmatter = markdown.slice(0, closeIdx);
  if (/^agent:/m.test(frontmatter)) return markdown;
  const agentBlock = [
    "agent:",
    `  instructions: ${JSON.stringify(AGENT_SEARCH_INSTRUCTIONS)}`,
    `  endpoint: ${JSON.stringify(AGENT_SEARCH_ENDPOINT)}`,
    '  method: "GET"',
    `  documentation: ${JSON.stringify(AGENT_SEARCH_DOCS)}`,
  ].join(eol);
  return `${frontmatter}${eol}${agentBlock}${markdown.slice(closeIdx)}`;
}

function estimateTokens(text: string): number {
  return Math.max(1, Math.ceil(text.length / 4));
}

function sharedDiscoveryLinks(canonicalUrl: string, signposting: string[]): string {
  return [
    `<${canonicalUrl}>; rel="canonical"`,
    `</.well-known/search?q={query}>; rel="search"; type="text/markdown"`,
    `</.well-known/api-catalog>; rel="api-catalog"; type="application/linkset+json"`,
    `</.well-known/agent-skills/index.json>; rel="service-doc"; type="application/json"`,
    ...signposting,
  ].join(", ");
}

export async function onRequest(context: PagesContext): Promise<Response> {
  const { request, env, next } = context;
  if (request.method !== "GET" && request.method !== "HEAD") {
    return next();
  }

  const url = new URL(request.url);
  if (url.pathname === "/mcp") {
    return next();
  }
  if (url.pathname.startsWith("/.well-known/")) {
    const wkRes = await next();
    const wkCt = (wkRes.headers.get("Content-Type") || "").toLowerCase();
    if (wkRes.status === 200 && wkCt.includes("text/html")) {
      return new Response("Not Found\n", {
        status: 404,
        headers: {
          "Content-Type": "text/plain; charset=utf-8",
          "Cache-Control": "public, max-age=300",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }
    return wkRes;
  }

  const article = articleMatch(url.pathname);
  const negotiated = negotiateMediaType(request.headers.get("Accept"));
  const canonicalUrl = `${SITE_ORIGIN}${url.pathname === "/index.html" ? "/" : url.pathname}`;

  let metaResult: { rawText: string; parsed: ArticleMetadata | null } | null = null;
  let pdfFile: string | undefined;

  const ensureArticleContext = async (): Promise<void> => {
    if (!article) return;
    if (!metaResult) {
      metaResult = await fetchArticleMetadata(url.origin, article.basePath, env?.ASSETS);
    }
    if (pdfFile === undefined && env?.ASSETS) {
      const pdfMap = await loadPdfMap(url.origin, env.ASSETS);
      pdfFile = pdfMap.get(article.slug) || "";
    }
  };

  // Bibliographic content negotiation for articles (JSON-LD, BibTeX, CSL-JSON, RIS, Linkset)
  if (
    article &&
    env?.ASSETS &&
    (negotiated === "application/ld+json" ||
      negotiated === "application/x-bibtex" ||
      negotiated === "application/vnd.citationstyles.csl+json" ||
      negotiated === "application/x-research-info-systems" ||
      negotiated === "application/linkset+json")
  ) {
    await ensureArticleContext();
    if (metaResult) {
      const signposting = buildSignpostingLinks(url.pathname, metaResult.parsed, pdfFile || undefined);
      let body: string | null = null;
      let contentType = "application/ld+json; charset=utf-8";

      if (negotiated === "application/ld+json") {
        body = metaResult.rawText;
        contentType = "application/ld+json; charset=utf-8";
      } else if (negotiated === "application/x-bibtex" && metaResult.parsed) {
        body = formatBibTeX(metaResult.parsed, article.slug);
        contentType = "application/x-bibtex; charset=utf-8";
      } else if (negotiated === "application/vnd.citationstyles.csl+json" && metaResult.parsed) {
        body = `${JSON.stringify(formatCslJson(metaResult.parsed, article.slug), null, 2)}\n`;
        contentType = "application/vnd.citationstyles.csl+json; charset=utf-8";
      } else if (negotiated === "application/x-research-info-systems" && metaResult.parsed) {
        body = formatRis(metaResult.parsed, article.slug);
        contentType = "application/x-research-info-systems; charset=utf-8";
      } else if (negotiated === "application/linkset+json") {
        body = `${JSON.stringify(formatLinksetJson(url.pathname, metaResult.parsed, pdfFile || undefined), null, 2)}\n`;
        contentType = "application/linkset+json; charset=utf-8";
      }

      if (body !== null) {
        const headers = new Headers({
          "Content-Type": contentType,
          "Content-Signal": CONTENT_SIGNAL,
          "X-Content-Type-Options": "nosniff",
          "Access-Control-Allow-Origin": "*",
          "Cross-Origin-Resource-Policy": "cross-origin",
          "Cache-Control": "public, max-age=3600",
          Vary: "Accept",
          Link: sharedDiscoveryLinks(canonicalUrl, signposting),
        });
        return new Response(request.method === "HEAD" ? null : body, {
          status: 200,
          headers,
        });
      }
    }
  }

  // Markdown content negotiation
  if (negotiated === "text/markdown" && env?.ASSETS) {
    const mdPath = markdownCandidateFor(url.pathname);
    if (mdPath) {
      const assetUrl = new URL(mdPath, url.origin);
      const mdRes = await env.ASSETS.fetch(
        new Request(assetUrl.toString(), {
          method: "GET",
          headers: { Accept: "text/markdown, text/plain;q=0.9, */*;q=0.1" },
        }),
      );
      if (mdRes.ok) {
        await ensureArticleContext();
        const rawText = await mdRes.text();
        const body = mdPath === HOME_MARKDOWN ? rawText : injectAgentFrontmatter(rawText);
        const headers = new Headers(mdRes.headers);
        headers.set("Content-Type", "text/markdown; charset=utf-8");
        headers.set("x-markdown-tokens", String(estimateTokens(body)));
        headers.set("Content-Signal", CONTENT_SIGNAL);
        headers.set("X-Content-Type-Options", "nosniff");
        headers.set("Access-Control-Allow-Origin", "*");
        headers.set("Cross-Origin-Resource-Policy", "cross-origin");
        headers.delete("Content-Length");
        headers.delete("ETag");
        appendVary(headers, "Accept");

        const signposting = article
          ? buildSignpostingLinks(url.pathname, metaResult?.parsed ?? null, pdfFile || undefined)
          : [];
        headers.set("Link", sharedDiscoveryLinks(canonicalUrl, signposting));

        return new Response(request.method === "HEAD" ? null : body, {
          status: mdRes.status,
          statusText: mdRes.statusText,
          headers,
        });
      }
    }
  }

  // Default HTML pass-through with Vary: Accept and complete FAIR Signposting Link headers
  const response = await next();
  const contentType = (response.headers.get("Content-Type") || "").toLowerCase();
  if (!contentType.includes("text/html")) {
    return response;
  }

  const headers = new Headers(response.headers);
  appendVary(headers, "Accept");
  if (response.status === 200 && article) {
    await ensureArticleContext();
    const signposting = buildSignpostingLinks(url.pathname, metaResult?.parsed ?? null, pdfFile || undefined);
    for (const link of signposting) {
      headers.append("Link", link);
    }
  }
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}
