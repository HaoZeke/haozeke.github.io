// Tests for context-budgeted archive splitting (corpus-recent.txt, corpus-part-NN.txt,
// corpus-index.json) and static FAIR Signposting Level 2 artifact materialization.

import assert from "node:assert/strict";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { onRequest as onCspReport } from "../functions/api/csp-report.ts";
import {
  buildBudgetedArchives,
  estimateTokens,
  parseMarkdownArticle,
  processBuiltSite,
  updateArchiveIndex,
} from "../scripts/split-markdown-archive.ts";

test("splits articles cleanly on article boundaries and builds corpus-recent.txt + corpus-index.json", () => {
  const indexDoc = "# Rohit Goswami\n\n> Technical essays.\n\n## Navigation\n\n- [Home](https://rgoswami.me/)\n";
  const a1 = parseMarkdownArticle(
    "posts/newer/index.md",
    `---\ntitle: "Newer Post"\ndate: "2026-12-20"\nurl: "https://rgoswami.me/posts/newer/"\n---\n\n# Newer Post\n\n${"alpha ".repeat(120)}\n`,
  );
  const a2 = parseMarkdownArticle(
    "posts/older/index.md",
    `---\ntitle: "Older Post"\ndate: "2025-06-10"\nurl: "https://rgoswami.me/posts/older/"\n---\n\n# Older Post\n\n${"beta ".repeat(120)}\n`,
  );
  const a3 = parseMarkdownArticle(
    "snippets/tip/index.md",
    `---\ntitle: "Quick Tip"\ndate: "2026-03-01"\nurl: "https://rgoswami.me/snippets/tip/"\n---\n\n# Quick Tip\n\n${"gamma ".repeat(120)}\n`,
  );
  const sorted = [a1, a3, a2];
  const full = `${indexDoc}\n${sorted.map((a) => a.text).join("\n")}`;

  const built = buildBudgetedArchives(indexDoc, full, sorted, { recentCount: 2, maxTokens: 300 });
  assert.equal(built.manifest.totalArticles, 3);
  assert.ok(built.parts.length >= 2, `expected multiple parts under 300-token budget, got ${built.parts.length}`);
  assert.ok(built.recentText.includes("# Newer Post"));
  assert.ok(!built.recentText.includes("# Older Post"));

  // Every article appears in exactly one part without mid-article truncation.
  const allPartText = built.parts.map((p) => p.text).join("\n");
  assert.ok(allPartText.includes("# Newer Post"));
  assert.ok(allPartText.includes("# Quick Tip"));
  assert.ok(allPartText.includes("# Older Post"));

  // Updating llms.txt is idempotent.
  const once = updateArchiveIndex(indexDoc, built.manifest);
  const twice = updateArchiveIndex(once, built.manifest);
  assert.equal(once, twice);
  assert.ok(once.includes("## Context-Budgeted Archives"));
  assert.ok(once.includes("https://rgoswami.me/corpus-index.json"));
  assert.ok(once.includes("https://rgoswami.me/corpus-recent.txt"));
  assert.ok(once.includes("https://rgoswami.me/corpus-part-01.txt"));
});

