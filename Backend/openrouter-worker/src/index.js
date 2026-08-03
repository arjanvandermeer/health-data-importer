const OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions";
const MAX_REQUEST_BYTES = 1_500_000;
const MIN_AUTH_TOKEN_LENGTH = 32;

export default {
  async fetch(request, env) {
    try {
      if (request.method === "OPTIONS") {
        return corsResponse(null, 204, env);
      }

      const url = new URL(request.url);
      if (url.pathname === "/health" && request.method === "GET") {
        return jsonResponse({ ok: true }, 200, env);
      }

      if (url.pathname !== "/v1/chat/completions" || request.method !== "POST") {
        return jsonResponse({ error: "Not found." }, 404, env);
      }

      const authFailure = authenticateRequest(request, env);
      if (authFailure) {
        return authFailure;
      }

      if (!env.OPENROUTER_API_KEY) {
        return jsonResponse({ error: "OPENROUTER_API_KEY is not configured." }, 500, env);
      }

      const contentLength = Number(request.headers.get("content-length") || "0");
      if (contentLength > MAX_REQUEST_BYTES) {
        return jsonResponse({ error: "Request body is too large." }, 413, env);
      }

      const body = await request.json();
      const openRouterBody = {
        ...body,
        model: body.model || env.OPENROUTER_MODEL || "google/gemini-2.5-flash-lite"
      };

      const upstream = await fetch(OPENROUTER_URL, {
        method: "POST",
        headers: {
          "Authorization": `Bearer ${env.OPENROUTER_API_KEY}`,
          "Content-Type": "application/json",
          "X-Title": "health-data-importer"
        },
        body: JSON.stringify(openRouterBody)
      });

      return corsResponse(upstream.body, upstream.status, env, {
        "Content-Type": upstream.headers.get("content-type") || "application/json"
      });
    } catch (error) {
      console.error(JSON.stringify({
        message: "worker_request_failed",
        error: error instanceof Error ? error.message : String(error)
      }));
      return jsonResponse({ error: "Request failed." }, 500, env);
    }
  }
};

function jsonResponse(value, status, env) {
  return corsResponse(JSON.stringify(value), status, env, {
    "Content-Type": "application/json"
  });
}

function corsResponse(body, status, env, headers = {}) {
  const allowedOrigin = env.ALLOWED_ORIGIN || "*";
  return new Response(body, {
    status,
    headers: {
      ...headers,
      "Access-Control-Allow-Origin": allowedOrigin,
      "Access-Control-Allow-Methods": "POST, OPTIONS, GET",
      "Access-Control-Allow-Headers": "Authorization, Content-Type",
      "Vary": "Origin"
    }
  });
}

function authenticateRequest(request, env) {
  const expectedToken = env.OPENROUTER_PROXY_AUTH_TOKEN || "";
  if (expectedToken.length < MIN_AUTH_TOKEN_LENGTH) {
    return jsonResponse({ error: "OPENROUTER_PROXY_AUTH_TOKEN is not configured securely." }, 500, env);
  }

  const authorization = request.headers.get("authorization") || "";
  const prefix = "Bearer ";
  if (!authorization.startsWith(prefix)) {
    return unauthorizedResponse(env);
  }

  const actualToken = authorization.slice(prefix.length).trim();
  if (!timingSafeEqual(actualToken, expectedToken)) {
    return unauthorizedResponse(env);
  }

  return null;
}

function unauthorizedResponse(env) {
  return corsResponse(JSON.stringify({ error: "Unauthorized." }), 401, env, {
    "Content-Type": "application/json",
    "WWW-Authenticate": "Bearer"
  });
}

function timingSafeEqual(left, right) {
  const encoder = new TextEncoder();
  const leftBytes = encoder.encode(left);
  const rightBytes = encoder.encode(right);
  const length = Math.max(leftBytes.length, rightBytes.length);
  let difference = leftBytes.length ^ rightBytes.length;

  for (let index = 0; index < length; index += 1) {
    difference |= (leftBytes[index] || 0) ^ (rightBytes[index] || 0);
  }

  return difference === 0;
}
