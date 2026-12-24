// WebFinger, where servers of the fediverse look up the accounts of this domain. The static file answers for
// the account on mathstodon.xyz, under all of its names. The blog itself has the name of the domain, and
// Bridgy Fed answers for that one: https://fed.brid.gy/docs#web-get-started

const BLOG = "acct:rgoswami.me@rgoswami.me";

interface Context {
  request: Request;
  /** Gets the static file. */
  next: () => Promise<Response>;
}

export async function onRequest({ request, next }: Context): Promise<Response> {
  const { search, searchParams } = new URL(request.url);
  if (searchParams.get("resource")?.toLowerCase() !== BLOG) return next();
  return new Response(null, {
    status: 302,
    headers: {
      Location: `https://fed.brid.gy/.well-known/webfinger${search}`,
      "Access-Control-Allow-Origin": "*",
      "Cache-Control": "public, max-age=3600",
    },
  });
}
