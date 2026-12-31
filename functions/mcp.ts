// Read-only Streamable HTTP Model Context Protocol (MCP) server for rgoswami.me.
// Endpoint: POST https://rgoswami.me/mcp (JSON-RPC 2.0, MCP protocol 2025-03-26 / 2025-11-25)

import {
  type AssetsBinding,
  DEFAULT_LIMIT,
  MAX_LIMIT,
  SITE_ORIGIN,
  formatSearchMarkdown,
  listTopics,
  loadSearchCorpus,
  searchCorpus,
} from "../scripts/agent-search.ts";
import {
  AUTHOR_ORCID,
  formatBibTeX,
  formatCslJson,
  parseArticleMetadata,
} from "../scripts/scholarly-bib.ts";

interface PagesContext {
  request: Request;
  env: { ASSETS?: AssetsBinding };
}

interface JsonRpcRequest {
  jsonrpc?: string;
  id?: string | number | null;
  method?: string;
  params?: Record<string, unknown>;
}

interface JsonRpcResponse {
  jsonrpc: "2.0";
  id: string | number | null;
  result?: unknown;
  error?: { code: number; message: string; data?: unknown };
}

const SUPPORTED_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26"];
const DEFAULT_PROTOCOL_VERSION = "2025-03-26";
const SERVER_INFO = {
  name: "rgoswami-me",
  title: "Rohit Goswami Technical Blog & Research Notes",
  version: "1.0.0",
};

const SLUG_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

const READ_ONLY_ANNOTATIONS = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
};

const TOOLS = [
  {
    name: "search_posts",
    description:
      "Search technical essays and snippets on rgoswami.me using Okapi BM25 ranking with optional section, tag, category, series, and year filters.",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "Search keywords or natural-language query." },
        section: { type: "string", enum: ["posts", "snippets"], description: "Restrict results to posts or snippets." },
        tag: { type: "string", description: "Filter by tag name or slug (e.g. fortran, python, nix)." },
        category: { type: "string", description: "Filter by category (e.g. programming, research, notes)." },
        series: { type: "string", description: "Filter by series name or slug (e.g. eOn, f2py)." },
        year: { type: "string", description: "Filter by 4-digit publication year (e.g. 2026)." },
        limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, default: DEFAULT_LIMIT },
      },
      required: ["query"],
      additionalProperties: false,
    },
    annotations: READ_ONLY_ANNOTATIONS,
  },
  {
    name: "get_post",
    description: "Fetch the full Markdown copy of an article on rgoswami.me by slug or path.",
    inputSchema: {
      type: "object",
      properties: {
        path: {
          type: "string",
          description: "Article slug (e.g. 'neb-rmsd-projection') or path (e.g. '/posts/neb-rmsd-projection/').",
        },
        section: {
          type: "string",
          enum: ["posts", "snippets"],
          default: "posts",
          description: "Section used when only a bare slug is passed.",
        },
      },
      required: ["path"],
      additionalProperties: false,
    },
    annotations: READ_ONLY_ANNOTATIONS,
  },
  {
    name: "get_citation",
    description: "Return bibliographic citation metadata for an article in BibTeX, CSL-JSON, or Schema.org JSON-LD.",
    inputSchema: {
      type: "object",
      properties: {
        path: {
          type: "string",
          description: "Article slug (e.g. 'neb-rmsd-projection') or path (e.g. '/posts/neb-rmsd-projection/').",
        },
        section: {
          type: "string",
          enum: ["posts", "snippets"],
          default: "posts",
        },
        format: {
          type: "string",
          enum: ["bibtex", "csl-json", "json-ld"],
          default: "bibtex",
        },
      },
      required: ["path"],
      additionalProperties: false,
    },
    annotations: READ_ONLY_ANNOTATIONS,
  },
  {
    name: "list_topics",
    description: "List tags, categories, and series across rgoswami.me ordered by article count.",
    inputSchema: {
      type: "object",
      properties: {
        limit: { type: "integer", minimum: 1, maximum: 100, default: 30 },
      },
      additionalProperties: false,
    },
    annotations: READ_ONLY_ANNOTATIONS,
  },
  {
    name: "site_info",
    description: "Return author identity, ORCID, institutional affiliation, feeds, and discovery endpoints for rgoswami.me.",
    inputSchema: {
      type: "object",
      properties: {},
      additionalProperties: false,
    },
    annotations: READ_ONLY_ANNOTATIONS,
  },
];

