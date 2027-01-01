// RFC 9110 content negotiation (Markdown, JSON-LD, BibTeX, CSL-JSON),
// Content-Signal, x-markdown-tokens, and complete FAIR Signposting HTTP Link headers.

import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import {
  markdownCandidateFor,
  negotiateMediaType,
  onRequest,
  prefersMarkdown,
  resetMiddlewareCache,
} from "../functions/_middleware.ts";

const SAMPLE_METADATA = {
  "@context": "https://schema.org",
  "@graph": [
    {
      "@type": ["BlogPosting", "ScholarlyArticle"],
      headline: "Orthogonal to what? I. Reading an NEB plot",
      url: "https://rgoswami.me/posts/neb-rmsd-projection/",
      description: "Progress and orthogonal deviation from RMSD to each end point.",
      datePublished: "2026-12-27T00:52:00Z",
      dateModified: "2026-12-27T00:52:51Z",
      inLanguage: "en-us",
      license: "https://creativecommons.org/licenses/by-nc-sa/4.0/",
      keywords: ["science", "eon", "neb", "python"],
      identifier: {
        "@type": "PropertyValue",
        propertyID: "https://registry.identifiers.org/registry/doi",
        value: "doi:10.59350/neb-example-1",
        url: "https://doi.org/10.59350/neb-example-1",
      },
      isPartOf: [
        { "@id": "https://rgoswami.me#website" },
        { "@type": "CreativeWorkSeries", name: "eOn", url: "https://rgoswami.me/series/eon/" },
      ],
      author: [
        {
          "@type": "Person",
          name: "Rohit Goswami",
          identifier: "https://orcid.org/0000-0002-2393-8056",
        },
      ],
    },
  ],
};

const SAMPLE_PDF_INDEX = {
  version: "7",
  entries: {
    "neb-rmsd-projection": {
      files: {
        light: "neb-rmsd-projection-light.pdf",
        dark: "neb-rmsd-projection-dark.pdf",
      },
    },
  },
};

function makeAssetsEnv() {
  const sampleMd = '---\ntitle: "NEB Projection"\n---\n\n# NEB Projection\n\nBody text.\n';
  const assets: Record<string, string> = {
    "https://rgoswami.me/llms.txt": "# Rohit Goswami\n\n> Notes.\n",
    "https://rgoswami.me/posts/neb-rmsd-projection/index.md": sampleMd,
    "https://rgoswami.me/posts/neb-rmsd-projection/metadata.json": JSON.stringify(SAMPLE_METADATA),
    "https://rgoswami.me/pdf/index.json": JSON.stringify(SAMPLE_PDF_INDEX),
  };
  return {
    ASSETS: {
      fetch: async (req: Request) => {
        const body = assets[req.url];
        return body ? new Response(body, { status: 200 }) : new Response("not found", { status: 404 });
      },
    },
  };
}

beforeEach(() => {
  resetMiddlewareCache();
});

test("prefersMarkdown and negotiateMediaType honor RFC 9110 q-weights and explicit media ranges", () => {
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

  assert.equal(negotiateMediaType("application/ld+json"), "application/ld+json");
  assert.equal(negotiateMediaType("application/x-bibtex"), "application/x-bibtex");
  assert.equal(
    negotiateMediaType("application/vnd.citationstyles.csl+json, text/html;q=0.5"),
    "application/vnd.citationstyles.csl+json",
  );
  assert.equal(negotiateMediaType("text/html;q=0.9, application/x-bibtex;q=0.8"), "text/html");
  assert.equal(negotiateMediaType("application/x-bibtex;q=0.9, text/markdown;q=0.5"), "application/x-bibtex");
  assert.equal(
    negotiateMediaType("application/x-research-info-systems, text/html;q=0.5"),
    "application/x-research-info-systems",
  );
  assert.equal(
    negotiateMediaType("application/linkset+json, text/html;q=0.5"),
    "application/linkset+json",
  );
});

test("markdownCandidateFor resolves home, article paths, and skips static and API paths", () => {
  assert.equal(markdownCandidateFor("/"), "/llms.txt");
  assert.equal(markdownCandidateFor("/index.html"), "/llms.txt");
  assert.equal(markdownCandidateFor("/posts/neb-rmsd-projection/"), "/posts/neb-rmsd-projection/index.md");
  assert.equal(markdownCandidateFor("/snippets/nix"), "/snippets/nix/index.md");
  assert.equal(markdownCandidateFor("/.well-known/search"), null);
  assert.equal(markdownCandidateFor("/mcp"), null);
  assert.equal(markdownCandidateFor("/css/main.css"), null);
  assert.equal(markdownCandidateFor("/index.json"), null);
});

