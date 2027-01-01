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
    year: "2026",
    tags: ["fortran", "f2py", "python"],
    categories: ["programming"],
    series: ["Bridging Fortran and Python"],
    snippet: "Practical notes on wrapping modern Fortran modules with NumPy f2py.",
    headings: "ISO C Binding Allocatable Arrays Meson",
    excerpt: "Modern Fortran interoperability and NumPy ABI details.",
    pdf: "/pdf/bridging-fortran-python-light.pdf",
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
    headings: "Flakes Direnv",
    excerpt: "Use nix develop with flakes.",
  },
  {
    title: "Fortran Array Layouts in NumPy",
    link: "/posts/fortran-array-layouts/",
    section: "posts",
    isoDate: "2026-10-15",
    year: "2026",
    tags: ["fortran", "python"],
    categories: ["programming"],
    series: ["Bridging Fortran and Python"],
    snippet: "Column-major vs row-major array strides in Fortran and Python.",
    headings: "Strides Contiguity Views",
    excerpt: "Fortran arrays and f2py memory ordering.",
  },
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
    excerpt: "Nudged elastic band reaction coordinates and RMSD geometry.",
    doi: "10.59350/example-neb",
    pdf: "/pdf/neb-rmsd-projection-light.pdf",
  },
  {
    title: "Compiling Fortran Extensions on Linux",
    link: "/posts/compiling-fortran-extensions/",
    section: "posts",
    isoDate: "2024-09-20",
    year: "2024",
    tags: ["fortran", "compilers"],
    categories: ["programming"],
    series: [],
    snippet: "Meson builds for modern Fortran extensions.",
    headings: "Meson Ninja Gfortran",
    excerpt: "Building Fortran shared objects with Meson and gfortran.",
  },
];

const env = {
  ASSETS: {
    fetch: async (req: Request) => {
      if (new URL(req.url).pathname === "/search-index.json") {
        return new Response(JSON.stringify(FIXTURE), { status: 200 });
      }
      return new Response("not found", { status: 404 });
    },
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

test("ranks matching articles with BM25 and emits Search for Agents + No-Vary-Search headers", async () => {
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran+f2py&section=posts"),
    env,
  });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("Content-Type"), "text/markdown; charset=utf-8");
  assert.equal(res.headers.get("Accept-Query"), "q");
  assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(res.headers.get("Content-Signal"), "search=yes, ai-input=yes, ai-train=yes");
  assert.match(res.headers.get("No-Vary-Search") || "", /"tag"/);
  assert.match(res.headers.get("No-Vary-Search") || "", /"series"/);
  assert.match(res.headers.get("No-Vary-Search") || "", /"year"/);
  assert.ok(Number(res.headers.get("x-markdown-tokens")) > 0);
  const body = await res.text();
  assert.match(body, /^# Search results for "fortran f2py"/);
  const firstIdx = body.indexOf("Bridging Fortran and Python with f2py");
  const secondIdx = body.indexOf("Fortran Array Layouts in NumPy");
  assert.ok(firstIdx > 0 && secondIdx > firstIdx, "BM25 should rank title+tag f2py match first");
  assert.ok(body.includes("<https://rgoswami.me/posts/bridging-fortran-python/index.md>"));
  assert.ok(!body.includes("Quick Nix Shell Snippet"));
});

test("filters by tag, category, series, and year", async () => {
  const bySeries = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=rmsd&series=eon"),
    env,
  });
  const seriesBody = await bySeries.text();
  assert.match(seriesBody, /Found 1 matching page/);
  assert.ok(seriesBody.includes("Orthogonal to what?"));
  assert.ok(seriesBody.includes("https://doi.org/10.59350/example-neb"));

  const byYear = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran&year=2024"),
    env,
  });
  const yearBody = await byYear.text();
  assert.match(yearBody, /Found 1 matching page/);
  assert.ok(yearBody.includes("Compiling Fortran Extensions on Linux"));

  const byTagAndCat = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=python&tag=neb&category=notes"),
    env,
  });
  assert.match(await byTagAndCat.text(), /Orthogonal to what\?/);
});

test("supports format=json and falls back to /index.json when /search-index.json is absent", async () => {
  const fallbackEnv = {
    ASSETS: {
      fetch: async (req: Request) => {
        if (new URL(req.url).pathname === "/index.json") {
          return new Response(JSON.stringify(FIXTURE), { status: 200 });
        }
        return new Response("not found", { status: 404 });
      },
    },
  };
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran&format=json&limit=2"),
    env: fallbackEnv,
  });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("Content-Type"), "application/json; charset=utf-8");
  const data = (await res.json()) as { total: number; shown: number; results: Array<{ title: string; score: number }> };
  assert.equal(data.total, 3);
  assert.equal(data.shown, 2);
  assert.ok(data.results[0]!.score > 0);
});

test("defaults limit to 10 when limit query parameter is omitted or empty", async () => {
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran"),
    env,
  });
  assert.equal(res.status, 200);
  const body = await res.text();
  assert.match(body, /Found 3 matching pages on rgoswami\.me \(showing 3\)\./);

  const emptyLimit = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran&limit="),
    env,
  });
  assert.match(await emptyLimit.text(), /showing 3/);

  const explicitTwo = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=fortran&limit=2"),
    env,
  });
  assert.match(await explicitTwo.text(), /showing 2/);
});

test("handles OPTIONS CORS preflight and rejects non-GET/HEAD/OPTIONS methods with 405", async () => {
  const optRes = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=nix", { method: "OPTIONS" }),
    env,
  });
  assert.equal(optRes.status, 204);
  assert.equal(optRes.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(optRes.headers.get("Allow"), "GET, HEAD, OPTIONS");

  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/search?q=nix", { method: "POST" }),
    env,
  });
  assert.equal(res.status, 405);
  assert.equal(res.headers.get("Allow"), "GET, HEAD, OPTIONS");
});