const STATIC_RESOURCES = [
  {
    uri: `${SITE_ORIGIN}/llms.txt`,
    name: "llms.txt",
    title: "Site map for agents (llms.txt)",
    description: "Concise Markdown overview of rgoswami.me, feeds, research software, and related sites.",
    mimeType: "text/markdown",
    assetPath: "/llms.txt",
  },
  {
    uri: `${SITE_ORIGIN}/search-index.json`,
    name: "search-index.json",
    title: "Compact article search index",
    description: "Structured JSON index of posts and snippets with tags, series, headings, and excerpts.",
    mimeType: "application/json",
    assetPath: "/search-index.json",
  },
  {
    uri: `${SITE_ORIGIN}/.well-known/api-catalog`,
    name: "api-catalog",
    title: "RFC 9727 API catalog",
    description: "Linkset describing all machine-readable endpoints on rgoswami.me.",
    mimeType: "application/linkset+json",
    assetPath: "/.well-known/api-catalog",
  },
  {
    uri: `${SITE_ORIGIN}/feed.json`,
    name: "feed.json",
    title: "JSON Feed",
    description: "Recent essays and snippets from rgoswami.me in JSON Feed format.",
    mimeType: "application/feed+json",
    assetPath: "/feed.json",
  },
];

function corsHeaders(extra: Record<string, string> = {}): Headers {
  return new Headers({
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type, Accept, MCP-Protocol-Version, Mcp-Session-Id",
    "Cross-Origin-Resource-Policy": "cross-origin",
    "X-Content-Type-Options": "nosniff",
    "Cache-Control": "no-store",
    ...extra,
  });
}

function normalizeArticleRef(
  rawPath: string,
  defaultSection = "posts",
): { section: "posts" | "snippets"; slug: string; basePath: string } | null {
  const cleaned = rawPath
    .trim()
    .replace(/^https?:\/\/rgoswami\.me/i, "")
    .replace(/\/(?:index\.md|index\.html|metadata\.json)$/i, "")
    .replace(/^\/+|\/+$/g, "");
  if (!cleaned) return null;

  const parts = cleaned.split("/");
  if (parts.length === 1) {
    const slug = parts[0]!;
    const section = defaultSection === "snippets" ? "snippets" : "posts";
    if (!SLUG_RE.test(slug)) return null;
    return { section, slug, basePath: `/${section}/${slug}/` };
  }
  if (parts.length === 2 && (parts[0] === "posts" || parts[0] === "snippets")) {
    const slug = parts[1]!;
    if (!SLUG_RE.test(slug)) return null;
    return { section: parts[0], slug, basePath: `/${parts[0]}/${slug}/` };
  }
  return null;
}

