// Read-only Streamable HTTP MCP endpoint tests: POST /mcp

import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { onRequest } from "../functions/mcp.ts";
import { resetSearchCache } from "../scripts/agent-search.ts";

const SEARCH_FIXTURE = [
  {
    title: "Orthogonal to what? I. Reading an NEB plot",
    link: "/posts/neb-rmsd-projection/",
    section: "posts",
    isoDate: "2026-12-27",
    year: "2026",
    tags: ["eon", "neb", "python"],
    categories: ["notes"],
    series: ["eOn"],
    snippet: "Progress and orthogonal deviation from RMSD to each endpoint.",
    headings: "RMSD Projection Saddle Point",
    excerpt: "Nudged elastic band reaction coordinates.",
  },
  {
    title: "Quick Nix Shell Snippet",
    link: "/snippets/nix-shell/",
    section: "snippets",
    isoDate: "2025-11-01",
    year: "2025",
    tags: ["nix"],
    categories: ["tools"],
    series: [],
    snippet: "Reproducible dev shells.",
    excerpt: "Use nix develop.",
  },
];

const METADATA_FIXTURE = {
  "@context": "https://schema.org",
  "@graph": [
    {
      "@type": ["BlogPosting", "ScholarlyArticle"],
      headline: "Orthogonal to what? I. Reading an NEB plot",
      url: "https://rgoswami.me/posts/neb-rmsd-projection/",
      description: "Progress and orthogonal deviation from RMSD.",
      datePublished: "2026-12-27T00:52:00Z",
      inLanguage: "en-us",
      license: "https://creativecommons.org/licenses/by-nc-sa/4.0/",
      keywords: ["eon", "neb"],
      author: [{ "@type": "Person", name: "Rohit Goswami", identifier: "https://orcid.org/0000-0002-2393-8056" }],
    },
  ],
};

const ASSETS_MAP: Record<string, string> = {
  "/search-index.json": JSON.stringify(SEARCH_FIXTURE),
  "/llms.txt": "# Rohit Goswami\n\nTechnical essays.\n",
  "/.well-known/api-catalog": JSON.stringify({ linkset: [] }),
  "/feed.json": JSON.stringify({ version: "https://jsonfeed.org/version/1.1", items: [] }),
  "/posts/neb-rmsd-projection/index.md": "# Orthogonal to what?\n\nFull markdown body.\n",
  "/posts/neb-rmsd-projection/metadata.json": JSON.stringify(METADATA_FIXTURE),
};

const env = {
  ASSETS: {
    fetch: async (req: Request) => {
      const path = new URL(req.url).pathname;
      const body = ASSETS_MAP[path];
      return body ? new Response(body, { status: 200 }) : new Response("not found", { status: 404 });
    },
  },
};

function postMcp(body: unknown, headers: Record<string, string> = {}) {
  return onRequest({
    request: new Request("https://rgoswami.me/mcp", {
      method: "POST",
      headers: { "Content-Type": "application/json", ...headers },
      body: typeof body === "string" ? body : JSON.stringify(body),
    }),
    env,
  });
}

beforeEach(() => {
  resetSearchCache();
});

test("handles OPTIONS preflight and rejects GET with 405 per Streamable HTTP spec", async () => {
  const opt = await onRequest({
    request: new Request("https://rgoswami.me/mcp", { method: "OPTIONS" }),
    env,
  });
  assert.equal(opt.status, 204);
  assert.equal(opt.headers.get("Access-Control-Allow-Origin"), "*");

  const get = await onRequest({
    request: new Request("https://rgoswami.me/mcp", { method: "GET" }),
    env,
  });
  assert.equal(get.status, 405);
  assert.equal(get.headers.get("Allow"), "POST, OPTIONS");
  const errBody = (await get.json()) as { serverCard: string };
  assert.equal(errBody.serverCard, "https://rgoswami.me/.well-known/mcp/server-card.json");
});

test("handles initialize, notifications/initialized, ping, and tools/list", async () => {
  const initRes = await postMcp({
    jsonrpc: "2.0",
    id: 1,
    method: "initialize",
    params: { protocolVersion: "2025-03-26", clientInfo: { name: "test", version: "1.0" } },
  });
  assert.equal(initRes.status, 200);
  const init = (await initRes.json()) as { result: { protocolVersion: string; serverInfo: { name: string } } };
  assert.equal(init.result.protocolVersion, "2025-03-26");
  assert.equal(init.result.serverInfo.name, "rgoswami-me");

  const notifRes = await postMcp({ jsonrpc: "2.0", method: "notifications/initialized" });
  assert.equal(notifRes.status, 202);

  const pingRes = await postMcp({ jsonrpc: "2.0", id: 2, method: "ping" });
  assert.deepEqual((await pingRes.json()).result, {});

  const listRes = await postMcp({ jsonrpc: "2.0", id: 3, method: "tools/list" });
  const listed = (await listRes.json()) as { result: { tools: Array<{ name: string; annotations: { readOnlyHint: boolean } }> } };
  const names = listed.result.tools.map((t) => t.name);
  assert.deepEqual(names, ["search_posts", "get_post", "get_citation", "list_topics", "site_info"]);
  assert.ok(listed.result.tools.every((t) => t.annotations.readOnlyHint === true));
});

