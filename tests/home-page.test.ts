// The home page is a splash: a title, a line below it, profiles, and the latest post. Papers and research
// have a site of their own, and lists of posts have pages of their own.

import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { parse } from "parse5";
import {
  type Element,
  attribute,
  elementsIn,
  hasClass,
  linksIn,
  withTag,
} from "../themes/hello-friend-ng-hz/scripts/lib/elements.ts";

const HOME = "https://rgoswami.me/";
const RESEARCH = "https://research.rgoswami.me";
const PAGE = new URL("../public/index.html", import.meta.url);

const addressOf = (link: Element): URL => new URL(attribute(link, "href") ?? "", HOME);

test("the home page stays a splash", { skip: !existsSync(PAGE) && "The site has not been built" }, () => {
  const elements = elementsIn(parse(readFileSync(PAGE, "utf8")));
  const [main, ...others] = withTag(elements, "main");
  assert.ok(main);
  assert.equal(others.length, 0);
  assert.ok(hasClass(main, "homePage"));
  assert.equal(attribute(main, "id"), "main-content");

  const [first] = withTag(elements, "a");
  assert.equal(first && attribute(first, "href"), "#main-content", "The first link leads past the navigation");

  assert.equal(withTag(elementsIn(main), "article").length, 0);
  assert.equal(withTag(elementsIn(main), "h1").length, 1);
  const addresses = linksIn(main).map(addressOf);
  const posts = addresses.filter(({ origin, pathname }) => origin === new URL(HOME).origin && /^\/(?:posts|snippets)\/[^/]+/.test(pathname));
  assert.ok(posts.length <= 1, `The home page lists ${posts.length} posts`);
  const papers = addresses.filter(({ origin, pathname }) => origin === RESEARCH && pathname !== "/");
  assert.deepEqual(papers.map(String), [], "Papers belong on the research site");
});
