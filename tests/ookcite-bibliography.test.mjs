import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// Renders tests/fixtures/ookcite-bibliography with the real bibliography
// partial and the partials it calls. A page that cites four entries must get
// a button for each entry the two bibliography files can answer, with the
// first file winning, the doi as a fallback, and no file or annote field.
const hugo = spawnSync("hugo", ["version"]);
const fixture = new URL("./fixtures/ookcite-bibliography/", import.meta.url).pathname;
const partials = new URL("../layouts/partials/", import.meta.url).pathname;
const themePartials = new URL("../themes/hello-friend-ng-hz/layouts/partials/", import.meta.url).pathname;
const names = [
  "ookcite-bibliography.html",
  "ookcite-bib-index.html",
  "ookcite-bib-omit.html",
];
// The site retired its copies of these theme partials, so the fixture
// takes them from the theme, along with the partials the token calls.
// On the current theme, ookcite-copy.html also calls pagefind-enabled.html.
const themeNames = [
  "ookcite-copy.html",
  "ookcite-token.html",
  "ookcite-config.html",
  "integration-enabled.html",
  "pagefind-enabled.html",
];

function render(t) {
  const site = mkdtempSync(join(tmpdir(), "bib-page-"));
  t.after(() => rmSync(site, { recursive: true, force: true }));
  cpSync(fixture, site, { recursive: true });
  mkdirSync(join(site, "layouts", "partials"), { recursive: true });
  for (const name of names) {
    cpSync(join(partials, name), join(site, "layouts", "partials", name));
  }
  for (const name of themeNames) {
    const src = join(themePartials, name);
    assert.equal(existsSync(src), true, `missing theme partial ${name}`);
    cpSync(src, join(site, "layouts", "partials", name));
  }
  const themeJs = new URL("../themes/hello-friend-ng-hz/assets/js/", import.meta.url).pathname;
  mkdirSync(join(site, "assets", "js"), { recursive: true });
  cpSync(themeJs, join(site, "assets", "js"), { recursive: true });
  const run = spawnSync("hugo", ["--source", site, "--destination", join(site, "out"), "--quiet"], { encoding: "utf8" });
  assert.equal(run.status, 0, run.stderr);
  render.token = readFileSync(join(site, "out", "posts", "token", "index.html"), "utf8");
  return readFileSync(join(site, "out", "posts", "p", "index.html"), "utf8");
}

const textareas = html => [...html.matchAll(/<textarea id="([^"]+)"[^>]*>([^<]*)<\/textarea>/g)].map(m => ({ id: m[1], text: m[2] }));

test("each cited entry gets the BibTeX of the first file that has it", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  const html = render(t);
  const found = Object.fromEntries(textareas(html).map(x => [x.id, x.text]));
  assert.deepEqual(Object.keys(found).sort(), [
    "bib-ref-KeyCase",
    "bib-ref-dupe",
    "bib-ref-keyA",
    "bib-ref-nokey",
    "bib-ref-nomatch",
    "bib-ref-realtrap",
  ]);
  assert.match(found["bib-ref-keyA"], /KEEP_A_TITLE/);
  assert.match(found["bib-ref-dupe"], /KEEP_DUPE_FIRST/);
  assert.match(found["bib-ref-nokey"], /KEEP_DOI_FIRST/);
  assert.match(found["bib-ref-KeyCase"], /KEEP_CASE/);
  assert.match(found["bib-ref-realtrap"], /RIGHT_FROM_DOI_FIELD/);
  assert.match(found["bib-ref-nomatch"], /RIGHT_FROM_DOI_FIELD/);
  assert.doesNotMatch(html, /LOSES_/);
  assert.doesNotMatch(html, /LOSE_CASE/);
  assert.doesNotMatch(html, /WRONG_FROM_ANNOTE/);
  assert.doesNotMatch(html, /WRONG_FROM_FILE/);
});

test("an entry that no file answers gets no button, and the page keeps its markup", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  const html = render(t);
  assert.equal((html.match(/class="ook-copy/g) || []).length, 6);
  assert.match(html, /<div id="ref-nowhere" class="csl-entry">/);
  assert.match(html, /<div id="ref-keycase" class="csl-entry">/);
  assert.match(html, /<div id="ref-nofile" class="csl-entry">/);
  assert.equal((html.match(/<div id="ref-/g) || []).length, 9);
});

test("a published entry leaves out its file, annote and annotation fields", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  const html = render(t);
  assert.doesNotMatch(html, /SECRET_/);
  assert.doesNotMatch(html, /\bfile\s*=/);
  assert.doesNotMatch(html, /\bannote\s*=/);
});

test("a page whose bibliography buttons are added later loads the Copy BibTeX script once", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  const html = render(t);
  assert.equal((html.match(/class="ook-copy/g) || []).length, 6);
  assert.equal((html.match(/ookcite-embed\./g) || []).length, 1);
});

test("a page that already has an OokCite token leaves the Copy BibTeX script to the theme", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  render(t);
  assert.equal((render.token.match(/class="ook-copy/g) || []).length, 6);
  assert.equal((render.token.match(/ookcite-embed\./g) || []).length, 0);
});
