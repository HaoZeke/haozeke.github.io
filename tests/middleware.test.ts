// Content negotiation, Content-Signal, x-markdown-tokens, and FAIR Signposting HTTP Link headers.

import assert from "node:assert/strict";
import { test } from "node:test";
import { markdownCandidateFor, onRequest, prefersMarkdown } from "../functions/_middleware.ts";

test("prefersMarkdown honors RFC 9110 q-weights and explicit media ranges", () => {
  assert.equal(prefersMarkdown("text/markdown"), true);
  assert.equal(prefersMarkdown("text/markdown, text/html;q=0.9"), true);
  assert.equal(prefersMarkdown("text/markdown, */*;q=0.8"), true);
  assert.equal(prefersMarkdown("text/markdown, text/html"), true);
  assert.equal(prefersMarkdown("text/html, text/markdown"), false);
  assert.equal(prefersMarkdown("text/html, text/markdown;q=0.9"), false);
  assert.equal(prefersMarkdown("text/markdown;q=0, text/html;q=0.5"), false);
  assert.equal(prefersMarkdown("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"), false);
  assert.equal(prefersMarkdown("*/*"), false);
  assert.equal(prefersMarkdown(null), false);
});

test("markdownCandidateFor resolves home, article paths, and skips static assets", () => {
  assert.equal(markdownCandidateFor("/"), "/llms.txt");
  assert.equal(markdownCandidateFor("/index.html"), "/llms.txt");
  assert.equal(markdownCandidateFor("/posts/neb-rmsd-projection/"), "/posts/neb-rmsd-projection/index.md");
  assert.equal(markdownCandidateFor("/snippets/nix"), "/snippets/nix/index.md");
  assert.equal(markdownCandidateFor("/.well-known/search"), null);
  assert.equal(markdownCandidateFor("/css/main.css"), null);
  assert.equal(markdownCandidateFor("/index.json"), null);
});

test("serves Markdown with x-markdown-tokens, Content-Signal, agent frontmatter, and Vary: Accept", async () => {
  const sampleMd = '---\ntitle: "NEB Projection"\n---\n\n# NEB Projection\n\nBody text.\n';
  const assets: Record<string, string> = {
    "https://rgoswami.me/llms.txt": "# Rohit Goswami\n\n> Notes.\n",
    "https://rgoswami.me/posts/neb-rmsd-projection/index.md": sampleMd,
  };
  const env = {
    ASSETS: {
      fetch: async (req: Request) => {
        const body = assets[req.url];
        return body ? new Response(body, { status: 200 }) : new Response("not found", { status: 404 });
      },
    },
  };

  const articleRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "text/markdown, text/html;q=0.9" },
    }),
    env,
    next: async () => new Response("<html></html>", { headers: { "Content-Type": "text/html" } }),
  });

  assert.equal(articleRes.status, 200);
  assert.equal(articleRes.headers.get("Content-Type"), "text/markdown; charset=utf-8");
  assert.equal(articleRes.headers.get("Vary"), "Accept");
  assert.equal(articleRes.headers.get("Content-Signal"), "search=yes, ai-input=yes, ai-train=yes");
  assert.ok(Number(articleRes.headers.get("x-markdown-tokens")) > 0);
  const articleBody = await articleRes.text();
  assert.match(articleBody, /^agent:\n  instructions:/m);
  assert.match(articleBody, /endpoint: "https:\/\/rgoswami\.me\/\.well-known\/search\?q=\{query\}"/);
  assert.match(articleRes.headers.get("Link") || "", /rel="describedby"; type="application\/ld\+json"/);

  const homeRes = await onRequest({
    request: new Request("https://rgoswami.me/", { headers: { Accept: "text/markdown" } }),
    env,
    next: async () => new Response("<html></html>", { headers: { "Content-Type": "text/html" } }),
  });
  assert.equal(homeRes.status, 200);
  assert.equal(await homeRes.text(), "# Rohit Goswami\n\n> Notes.\n");
});

test("preserves CSP nonce and Cache-Control on HTML responses while adding Vary and FAIR Signposting", async () => {
  const htmlRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8" },
    }),
    env: {},
    next: async () =>
      new Response("<p>HTML</p>", {
        status: 200,
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Content-Security-Policy": "default-src 'self'; script-src 'nonce-abc123' 'self'",
          "Cache-Control": "private, no-store",
        },
      }),
  });

  assert.equal(htmlRes.status, 200);
  assert.equal(htmlRes.headers.get("Content-Security-Policy"), "default-src 'self'; script-src 'nonce-abc123' 'self'");
  assert.equal(htmlRes.headers.get("Cache-Control"), "private, no-store");
  assert.equal(htmlRes.headers.get("Vary"), "Accept");
  const link = htmlRes.headers.get("Link") || "";
  assert.ok(link.includes('<https://rgoswami.me/posts/neb-rmsd-projection/metadata.json>; rel="describedby"; type="application/ld+json"; profile="https://schema.org/"'));
  assert.ok(link.includes('<https://orcid.org/0000-0002-2393-8056>; rel="author"'));
  assert.ok(link.includes('<https://schema.org/BlogPosting>; rel="type"'));
});