async function handleToolCall(
  name: string,
  args: Record<string, unknown>,
  origin: string,
  assets?: AssetsBinding,
): Promise<{ content: Array<{ type: "text"; text: string }>; structuredContent?: unknown; isError?: boolean }> {
  if (name === "site_info") {
    const info = {
      site: SITE_ORIGIN,
      title: "Rohit Goswami",
      author: {
        name: "Rohit Goswami",
        alternateName: "HaoZeke",
        orcid: AUTHOR_ORCID,
        researchProfile: "https://research.rgoswami.me/#person",
        currentAffiliation: { name: "SURF", ror: "https://ror.org/009vhk114" },
      },
      endpoints: {
        search: `${SITE_ORIGIN}/.well-known/search?q={query}`,
        mcp: `${SITE_ORIGIN}/mcp`,
        mcpServerCard: `${SITE_ORIGIN}/.well-known/mcp/server-card.json`,
        apiCatalog: `${SITE_ORIGIN}/.well-known/api-catalog`,
        agentSkills: `${SITE_ORIGIN}/.well-known/agent-skills/index.json`,
        llmsTxt: `${SITE_ORIGIN}/llms.txt`,
        searchIndex: `${SITE_ORIGIN}/search-index.json`,
        jsonFeed: `${SITE_ORIGIN}/feed.json`,
        rss: `${SITE_ORIGIN}/index.xml`,
        atom: `${SITE_ORIGIN}/atom.xml`,
      },
      contentNegotiation: [
        "text/markdown",
        "application/ld+json",
        "application/x-bibtex",
        "application/vnd.citationstyles.csl+json",
      ],
    };
    return {
      content: [{ type: "text", text: JSON.stringify(info, null, 2) }],
      structuredContent: info,
    };
  }

  if (name === "search_posts") {
    const query = typeof args.query === "string" ? args.query.trim() : "";
    if (!query) {
      return { content: [{ type: "text", text: "Error: 'query' must be a non-empty string." }], isError: true };
    }
    const rawLimit = typeof args.limit === "number" ? args.limit : DEFAULT_LIMIT;
    const limit = Math.max(1, Math.min(MAX_LIMIT, Math.trunc(rawLimit)));
    const options = {
      query,
      ...(typeof args.section === "string" && args.section.trim() ? { section: args.section.trim() } : {}),
      ...(typeof args.tag === "string" && args.tag.trim() ? { tag: args.tag.trim() } : {}),
      ...(typeof args.category === "string" && args.category.trim() ? { category: args.category.trim() } : {}),
      ...(typeof args.series === "string" && args.series.trim() ? { series: args.series.trim() } : {}),
      ...(typeof args.year === "string" && args.year.trim() ? { year: args.year.trim() } : {}),
      limit,
    };
    const corpus = await loadSearchCorpus(origin, assets);
    const outcome = searchCorpus(corpus, options);
    return {
      content: [{ type: "text", text: formatSearchMarkdown(options, outcome) }],
      structuredContent: {
        total: outcome.total,
        results: outcome.results.map(({ entry, score, canonicalUrl, markdownUrl }) => ({
          title: entry.title || canonicalUrl,
          url: canonicalUrl,
          markdownUrl,
          date: entry.isoDate || entry.date || "",
          section: entry.section || "",
          tags: entry.tags || [],
          series: entry.series || [],
          score,
        })),
      },
    };
  }

  if (name === "list_topics") {
    const limit =
      typeof args.limit === "number" && Number.isFinite(args.limit)
        ? Math.max(1, Math.min(100, Math.trunc(args.limit)))
        : 30;
    const corpus = await loadSearchCorpus(origin, assets);
    const summary = listTopics(corpus, limit);
    return {
      content: [{ type: "text", text: JSON.stringify(summary, null, 2) }],
      structuredContent: summary,
    };
  }

  if (name === "get_post") {
    const rawPath = typeof args.path === "string" ? args.path : "";
    const defaultSection = typeof args.section === "string" ? args.section : "posts";
    const ref = normalizeArticleRef(rawPath, defaultSection);
    if (!ref) {
      return {
        content: [{ type: "text", text: `Error: invalid article path or slug '${rawPath}'.` }],
        isError: true,
      };
    }
    if (!assets) {
      return { content: [{ type: "text", text: "Error: static assets binding unavailable." }], isError: true };
    }
    const mdRes = await assets.fetch(new Request(new URL(`${ref.basePath}index.md`, origin).toString()));
    if (!mdRes.ok) {
      return {
        content: [{ type: "text", text: `Article not found at ${ref.basePath}index.md (HTTP ${mdRes.status}).` }],
        isError: true,
      };
    }
    const markdown = await mdRes.text();
    return {
      content: [{ type: "text", text: markdown }],
      structuredContent: {
        url: `${SITE_ORIGIN}${ref.basePath}`,
        markdownUrl: `${SITE_ORIGIN}${ref.basePath}index.md`,
        length: markdown.length,
      },
    };
  }

  if (name === "get_citation") {
    const rawPath = typeof args.path === "string" ? args.path : "";
    const defaultSection = typeof args.section === "string" ? args.section : "posts";
    const format = typeof args.format === "string" ? args.format.toLowerCase() : "bibtex";
    const ref = normalizeArticleRef(rawPath, defaultSection);
    if (!ref) {
      return {
        content: [{ type: "text", text: `Error: invalid article path or slug '${rawPath}'.` }],
        isError: true,
      };
    }
    if (!assets) {
      return { content: [{ type: "text", text: "Error: static assets binding unavailable." }], isError: true };
    }
    const metaRes = await assets.fetch(new Request(new URL(`${ref.basePath}metadata.json`, origin).toString()));
    if (!metaRes.ok) {
      return {
        content: [{ type: "text", text: `Metadata not found at ${ref.basePath}metadata.json (HTTP ${metaRes.status}).` }],
        isError: true,
      };
    }
    const rawText = await metaRes.text();
    const parsed = parseArticleMetadata(JSON.parse(rawText), `${SITE_ORIGIN}${ref.basePath}`);
    if (!parsed) {
      return { content: [{ type: "text", text: "Error: unable to parse article JSON-LD metadata." }], isError: true };
    }

    if (format === "json-ld") {
      return { content: [{ type: "text", text: rawText }] };
    }
    if (format === "csl-json") {
      const csl = formatCslJson(parsed, ref.slug);
      return {
        content: [{ type: "text", text: JSON.stringify(csl, null, 2) }],
        structuredContent: csl,
      };
    }
    return { content: [{ type: "text", text: formatBibTeX(parsed, ref.slug) }] };
  }

  return {
    content: [{ type: "text", text: `Unknown tool: ${name}` }],
    isError: true,
  };
}

