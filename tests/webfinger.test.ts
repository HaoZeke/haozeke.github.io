// Who answers for an account of this domain: the static file, or the bridge of the blog.

import assert from "node:assert/strict";
import { test } from "node:test";
import { onRequest } from "../functions/.well-known/webfinger.ts";

const FILE = new Response("{}");

const answer = (query: string): Promise<Response> => {
  const request = new Request(`https://rgoswami.me/.well-known/webfinger${query}`);
  return onRequest({ request, next: async () => FILE });
};

test("the static file answers for the accounts of the author", async () => {
  for (const query of [
    "",
    "?resource=",
    "?resource=acct:rgoswami@rgoswami.me",
    "?resource=acct%3Arohit%40rgoswami.me",
    "?resource=https://rgoswami.me/",
  ]) {
    assert.equal(await answer(query), FILE, query);
  }
});

test("the bridge answers for the blog", async () => {
  for (const query of [
    "?resource=acct:rgoswami.me@rgoswami.me",
    "?resource=acct%3Argoswami.me%40rgoswami.me",
    "?rel=self&resource=acct:RGoswami.me@rgoswami.me",
  ]) {
    const { headers, status } = await answer(query);
    assert.equal(status, 302);
    assert.equal(headers.get("location"), `https://fed.brid.gy/.well-known/webfinger${query}`);
    assert.equal(headers.get("access-control-allow-origin"), "*");
  }
});