test("serves Markdown with x-markdown-tokens, Content-Signal, agent frontmatter, and complete Signposting", async () => {
  const env = makeAssetsEnv();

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

  const link = articleRes.headers.get("Link") || "";
  assert.ok(link.includes('rel="describedby"; type="application/ld+json"'));
  assert.ok(link.includes('<https://schema.org/ScholarlyArticle>; rel="type"'));
  assert.ok(link.includes('<https://creativecommons.org/licenses/by-nc-sa/4.0/>; rel="license"'));
  assert.ok(link.includes('<https://rgoswami.me/posts/neb-rmsd-projection/index.md>; rel="item"; type="text/markdown"'));
  assert.ok(link.includes('<https://rgoswami.me/pdf/neb-rmsd-projection-light.pdf>; rel="item"; type="application/pdf"'));
  assert.ok(link.includes('<https://doi.org/10.59350/neb-example-1>; rel="cite-as"'));

  const homeRes = await onRequest({
    request: new Request("https://rgoswami.me/", { headers: { Accept: "text/markdown" } }),
    env,
    next: async () => new Response("<html></html>", { headers: { "Content-Type": "text/html" } }),
  });
  assert.equal(homeRes.status, 200);
  assert.equal(await homeRes.text(), "# Rohit Goswami\n\n> Notes.\n");
});

test("both BibTeX media types return one citation and keep the preferred response type", async () => {
  const env = makeAssetsEnv();
  const request = (accept: string, method = "GET") => onRequest({
    request: new Request(SAMPLE_METADATA["@graph"][0].url, { method, headers: { Accept: accept } }),
    env,
    next: async () => new Response("<html></html>", { headers: { "Content-Type": "text/html" } }),
  });

  const text = await request("text/html;q=0.6, text/x-bibtex");
  const application = await request("text/x-bibtex;q=0.8, application/x-bibtex;q=0.9");
  assert.equal(text.headers.get("Content-Type"), "text/x-bibtex; charset=utf-8");
  assert.equal(text.headers.get("Vary"), "Accept");
  assert.equal(application.headers.get("Content-Type"), "application/x-bibtex; charset=utf-8");
  const citation = await text.text();
  assert.match(citation, /^@article\{/);
  assert.equal(citation, await application.text());

  const head = await request("text/x-bibtex", "HEAD");
  assert.equal(head.headers.get("Content-Type"), text.headers.get("Content-Type"));
  assert.equal(head.body, null);
  const html = await request("text/x-bibtex;q=0, text/html");
  assert.equal(html.headers.get("Content-Type"), "text/html");
});

test("negotiates application/ld+json, application/x-bibtex, and CSL-JSON on article routes", async () => {
  const env = makeAssetsEnv();
  const nextHtml = async () => new Response("<html></html>", { headers: { "Content-Type": "text/html" } });

  const ldRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "application/ld+json" },
    }),
    env,
    next: nextHtml,
  });
  assert.equal(ldRes.status, 200);
  assert.equal(ldRes.headers.get("Content-Type"), "application/ld+json; charset=utf-8");
  assert.equal(ldRes.headers.get("Vary"), "Accept");
  const ldJson = (await ldRes.json()) as { "@context": string };
  assert.equal(ldJson["@context"], "https://schema.org");

  const bibRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "application/x-bibtex" },
    }),
    env,
    next: nextHtml,
  });
  assert.equal(bibRes.status, 200);
  assert.equal(bibRes.headers.get("Content-Type"), "application/x-bibtex; charset=utf-8");
  const bibText = await bibRes.text();
  assert.match(bibText, /^@article\{goswami2026_neb_rmsd_projection,/);
  assert.ok(bibText.includes("author = {Goswami, Rohit}"));
  assert.ok(bibText.includes("doi = {10.59350/neb-example-1}"));
  assert.ok(bibText.includes("month = dec"));

  const cslRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "application/vnd.citationstyles.csl+json" },
    }),
    env,
    next: nextHtml,
  });
  assert.equal(cslRes.status, 200);
  assert.equal(cslRes.headers.get("Content-Type"), "application/vnd.citationstyles.csl+json; charset=utf-8");
  const csl = (await cslRes.json()) as {
    type: string;
    title: string;
    DOI: string;
    author: Array<{ family: string; given: string }>;
    issued: { "date-parts": number[][] };
  };
  assert.equal(csl.type, "article");
  assert.equal(csl.title, "Orthogonal to what? I. Reading an NEB plot");
  assert.equal(csl.DOI, "10.59350/neb-example-1");
  assert.deepEqual(csl.author[0], { family: "Goswami", given: "Rohit" });
  assert.deepEqual(csl.issued["date-parts"][0], [2026, 12, 27]);

  const risRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "application/x-research-info-systems" },
    }),
    env,
    next: nextHtml,
  });
  assert.equal(risRes.status, 200);
  assert.equal(risRes.headers.get("Content-Type"), "application/x-research-info-systems; charset=utf-8");
  const risText = await risRes.text();
  assert.match(risText, /^TY  - JOUR/m);
  assert.ok(risText.includes("AU  - Goswami, Rohit"));
  assert.ok(risText.includes("DO  - 10.59350/neb-example-1"));
  assert.match(risText, /^ER  -$/m);

  const linksetRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "application/linkset+json" },
    }),
    env,
    next: nextHtml,
  });
  assert.equal(linksetRes.status, 200);
  assert.equal(linksetRes.headers.get("Content-Type"), "application/linkset+json; charset=utf-8");
  const linkset = (await linksetRes.json()) as {
    linkset: Array<{ anchor: string; describedby: Array<{ href: string; type: string }>; "cite-as"?: Array<{ href: string }> }>;
  };
  assert.equal(linkset.linkset[0]?.anchor, "https://rgoswami.me/posts/neb-rmsd-projection/");
  assert.ok(linkset.linkset[0]?.describedby.some((d) => d.type === "application/x-bibtex"));
  assert.ok(linkset.linkset[0]?.describedby.some((d) => d.type === "application/x-research-info-systems"));
  assert.equal(linkset.linkset[0]?.["cite-as"]?.[0]?.href, "https://doi.org/10.59350/neb-example-1");
});

