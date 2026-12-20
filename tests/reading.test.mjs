import assert from "node:assert/strict";
import test from "node:test";
import { annotate } from "../scripts/prepare-reading.mjs";
import reader from "../themes/hello-friend-ng-hz/assets/js/sembr.js";

const lineBreaks = text => text.replaceAll(". ", ".\n");

test("an offset is a whitespace boundary in the decoded text", () => {
  const source = '<article><p class="x">A &amp; <a href="/">B</a>. Next!<p>One sentence.</article>';
  const { html, count } = annotate(source, lineBreaks);
  assert.equal(count, 1);
  assert.equal(html, source.replace("<p ", '<p data-snapper-cuts="12,6" '));
  assert.deepEqual(reader.preparedBreaks("A & B. Next!", "12,6"), [6]);
  assert.deepEqual(annotate(html, lineBreaks), { html, count: 0 });
});

test("inline code, mathematics and illustration captions retain their exact bytes", () => {
  const source = '<article><figure><p>A. B.</figure><p>See <code>a. b.</code>. Yes. ' +
    '<math><mi>x</mi></math></p><div class="post-code"><p>A. B.</p></div></article>';
  const captured = [];
  const { html, count } = annotate(source, text => {
    captured.push(text);
    return lineBreaks(text);
  });
  assert.equal(count, 1);
  assert.deepEqual(captured, ["See \ufffc. Yes. \ufffc"]);
  assert.equal(html.replace(' data-snapper-cuts="13,6,11"', ""), source);
});

test("keep separators across Unicode, nonbreaking spaces and physical lines", () => {
  const text = "𝛽.\u00a0 I.\n  II.";
  assert.deepEqual(reader.sentenceBreaks(text, lineBreaks), [3, 7]);
  assert.deepEqual(reader.sentenceBreaks(text, s => s + " X"), []);
  assert.deepEqual(reader.preparedBreaks(text, String(text.length)), []);
  for (const broken of ["1,3", "13,2", "13,3,3", "3,x", "13,7,3", ""]) {
    assert.equal(reader.preparedBreaks(text, broken), null);
  }
});

test("archives and navigation do not incur formatting work", () => {
  const source = "<main><p>A. B.<nav><p>C. D.</nav></main>";
  assert.deepEqual(annotate(source, assert.fail), { html: source, count: 0 });
});
