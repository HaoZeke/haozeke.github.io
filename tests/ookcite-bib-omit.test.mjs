import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { cpSync, mkdtempSync, readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// Renders tests/fixtures/ookcite-bib-omit with the real partial, then checks
// what is left of each entry. Hugo is the only way to run the partial.
const hugo = spawnSync("hugo", ["version"]);
const fixture = new URL("./fixtures/ookcite-bib-omit/", import.meta.url).pathname;
const partial = new URL("../layouts/partials/ookcite-bib-omit.html", import.meta.url).pathname;

function render() {
  const site = mkdtempSync(join(tmpdir(), "bib-omit-"));
  cpSync(fixture, site, { recursive: true });
  mkdirSync(join(site, "layouts", "partials"), { recursive: true });
  cpSync(partial, join(site, "layouts", "partials", "ookcite-bib-omit.html"));
  const source = readFileSync(join(site, "fixture.bib"), "utf8");
  writeFileSync(join(site, "fixture-crlf.bib"), source.replaceAll("\n", "\r\n"));
  const run = spawnSync("hugo", ["--source", site, "--destination", join(site, "out"), "--quiet"], { encoding: "utf8" });
  assert.equal(run.status, 0, run.stderr);
  const html = readFileSync(join(site, "out", "index.html"), "utf8");
  const files = {};
  for (const chunk of html.split("@@FILE ").slice(1)) {
    const name = chunk.slice(0, chunk.indexOf("@@"));
    const entries = {};
    for (const text of chunk.split("@@ENTRY@@\n").slice(1)) {
      const body = text.replace(/\r?\n$/, "");
      entries[/^@\w+\{([^,]+),/.exec(body)[1]] = body;
    }
    files[name] = entries;
  }
  return { source, files };
}

const lines = (...rows) => rows.join("\n");
const expected = {
  nested: lines("@article{nested,", "  author = {Doe, Jane},", "  title = {KEEP_NESTED_TITLE},", "  year = {2026}", "}"),
  quoted: lines("@book{quoted,", "  title = {KEEP_QUOTED_TITLE}", "}"),
  mixed: lines("@misc{mixed,", "  note = {KEEP_MIXED_NOTE}", "}"),
  multiline: lines("@misc{multiline,", "  title = {KEEP_ML_TITLE}", "}"),
  lastbraced: lines("@misc{lastbraced,", "  title = {KEEP_LAST_TITLE},", "}"),
  lastquoted: lines("@misc{lastquoted,", "  title = {KEEP_LASTQ_TITLE},", "}"),
  lastbare: lines("@misc{lastbare,", "  title = {KEEP_LASTB_TITLE},", "}"),
  lastcomma: lines("@misc{lastcomma,", "  title = {KEEP_LASTC_TITLE},", "}"),
  concat: lines("@misc{concat,", "  title = {KEEP_CONCAT_TITLE}", "}"),
  // A name split from its equals sign by a newline, in any case.
  splitname: lines("@misc{splitname,", "  title = {KEEP_SPLIT_TITLE},", "  note = {KEEP_SPLIT_NOTE}", "}"),
  // Fields that follow another field on the same line. The space before a
  // removed field stays, so two lines end in a space or a comma and a brace.
  sameline: lines("@misc{sameline,", "  title = {KEEP_SAME_TITLE}, ", "  year = {2026}, note = {KEEP_SAME_NOTE},", "  publisher = {KEEP_SAME_PUB}, }"),
  // A line that starts with file = inside another field's value is text.
  insidevalue: lines("@misc{insidevalue,", "  abstract = {KEEP_ABS_BEFORE", "file = {not a field KEEP_ABSFILE}", "KEEP_ABS_AFTER},", "}"),
  // A brace inside a quoted value, and a quote inside braces inside it.
  quotedbrace: lines("@misc{quotedbrace,", "  title = {KEEP_QB_TITLE}", "}"),
  // Braces count the way BibTeX counts them, so a backslash does not hide
  // one. The second value ends at its first closing brace, as it does in
  // Emacs, and the text after it is outside the field.
  escapedbrace: lines("@misc{escapedbrace,", "KEEP_ESCCLOSE},", "  title = {KEEP_ESC_TITLE}", "}"),
  // A value that never ends is dropped with the rest of the entry.
  unclosed: lines("@misc{unclosed,", "  title = {KEEP_UNCLOSED_TITLE},", ""),
};

test("file, annote and annotation fields are omitted in every value form", { skip: hugo.status !== 0 && "hugo is not installed" }, () => {
  const { files } = render();
  for (const [name, entries] of Object.entries(files)) {
    const eol = text => text.replaceAll("\r\n", "\n");
    for (const [key, want] of Object.entries(expected)) {
      assert.equal(eol(entries[key]), want, name + " " + key);
    }
    const all = eol(Object.values(entries).join("\n"));
    assert.doesNotMatch(all, /SECRET/, name);
  }
});

test("a field that only starts like a stripped name, and an entry without one, stay as written", { skip: hugo.status !== 0 && "hugo is not installed" }, () => {
  const { source, files } = render();
  const original = key => new RegExp("^@\\w+\\{" + key + ",[^]*?^\\}$", "m").exec(source)[0];
  for (const [name, entries] of Object.entries(files)) {
    for (const key of ["keepnames", "plain"]) {
      assert.equal(entries[key].replaceAll("\r\n", "\n"), original(key), name + " " + key);
    }
    for (const token of source.match(/KEEP_[A-Z_]+/g)) {
      assert.ok(Object.values(entries).join("\n").includes(token), name + " " + token);
    }
  }
});

test("the CRLF copy renders the same entries as the LF copy", { skip: hugo.status !== 0 && "hugo is not installed" }, () => {
  const { files } = render();
  const eol = entries => Object.fromEntries(Object.entries(entries).map(([k, v]) => [k, v.replaceAll("\r\n", "\n")]));
  assert.deepEqual(eol(files["fixture-crlf.bib"]), eol(files["fixture.bib"]));
});
