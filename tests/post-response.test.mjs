import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import * as projection from "../functions/posts/neb-rmsd-projection.ts";
import * as diagnostics from "../functions/posts/neb-visualizations.ts";

const policy = readFileSync(new URL("../static/_headers", import.meta.url), "utf8")
  .match(/^  Content-Security-Policy: (.+)$/m)[1];

function asset(method) {
  return new Response(method === "HEAD" ? null : "<p>The band</p>", {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy": policy,
      "X-Content-Type-Options": "nosniff",
      "Cache-Control": "public, max-age=0, must-revalidate",
      ETag: '"v1"',
      "Last-Modified": "Sat, 26 Dec 2026 08:00:00 GMT",
    },
  });
}

for (const [name, route] of [
  ["neb-rmsd-projection", projection],
  ["neb-visualizations", diagnostics],
]) {
  const url = "https://rgoswami.me/posts/" + name + "/";
  test(name + " gives each response a fresh nonce, including HEAD", async () => {
    const used = new Set();
    for (const method of ["GET", "HEAD", "GET"]) {
      const request = new Request(url, { method });
      const env = { ASSETS: { fetch: async (r) => {
        assert.equal(r, request);
        return asset(method);
      } } };
      const respond = method === "HEAD" ? route.onRequestHead : route.onRequestGet;
      const result = await respond({ request, env });
      const headers = result.headers;
      const csp = headers.get("Content-Security-Policy");
      const token = csp.match(/script-src ('nonce-[a-zA-Z0-9+/]{24}' )/)[1];
      assert.equal(csp.replace(token, ""), policy);
      assert.ok(!used.has(token));
      used.add(token);
      assert.equal(headers.get("Cache-Control"), "private, no-store");
      assert.equal(headers.get("X-Content-Type-Options"), "nosniff");
      assert.ok(!headers.has("ETag"));
      assert.ok(!headers.has("Last-Modified"));
      assert.equal(await result.text(), method === "HEAD" ? "" : "<p>The band</p>");
    }
  });

  test(name + " leaves redirects, errors, non-HTML and other policies alone", async () => {
    const request = new Request(url);
    for (const original of [
      Response.redirect(url, 301),
      new Response("not found", { status: 404, headers: asset("GET").headers }),
      new Response(null, { status: 304, headers: asset("GET").headers }),
      new Response("test", { headers: { "Content-Security-Policy": policy } }),
      new Response("", { headers: { "Content-Type": "text/html" } }),
      ...["default-src 'none'", "script-src 'none'", "script-src 'self' 'nonce-abc'"]
        .map((v) => new Response("", {
          headers: { "Content-Type": "text/html", "Content-Security-Policy": v },
        })),
    ]) {
      const env = { ASSETS: { fetch: async () => original } };
      assert.equal(await route.onRequestGet({ request, env }), original);
    }
  });
}