async function handleResourceRead(
  uri: string,
  origin: string,
  assets?: AssetsBinding,
): Promise<{ contents: Array<{ uri: string; mimeType: string; text: string }> } | { error: { code: number; message: string } }> {
  if (!assets) {
    return { error: { code: -32603, message: "Static assets binding unavailable" } };
  }

  const staticMatch = STATIC_RESOURCES.find((r) => r.uri === uri);
  if (staticMatch) {
    const res = await assets.fetch(new Request(new URL(staticMatch.assetPath, origin).toString()));
    if (!res.ok) {
      return { error: { code: -32002, message: `Resource not found: ${uri}` } };
    }
    return {
      contents: [{ uri, mimeType: staticMatch.mimeType, text: await res.text() }],
    };
  }

  const ref = normalizeArticleRef(uri);
  if (ref) {
    const mdRes = await assets.fetch(new Request(new URL(`${ref.basePath}index.md`, origin).toString()));
    if (!mdRes.ok) {
      return { error: { code: -32002, message: `Resource not found: ${uri}` } };
    }
    return {
      contents: [{ uri: `${SITE_ORIGIN}${ref.basePath}index.md`, mimeType: "text/markdown", text: await mdRes.text() }],
    };
  }

  return { error: { code: -32002, message: `Unsupported or out-of-scope resource URI: ${uri}` } };
}

async function dispatchRpc(
  msg: JsonRpcRequest,
  origin: string,
  assets?: AssetsBinding,
): Promise<JsonRpcResponse | null> {
  if (!msg || typeof msg !== "object" || msg.jsonrpc !== "2.0" || typeof msg.method !== "string") {
    return {
      jsonrpc: "2.0",
      id: msg?.id ?? null,
      error: { code: -32600, message: "Invalid Request" },
    };
  }

  // Notifications carry no id and expect no JSON-RPC response object.
  const isNotification = msg.id === undefined;
  const id = msg.id ?? null;
  const params = (msg.params && typeof msg.params === "object" ? msg.params : {}) as Record<string, unknown>;

  if (isNotification) {
    return null;
  }

  switch (msg.method) {
    case "initialize": {
      const requested = typeof params.protocolVersion === "string" ? params.protocolVersion : "";
      const protocolVersion = SUPPORTED_VERSIONS.includes(requested) ? requested : DEFAULT_PROTOCOL_VERSION;
      return {
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion,
          capabilities: {
            tools: { listChanged: false },
            resources: { subscribe: false, listChanged: false },
          },
          serverInfo: SERVER_INFO,
          instructions:
            "Read-only MCP server for rgoswami.me. Use search_posts for BM25 keyword/tag/series search, get_post to read full Markdown articles, and get_citation for BibTeX, CSL-JSON, or JSON-LD.",
        },
      };
    }

    case "ping":
      return { jsonrpc: "2.0", id, result: {} };

    case "tools/list":
      return { jsonrpc: "2.0", id, result: { tools: TOOLS } };

    case "tools/call": {
      const name = typeof params.name === "string" ? params.name : "";
      const toolArgs =
        params.arguments && typeof params.arguments === "object"
          ? (params.arguments as Record<string, unknown>)
          : {};
      if (!name) {
        return { jsonrpc: "2.0", id, error: { code: -32602, message: "Missing tool name" } };
      }
      const result = await handleToolCall(name, toolArgs, origin, assets);
      return { jsonrpc: "2.0", id, result };
    }

    case "resources/list":
      return {
        jsonrpc: "2.0",
        id,
        result: {
          resources: STATIC_RESOURCES.map(({ uri, name, title, description, mimeType }) => ({
            uri,
            name,
            title,
            description,
            mimeType,
          })),
        },
      };

    case "resources/read": {
      const uri = typeof params.uri === "string" ? params.uri.trim() : "";
      if (!uri) {
        return { jsonrpc: "2.0", id, error: { code: -32602, message: "Missing resource uri" } };
      }
      const res = await handleResourceRead(uri, origin, assets);
      if ("error" in res) {
        return { jsonrpc: "2.0", id, error: res.error };
      }
      return { jsonrpc: "2.0", id, result: res };
    }

    default:
      return {
        jsonrpc: "2.0",
        id,
        error: { code: -32601, message: `Method not found: ${msg.method}` },
      };
  }
}