test("turns HTML soft-404 on unknown /.well-known/* into HTTP 404", async () => {
  const res = await onRequest({
    request: new Request("https://rgoswami.me/.well-known/does-not-exist"),
    env: makeAssetsEnv(),
    next: async () => new Response("<html>404</html>", { status: 200, headers: { "Content-Type": "text/html" } }),
  });
  assert.equal(res.status, 404);
  assert.equal(res.headers.get("Content-Type"), "text/plain; charset=utf-8");
});

test("preserves CSP nonce and Cache-Control on HTML responses while adding Vary and FAIR Signposting", async () => {
  const htmlRes = await onRequest({
    request: new Request("https://rgoswami.me/posts/neb-rmsd-projection/", {
      headers: { Accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8" },
    }),
    env: makeAssetsEnv(),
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
  assert.ok(link.includes('<https://rgoswami.me/posts/neb-rmsd-projection/citation.bib>; rel="describedby"; type="application/x-bibtex"'));
  assert.ok(link.includes('<https://rgoswami.me/posts/neb-rmsd-projection/citation.ris>; rel="describedby"; type="application/x-research-info-systems"'));
  assert.ok(link.includes('<https://rgoswami.me/posts/neb-rmsd-projection/linkset.json>; rel="linkset"; type="application/linkset+json"'));
  assert.ok(link.includes('<https://orcid.org/0000-0002-2393-8056>; rel="author"'));
  assert.ok(link.includes('<https://schema.org/BlogPosting>; rel="type"'));
  assert.ok(link.includes('<https://schema.org/ScholarlyArticle>; rel="type"'));
  assert.ok(link.includes('<https://creativecommons.org/licenses/by-nc-sa/4.0/>; rel="license"'));
  assert.ok(link.includes('<https://rgoswami.me/posts/neb-rmsd-projection/index.md>; rel="item"; type="text/markdown"'));
  assert.ok(link.includes('<https://rgoswami.me/pdf/neb-rmsd-projection-light.pdf>; rel="item"; type="application/pdf"'));
  assert.ok(link.includes('<https://doi.org/10.59350/neb-example-1>; rel="cite-as"'));
});
