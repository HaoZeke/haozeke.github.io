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
  "ookcite-reading-copy.html",
];
// The site retired its copies of the theme partials, so the fixture
// takes every theme partial, and the site partials then replace their names.

function render(t) {
  const site = mkdtempSync(join(tmpdir(), "bib-page-"));
  t.after(() => rmSync(site, { recursive: true, force: true }));
  cpSync(fixture, site, { recursive: true });
  mkdirSync(join(site, "layouts", "partials"), { recursive: true });
  assert.equal(existsSync(themePartials), true, "missing theme partials");
  cpSync(themePartials, join(site, "layouts", "partials"), { recursive: true });
  for (const name of names) {
    cpSync(join(partials, name), join(site, "layouts", "partials", name));
  }
  const themeJs = new URL("../themes/hello-friend-ng-hz/assets/js/", import.meta.url).pathname;
  mkdirSync(join(site, "assets", "js"), { recursive: true });
  cpSync(themeJs, join(site, "assets", "js"), { recursive: true });
  const run = spawnSync("hugo", ["--source", site, "--destination", join(site, "out"), "--quiet"], { encoding: "utf8" });
  assert.equal(run.status, 0, run.stderr);
  render.token = readFileSync(join(site, "out", "posts", "token", "index.html"), "utf8");
  render.reading = readFileSync(join(site, "out", "posts", "reading", "index.html"), "utf8");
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

test("both routes link to the matching public version without a script", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  const html = render(t);
  for (const page of [html, render.token]) {
    const links = [...page.matchAll(/<a class="ook-read" href="https:\/\/read\.turtletech\.us\/read\/([a-f0-9]{16})" [^>]+>([^<]+)<\/a>/g)];
    assert.deepEqual(links.map(m => m.slice(1)), [
      ["1122334455667788", "Read"],
      ["11223344556677aa", "Read (accepted manuscript)"],
      ["11223344556677bb", "Read (preprint)"],
      ["11223344556677bb", "Read (preprint)"],
    ]);
    assert.equal((page.match(/class="ook-read"/g) || []).length, 4);
    for (const link of links) {
      assert.match(link[0], /title="Author copy"/);
      assert.match(link[0], /aria-label="Read[^"]*author copy, 10\./);
      assert.doesNotMatch(link[0], /Rohit Goswami|shared by/i);
    }
    const sources = [...page.matchAll(/<\/a> <small class="ook-source" aria-hidden="true">([^<]+)<\/small>/g)];
    assert.deepEqual(sources.map(m => m[1]), Array(4).fill("Author copy"));
    assert.doesNotMatch(page, /shared by|from Rohit Goswami's shelf/i);
    assert.doesNotMatch(page, /\/read\/\.\.\//);
  }
});

test("one DOI suffices, inconsistent records and unknown versions get no reading link", { skip: hugo.status !== 0 && "hugo is not installed" }, t => {
  render(t);
  const entries = render.reading.split(/<div id="ref-/).slice(1);
  assert.deepEqual(entries.filter(s => s.includes('class="ook-read"')).map(s => s.split('"')[0]), ["keyA", "other"]);
  assert.equal((render.reading.match(/\/read\/1122334455667788/g) || []).length, 2);
});