test("processBuiltSite writes context-budgeted archives and FAIR Signposting artifacts on disk", () => {
  const dir = mkdtempSync(join(tmpdir(), "rgoswami-split-"));
  try {
    mkdirSync(join(dir, "posts", "demo"), { recursive: true });
    mkdirSync(join(dir, "pdf"), { recursive: true });
    writeFileSync(
      join(dir, "llms.txt"),
      "# Rohit Goswami\n\n> Notes.\n\n## Navigation\n\n- [Home](https://rgoswami.me/)\n",
    );
    writeFileSync(
      join(dir, "llms-full.txt"),
      "# Rohit Goswami\n\n# Demo\n\nHello world.\n",
    );
    writeFileSync(
      join(dir, "posts", "demo", "index.md"),
      '---\ntitle: "Demo Post"\ndate: "2026-12-27"\nurl: "https://rgoswami.me/posts/demo/"\n---\n\n# Demo Post\n\nBody.\n',
    );
    writeFileSync(
      join(dir, "posts", "demo", "metadata.json"),
      JSON.stringify({
        "@context": "https://schema.org",
        "@graph": [
          {
            "@type": ["BlogPosting", "ScholarlyArticle"],
            headline: "Demo Post",
            url: "https://rgoswami.me/posts/demo/",
            datePublished: "2026-12-27T00:00:00Z",
            license: "https://creativecommons.org/licenses/by-nc-sa/4.0/",
            author: [
              {
                "@type": "Person",
                name: "Rohit Goswami",
                identifier: "https://orcid.org/0000-0002-2393-8056",
              },
            ],
          },
        ],
      }),
    );
    writeFileSync(
      join(dir, "pdf", "index.json"),
      JSON.stringify({ entries: { demo: { files: { light: "demo-light.pdf" } } } }),
    );

    const summary = processBuiltSite(dir);
    assert.deepEqual(summary, { articles: 1, parts: 1, scholarly: 1 });

    const manifest = JSON.parse(readFileSync(join(dir, "corpus-index.json"), "utf8")) as {
      totalArticles: number;
      parts: Array<{ path: string; estimatedTokens: number }>;
    };
    assert.equal(manifest.totalArticles, 1);
    assert.equal(manifest.parts[0]?.path, "/corpus-part-01.txt");
    assert.equal(
      manifest.parts[0]?.estimatedTokens,
      estimateTokens(readFileSync(join(dir, "corpus-part-01.txt"), "utf8")),
    );

    const bib = readFileSync(join(dir, "posts", "demo", "citation.bib"), "utf8");
    assert.match(bib, /^@article\{goswami2026_demo,/);
    const ris = readFileSync(join(dir, "posts", "demo", "citation.ris"), "utf8");
    assert.match(ris, /^TY  - JOUR/m);
    const linkset = JSON.parse(readFileSync(join(dir, "posts", "demo", "linkset.json"), "utf8")) as {
      linkset: Array<{ anchor: string; item: Array<{ href: string; type: string }> }>;
    };
    assert.equal(linkset.linkset[0]?.anchor, "https://rgoswami.me/posts/demo/");
    assert.ok(linkset.linkset[0]?.item.some((item) => item.href === "https://rgoswami.me/pdf/demo-light.pdf"));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("catalogue and article downloads revalidate before serving cached bytes", () => {
  const rules = readFileSync(new URL("../static/_headers", import.meta.url), "utf8").split(/\r?\n\r?\n/);
  const paths = ["/llms.txt", "/llms-full.txt", "/corpus-index.json", "/corpus-part-*.txt", "/corpus-recent.txt"];
  for (const path of paths) {
    const matches = rules.filter((rule) => rule.startsWith(path + "\n"));
    assert.equal(matches.length, 1, path);
    const fields = matches[0]!.split(/\r?\n/).map((line) => line.trim().toLowerCase());
    const cache = fields.filter((line) => line.startsWith("cache-control:"));
    assert.equal(cache.length, 1, path);
    assert.ok(fields.indexOf("! cache-control") > 0, path);
    assert.ok(fields.indexOf("! cache-control") < fields.indexOf(cache[0]!), path);
    const directives = cache[0]!.slice("cache-control:".length).split(",").map((value) => value.trim());
    assert.ok(directives.includes("max-age=0") && directives.includes("must-revalidate"), path);
    assert.ok(!directives.some((value) => value === "immutable" || value.startsWith("stale-")), path);
  }
});

test("section downloads use the published categories and keep each article intact", () => {
  const dir = mkdtempSync(join(tmpdir(), "rgoswami-sections-"));
  try {
    const archiveName = (section: string) => "llms-" + section + ".txt";
    const fullRule = "/" + archiveName("full") + "\n  Content-Type: text/markdown\n  Cache-Control: public";
    const otherRule = "/robots.txt\n  Content-Type: text/plain";
    writeFileSync(join(dir, "_headers"), [fullRule, otherRule].join("\n\n") + "\n");
    const entries = [
      { path: "posts/group", date: "2026-03-19", categories: ["notes", "Research"], body: "H₂O on ice" },
      { path: "snippets/tip", date: "2026-03-20", categories: ["research"], body: "Fit by RMSD" },
      { path: "posts/note", date: "2026-03-21", categories: ["researchers"], body: "Research notes" },
      { path: "snippets/edit", date: "2026-03-18", categories: null, body: "An editor setting" },
    ];
    const articles = entries.map(({ path, date, body }) => {
      const article = `---\ndate: "${date}"\n---\n\n# ${path}\n\n${body}\n`;
      mkdirSync(join(dir, path), { recursive: true });
      writeFileSync(join(dir, path, "index.md"), article);
      return article;
    });
    writeFileSync(join(dir, "llms.txt"), "# Site\n\n## Links\n");
    writeFileSync(join(dir, "llms-full.txt"), articles.join("\n"));
    const rows = entries.map(({ path, categories }) => ({ link: "/" + path + "/", categories }));
    writeFileSync(join(dir, "index.json"), JSON.stringify([...rows, rows[0]]));

    processBuiltSite(dir);
    const read = (name: string) => readFileSync(join(dir, name), "utf8");
    const index = read("llms.txt");
    const headers = read("_headers");
    assert.ok(headers.includes(otherRule + "\n\n"));
    const raw = read("corpus-index.json");
    const manifest = JSON.parse(raw) as {
      files: Array<{ path: string; bytes: number; estimatedTokens: number; articleCount?: number }>;
    };
    for (const [key, wanted] of Object.entries({ posts: [2, 0], snippets: [1, 3], research: [1, 0] })) {
      const name = archiveName(key);
      const archive = read(name);
      assert.equal(headers.split(fullRule.replace(archiveName("full"), name)).length, 2);
      const entry = manifest.files.find((file) => file.path === "/" + name);
      assert.ok(entry);
      assert.equal(entry.articleCount, wanted.length);
      assert.equal(entry.bytes, Buffer.byteLength(archive));
      assert.equal(entry.estimatedTokens, estimateTokens(archive));
      assert.equal(index.split("/" + name + ")").length, 2);
      assert.ok(archive.endsWith(wanted.map((i) => articles[i]).join("\n")));
      for (const [i, article] of articles.entries()) {
        assert.equal(archive.split(article).length - 1, Number(wanted.includes(i)));
      }
    }
    processBuiltSite(dir);
    assert.equal(read("llms.txt"), index);
    assert.equal(read("corpus-index.json"), raw);
    assert.equal(read("_headers"), headers);
    writeFileSync(join(dir, "index.json"), "[]");
    processBuiltSite(dir);
    assert.doesNotMatch(read(archiveName("research")), /H₂O|Fit by RMSD/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("CSP reporting endpoint accepts POST/OPTIONS with 204 and rejects GET with 405", async () => {
  const postRes = await onCspReport({
    request: new Request("https://rgoswami.me/api/csp-report", {
      method: "POST",
      headers: { "Content-Type": "application/reports+json" },
      body: JSON.stringify([{ type: "csp-violation", body: { blockedURL: "inline" } }]),
    }),
  });
  assert.equal(postRes.status, 204);

  const optRes = await onCspReport({
    request: new Request("https://rgoswami.me/api/csp-report", { method: "OPTIONS" }),
  });
  assert.equal(optRes.status, 204);

  const getRes = await onCspReport({
    request: new Request("https://rgoswami.me/api/csp-report", { method: "GET" }),
  });
  assert.equal(getRes.status, 405);
  assert.equal(getRes.headers.get("Allow"), "POST, OPTIONS");
});
