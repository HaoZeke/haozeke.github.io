// The style sheets and scripts that the pages load have a checksum of their content in their names. So each of them
// stays the same for good, and _headers tells browsers never to ask for it again.

import assert from "node:assert/strict";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";
import { headerAt, readRules } from "../themes/hello-friend-ng-hz/scripts/lib/check-site/headers.ts";

const SITE = new URL("../public/", import.meta.url);
const HEADERS = new URL("../static/_headers", import.meta.url);

/** Files that are named by their content, for example "reader.min.1f0a….css". */
const NAMED_BY_CONTENT = /[.-][0-9a-f]{32,}\.(?:css|m?js)$/;

const cacheRuleOf = (path: string): string =>
  headerAt(`/${path}`, "cache-control", readRules(readFileSync(HEADERS, "utf8")));

test("browsers keep the style sheets and scripts that are named by their content", {
  skip: !existsSync(SITE) && "The site has not been built",
}, () => {
  const files = readdirSync(SITE, { recursive: true, encoding: "utf8" }).filter((path) => NAMED_BY_CONTENT.test(path));
  assert.ok(files.some((path) => path.endsWith(".css")) && files.some((path) => path.endsWith(".js")));
  const askedFor = files.filter((path) => !/\bimmutable\b/.test(cacheRuleOf(path)));
  assert.deepEqual(askedFor.map((path) => `${path}: ${cacheRuleOf(path)}`), []);
});

test("browsers ask again for the files that keep their names", () => {
  for (const path of ["sw.js", "css/formulas.css", "posts/back-to-bash/index.html"]) {
    assert.doesNotMatch(cacheRuleOf(path), /\bimmutable\b/, path);
  }
});
