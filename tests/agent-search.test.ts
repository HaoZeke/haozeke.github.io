// Search for Agents endpoint tests: GET /.well-known/search?q={query}

import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { onRequest, resetSearchCache } from "../functions/.well-known/search.ts";

const FIXTURE = [
  {
    title: "Bridging Fortran and Python with f2py",
    link: "/posts/bridging-fortran-python/",
    section: "posts",
    isoDate: "2026-12-10",
    tags: ["fortran", "f2py", "python"],
    categories: ["programming"],
    snippet: "Practical notes on wrapping modern Fortran modules with NumPy f2py.",
    contents: "Modern Fortran interoperability and NumPy ABI details.",
  },
  {
    title: "Quick Nix Shell Snippet",
    link: "/snippets/nix-shell/",
    section: "snippets",
    isoDate: "2026-11-01",
    tags: ["nix"],
    categories: ["tools"],
    snippet: "Reproducible dev shells.",
    contents: "Use nix develop with flakes.",
  },
];

const env = {
  ASSETS: {
    fetch: async () => new Response(JSON.stringify(FIXTURE), { status: 200 }),
  },
};

beforeEach(() => {
  resetSearchCache();
});

test("returns 400 Markdown usage when q is missing", async () => {
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search"),
    env,
  });
  assert.equal(res.status, 400);
  assert.equal(res.headers.get("Content-Type"), "text/markdown; charset=utf-8");
  assert.equal(res.headers.get("Accept-Query"), "q");
  assert.match(await res.text(), /^# Search results/);
});

test("ranks matching articles and returns Markdown with Search for Agents headers", async () => {
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran+f2py&section=posts"),
    env,
  });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("Content-Type"), "text/markdown; charset=utf-8");
  assert.equal(res.headers.get("Accept-Query"), "q");
  assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(res.headers.get("Content-Signal"), "search=yes, ai-input=yes, ai-train=yes");
  assert.ok(Number(res.headers.get("x-markdown-tokens")) > 0);
  const body = await res.text();
  assert.match(body, /^# Search results for "fortran f2py"/);
  assert.ok(body.includes("[Bridging Fortran and Python with f2py](https://rgoswami.me/posts/bridging-fortran-python/)"));
  assert.ok(body.includes("<https://rgoswami.me/posts/bridging-fortran-python/index.md>"));
  assert.ok(!body.includes("Quick Nix Shell Snippet"));
});

test("rejects non-GET/HEAD methods with 405", async () => {
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=nix", { method: "POST" }),
    env,
  });
  assert.equal(res.status, 405);
  assert.equal(res.headers.get("Allow"), "GET, HEAD");
});