test("executes search_posts, get_post, get_citation, list_topics, and site_info", async () => {
  const searchRes = await postMcp({
    jsonrpc: "2.0",
    id: 10,
    method: "tools/call",
    params: { name: "search_posts", arguments: { query: "neb rmsd", series: "eOn" } },
  });
  const searchData = (await searchRes.json()) as {
    result: { content: Array<{ text: string }>; structuredContent: { total: number } };
  };
  assert.equal(searchData.result.structuredContent.total, 1);
  assert.ok(searchData.result.content[0]!.text.includes("Orthogonal to what?"));

  const postRes = await postMcp({
    jsonrpc: "2.0",
    id: 11,
    method: "tools/call",
    params: { name: "get_post", arguments: { path: "neb-rmsd-projection" } },
  });
  const postData = (await postRes.json()) as { result: { content: Array<{ text: string }> } };
  assert.ok(postData.result.content[0]!.text.includes("Full markdown body."));

  const bibRes = await postMcp({
    jsonrpc: "2.0",
    id: 12,
    method: "tools/call",
    params: { name: "get_citation", arguments: { path: "/posts/neb-rmsd-projection/", format: "bibtex" } },
  });
  const bibData = (await bibRes.json()) as { result: { content: Array<{ text: string }> } };
  assert.match(bibData.result.content[0]!.text, /@article\{goswami2026_neb_rmsd_projection/);

  const cslRes = await postMcp({
    jsonrpc: "2.0",
    id: 13,
    method: "tools/call",
    params: { name: "get_citation", arguments: { path: "neb-rmsd-projection", format: "csl-json" } },
  });
  const cslData = (await cslRes.json()) as { result: { structuredContent: { title: string } } };
  assert.equal(cslData.result.structuredContent.title, "Orthogonal to what? I. Reading an NEB plot");

  const topicsRes = await postMcp({
    jsonrpc: "2.0",
    id: 14,
    method: "tools/call",
    params: { name: "list_topics", arguments: {} },
  });
  const topicsData = (await topicsRes.json()) as {
    result: { structuredContent: { totalEntries: number; series: Array<{ name: string; count: number }> } };
  };
  assert.equal(topicsData.result.structuredContent.totalEntries, 2);
  assert.deepEqual(topicsData.result.structuredContent.series, [{ name: "eOn", count: 1 }]);

  const infoRes = await postMcp({
    jsonrpc: "2.0",
    id: 15,
    method: "tools/call",
    params: { name: "site_info", arguments: {} },
  });
  const infoData = (await infoRes.json()) as { result: { structuredContent: { author: { orcid: string } } } };
  assert.equal(infoData.result.structuredContent.author.orcid, "https://orcid.org/0000-0002-2393-8056");
});

test("lists and reads allowlisted resources while rejecting traversal/out-of-scope URIs", async () => {
  const listRes = await postMcp({ jsonrpc: "2.0", id: 20, method: "resources/list" });
  const listData = (await listRes.json()) as { result: { resources: Array<{ uri: string }> } };
  assert.ok(listData.result.resources.some((r) => r.uri === "https://rgoswami.me/llms.txt"));

  const readStatic = await postMcp({
    jsonrpc: "2.0",
    id: 21,
    method: "resources/read",
    params: { uri: "https://rgoswami.me/llms.txt" },
  });
  const staticData = (await readStatic.json()) as { result: { contents: Array<{ text: string }> } };
  assert.ok(staticData.result.contents[0]!.text.includes("# Rohit Goswami"));

  const readPost = await postMcp({
    jsonrpc: "2.0",
    id: 22,
    method: "resources/read",
    params: { uri: "https://rgoswami.me/posts/neb-rmsd-projection/index.md" },
  });
  const postData = (await readPost.json()) as { result: { contents: Array<{ text: string }> } };
  assert.ok(postData.result.contents[0]!.text.includes("Full markdown body."));

  const readBad = await postMcp({
    jsonrpc: "2.0",
    id: 23,
    method: "resources/read",
    params: { uri: "https://evil.example/secret" },
  });
  const badData = (await readBad.json()) as { error: { code: number } };
  assert.equal(badData.error.code, -32002);
});

test("returns standard JSON-RPC errors on malformed JSON and unknown methods", async () => {
  const badJson = await postMcp("{not json");
  assert.equal(badJson.status, 400);
  assert.equal((await badJson.json()).error.code, -32700);

  const unknown = await postMcp({ jsonrpc: "2.0", id: 30, method: "tools/delete_all" });
  assert.equal(unknown.status, 200);
  assert.equal((await unknown.json()).error.code, -32601);
});
