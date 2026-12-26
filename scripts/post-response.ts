// Pages reads the nonce from the policy when it inserts its detection script.
// Keep the asset's other directives and do not cache a response with a nonce.
interface Context {
  request: Request;
  env: { ASSETS: { fetch(request: Request): Promise<Response> } };
}

export async function postResponse({ request, env }: Context): Promise<Response> {
  const asset = await env.ASSETS.fetch(request);
  const policy = asset.headers.get("Content-Security-Policy");
  const type = asset.headers.get("Content-Type") || "";
  const script = /((?:^|;)\s*script-src\s+)(?='self'(?:\s|;|$))/i;
  if (
    asset.status !== 200 ||
    !/^text\/html(?:\s*;|$)/i.test(type) ||
    !policy ||
    !script.test(policy) ||
    /'nonce-/i.test(policy)
  ) {
    return asset;
  }

  const bytes = crypto.getRandomValues(new Uint8Array(18));
  const nonce = btoa(String.fromCharCode(...bytes));
  const headers = new Headers(asset.headers);
  headers.set("Content-Security-Policy", policy.replace(script, "$1'nonce-" + nonce + "' "));
  headers.set("Cache-Control", "private, no-store");
  headers.delete("ETag");
  headers.delete("Last-Modified");
  return new Response(asset.body, { headers, status: asset.status, statusText: asset.statusText });
}
