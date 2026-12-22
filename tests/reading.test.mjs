import assert from "node:assert/strict";
import test from "node:test";
import { annotate, mayNeedReadingMode } from "../scripts/prepare-reading.mjs";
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
  assert.equal(mayNeedReadingMode(source), false);
});

test("pre-filter ignores meta content attributes and main-content ids", () => {
  const source = '<html><head><meta name="description" content="Summary text"></head><body><main id="main-content"><p>A. B.</p></main></body></html>';
  assert.equal(mayNeedReadingMode(source), false);
});

test("pre-filter matches content and yue reading containers without article tag", () => {
  for (const cls of ["content", "yue", "post-content"]) {
    const source = `<main><div class="${cls}"><p>First sentence. Second sentence.</p></div></main>`;
    assert.equal(mayNeedReadingMode(source), true);
    const { count } = annotate(source, lineBreaks);
    assert.equal(count, 1);
  }
});

test("the formatter sees the same prose before and after TeX is typeset", () => {
  const raw = String.raw`For \(x. y\), use \(z\). Another sentence.`;
  const source = { nodeName: "#text", value: raw };
  const rendered = [
    { nodeName: "#text", value: "For " },
    { nodeName: "mjx-container", childNodes: [{ nodeName: "#text", value: "x. y" }] },
    { nodeName: "#text", value: ", use " },
    { nodeName: "mjx-container", childNodes: [] },
    { nodeName: "#text", value: ". Another sentence." },
  ];
  const { text, nodes } = reader.collect(source);
  assert.equal(text, reader.collect({ nodeName: "p", childNodes: rendered }).text);
  const cuts = reader.sentenceBreaks(text, lineBreaks);
  assert.deepEqual(cuts, [text.indexOf(" Another")]);
  assert.equal(reader.rawOffset(nodes[0], cuts[0]), raw.indexOf(" Another"));
  assert.equal(reader.rawOffset(nodes[0], text.indexOf(" use")), raw.indexOf(" use"));
  const display = String.raw`<article><p>\begin{align*}
    f(x) &amp;= 1. \\
    f(y) &amp;= 2.
  \end{align*}</p></article>`;
  assert.deepEqual(annotate(display, assert.fail), { html: display, count: 0 });
});

test("footnote markers have identical offsets before and after Littlefoot replacement", () => {
  const buildTime = {
    nodeName: "p",
    childNodes: [
      { nodeName: "#text", value: "First sentence." },
      {
        nodeName: "sup",
        attrs: [{ name: "id", value: "fnref:10" }],
        childNodes: [{
          nodeName: "a",
          attrs: [{ name: "class", value: "footnote-ref" }],
          childNodes: [{ nodeName: "#text", value: "10" }],
        }],
      },
      { nodeName: "#text", value: " Second sentence." },
    ],
  };
  const littlefootTime = {
    nodeName: "p",
    childNodes: [
      { nodeName: "#text", value: "First sentence." },
      {
        nodeName: "span",
        attrs: [{ name: "class", value: "littlefoot" }],
        childNodes: [{
          nodeName: "button",
          attrs: [{ name: "class", value: "littlefoot__button" }],
          childNodes: [{ nodeName: "#text", value: "10" }],
        }],
      },
      { nodeName: "#text", value: " Second sentence." },
    ],
  };
  const before = reader.collect(buildTime);
  const after = reader.collect(littlefootTime);
  assert.equal(before.text, after.text);
  assert.equal(before.text, "First sentence.\ufffc Second sentence.");
  const splitNote = text => text.replace(/\.(\ufffc)? /g, ".$1\n");
  const cuts = reader.sentenceBreaks(before.text, splitNote);
  assert.deepEqual(cuts, [before.text.indexOf(" Second")]);
  const data = [before.text.length, ...cuts].join(",");
  assert.deepEqual(reader.preparedBreaks(after.text, data), cuts);
});