export async function onRequest({ request, env }: PagesContext): Promise<Response> {
  const method = request.method.toUpperCase();

  if (method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders() });
  }

  // Per MCP Streamable HTTP specification, stateless servers without server-initiated SSE return 405 on GET.
  if (method !== "POST") {
    return new Response(
      JSON.stringify({
        error: "Method Not Allowed. Send JSON-RPC 2.0 POST requests to /mcp.",
        serverCard: `${SITE_ORIGIN}/.well-known/mcp/server-card.json`,
      }) + "\n",
      {
        status: 405,
        headers: corsHeaders({
          Allow: "POST, OPTIONS",
          "Content-Type": "application/json; charset=utf-8",
        }),
      },
    );
  }

  let payload: unknown;
  try {
    payload = await request.json();
  } catch {
    const err: JsonRpcResponse = {
      jsonrpc: "2.0",
      id: null,
      error: { code: -32700, message: "Parse error" },
    };
    return new Response(JSON.stringify(err), {
      status: 400,
      headers: corsHeaders({ "Content-Type": "application/json; charset=utf-8" }),
    });
  }

  const origin = new URL(request.url).origin;
  const protoHeader = request.headers.get("MCP-Protocol-Version");
  const negotiatedHeader =
    protoHeader && SUPPORTED_VERSIONS.includes(protoHeader) ? protoHeader : DEFAULT_PROTOCOL_VERSION;

  if (Array.isArray(payload)) {
    if (payload.length === 0) {
      return new Response(
        JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32600, message: "Invalid Request" } }),
        {
          status: 400,
          headers: corsHeaders({ "Content-Type": "application/json; charset=utf-8" }),
        },
      );
    }
    const responses: JsonRpcResponse[] = [];
    for (const item of payload) {
      const resp = await dispatchRpc(item as JsonRpcRequest, origin, env?.ASSETS);
      if (resp) responses.push(resp);
    }
    if (responses.length === 0) {
      return new Response(null, {
        status: 202,
        headers: corsHeaders({ "MCP-Protocol-Version": negotiatedHeader }),
      });
    }
    return new Response(JSON.stringify(responses), {
      status: 200,
      headers: corsHeaders({
        "Content-Type": "application/json; charset=utf-8",
        "MCP-Protocol-Version": negotiatedHeader,
      }),
    });
  }

  const response = await dispatchRpc(payload as JsonRpcRequest, origin, env?.ASSETS);
  if (!response) {
    return new Response(null, {
      status: 202,
      headers: corsHeaders({ "MCP-Protocol-Version": negotiatedHeader }),
    });
  }

  return new Response(JSON.stringify(response), {
    status: 200,
    headers: corsHeaders({
      "Content-Type": "application/json; charset=utf-8",
      "MCP-Protocol-Version": negotiatedHeader,
    }),
  });
}
