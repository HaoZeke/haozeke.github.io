// Content negotiation (RFC 9110 Accept: text/markdown), Content-Signal, x-markdown-tokens,
// and FAIR Signposting HTTP Link headers for rgoswami.me.

interface PagesContext {
  request: Request;
  env: { ASSETS?: { fetch(request: Request): Promise<Response> } };
  next: () => Promise<Response>;
}

const SITE_ORIGIN = "https://rgoswami.me";
const AUTHOR_ORCID = "https://orcid.org/0000-0002-2393-8056";
const CONTENT_SIGNAL = "search=yes, ai-input=yes, ai-train=yes";
const HOME_MARKDOWN = "/llms.txt";
const AGENT_SEARCH_ENDPOINT = `${SITE_ORIGIN}/.well-known/search?q={query}`;
const AGENT_SEARCH_DOCS = "https://developers.cloudflare.com/ai-search/how-to/search-for-agents/";
const AGENT_SEARCH_INSTRUCTIONS =
  "Use this search API to find relevant content across rgoswami.me with keywords or natural-language queries, instead of crawling individual pages. Results are returned in Markdown.";

const STATIC_EXT_RE =
  /\.(?:avif|bib|capnp|cff|css|epub|gif|gz|ico|jpe?g|js|json|map|md|mjs|opml|pdf|pf_meta|pagefind|png|svg|toml|ttf|txt|wasm|webmanifest|webp|woff2?|xml)$/i;

const ARTICLE_PATH_RE = /^\/(?:posts|snippets)\/([^/]+)\/?$/;

interface MediaRange {
  type: string;
  q: number;
  index: number;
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
 * Returns true when an RFC 9110 Accept header explicitly requests text/markdown
 * with non-zero quality at least as high as text/html (breaking ties by order).
 */
export function prefersMarkdown(acceptHeader: string | null): boolean {
  if (!acceptHeader) return false;
  const ranges = parseAccept(acceptHeader);
  let mdQ = 0;
  let mdIndex = Number.POSITIVE_INFINITY;
  let htmlExact: MediaRange | undefined;
  let htmlWildcardQ = 0;

  for (const range of ranges) {
    if (range.type === "text/markdown") {
      if (range.q > mdQ || (range.q === mdQ && range.index < mdIndex)) {
        mdQ = range.q;
        mdIndex = range.index;
      }
    } else if (range.type === "text/html") {
      if (!htmlExact || range.q > htmlExact.q) htmlExact = range;
    } else if (range.type === "text/*" || range.type === "*/*") {
      if (range.q > htmlWildcardQ) htmlWildcardQ = range.q;
    }
  }

  if (mdQ <= 0) return false;
  if (htmlExact) {
    if (mdQ > htmlExact.q) return true;
    if (mdQ < htmlExact.q) return false;
    return mdIndex < htmlExact.index;
  }
  return mdQ >= htmlWildcardQ;
}

export function markdownCandidateFor(pathname: string): string | null {
  if (pathname === "/" || pathname === "/index.html") return HOME_MARKDOWN;
  if (pathname.startsWith("/.well-known/")) return null;
  if (pathname.endsWith("/index.html")) return `${pathname.slice(0, -10)}index.md`;
  if (pathname.endsWith(".html")) return `${pathname.slice(0, -5)}.md`;
  if (STATIC_EXT_RE.test(pathname)) return null;
  const normalized = pathname.replace(/\/+$/, "");
  if (!normalized) return HOME_MARKDOWN;
  return `${normalized}/index.md`;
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

function signpostingLinksFor(pathname: string): string[] {
  const match = ARTICLE_PATH_RE.exec(pathname);
  if (!match) return [];
  const basePath = pathname.endsWith("/") ? pathname : `${pathname}/`;
  return [
    `<${SITE_ORIGIN}${basePath}metadata.json>; rel="describedby"; type="application/ld+json"; profile="https://schema.org/"`,
    `<${AUTHOR_ORCID}>; rel="author"`,
    `<https://schema.org/BlogPosting>; rel="type"`,
  ];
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

export async function onRequest(context: PagesContext): Promise<Response> {
  const { request, env, next } = context;
  if (request.method !== "GET" && request.method !== "HEAD") {
    return next();
  }

  const url = new URL(request.url);
  if (prefersMarkdown(request.headers.get("Accept")) && env?.ASSETS) {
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

        const canonicalUrl = `${SITE_ORIGIN}${url.pathname === "/index.html" ? "/" : url.pathname}`;
        const links = [
          `<${canonicalUrl}>; rel="canonical"`,
          `</.well-known/search?q={query}>; rel="search"; type="text/markdown"`,
          `</.well-known/api-catalog>; rel="api-catalog"; type="application/linkset+json"`,
          `</.well-known/agent-skills/index.json>; rel="service-doc"; type="application/json"`,
          ...signpostingLinksFor(url.pathname),
        ];
        headers.set("Link", links.join(", "));

        return new Response(request.method === "HEAD" ? null : body, {
          status: mdRes.status,
          statusText: mdRes.statusText,
          headers,
        });
      }
    }
  }

  const response = await next();
  const contentType = (response.headers.get("Content-Type") || "").toLowerCase();
  if (!contentType.includes("text/html")) {
    return response;
  }

  const headers = new Headers(response.headers);
  appendVary(headers, "Accept");
  if (response.status === 200) {
    const signposting = signpostingLinksFor(url.pathname);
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
