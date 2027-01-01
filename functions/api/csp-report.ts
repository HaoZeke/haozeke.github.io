// CSP Reporting-Endpoints collector for rgoswami.me.
// Accepts application/reports+json or application/csp-report POST payloads and
// responds with 204 No Content without storing personal data.

interface PagesContext {
  request: Request;
}

const BASE_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
  "Cross-Origin-Resource-Policy": "cross-origin",
};

export async function onRequest({ request }: PagesContext): Promise<Response> {
  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: BASE_HEADERS });
  }
  if (request.method !== "POST") {
    return new Response("Method Not Allowed\n", {
      status: 405,
      headers: {
        ...BASE_HEADERS,
        Allow: "POST, OPTIONS",
        "Content-Type": "text/plain; charset=utf-8",
      },
    });
  }
  try {
    await request.text();
  } catch {
    // Reporting collectors ignore malformed bodies.
  }
  return new Response(null, { status: 204, headers: BASE_HEADERS });
}
