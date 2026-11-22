import {
  AppStoreWebhookError,
  handleAppStoreWebhook,
  isAppStoreWebhookRequest,
} from "./app-store-webhook.js";

const OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions";
const EXTRACTIONS_URL = "https://openrouter.ai/api/alpha/extractions";
const EXTRACTION_MODELS = new Set(["scaledown/extract", "cloudflare/clairic"]);
const DEFAULT_MODEL = "google/gemini-2.5-flash-lite";
const MAX_REQUEST_BYTES = 1_500_000;
const MIN_AUTH_TOKEN_LENGTH = 32;
const MAX_MESSAGES = 4;
const MAX_MODEL_LENGTH = 200;
const MAX_TOKENS = 12_000;
const CLIENT_ID_PATTERN = /^[A-Za-z0-9._:-]{8,128}$/;
const MODEL_PATTERN = /^[A-Za-z0-9._-]+\/[A-Za-z0-9._:-]+$/;
const ALLOWED_REQUEST_FIELDS = new Set([
  "model",
  "messages",
  "temperature",
  "top_p",
  "seed",
  "max_tokens",
  "response_format",
  "provider",
]);
const ALLOWED_UPSTREAM_RESPONSE_HEADERS = [
  "retry-after",
  "x-ratelimit-limit",
  "x-ratelimit-remaining",
  "x-ratelimit-reset",
  "x-request-id",
];

export default {
  async fetch(request, env) {
    try {
      const url = new URL(request.url);

      if (url.pathname === "/health" && request.method === "GET") {
        enforceBrowserOrigin(request, env);
        return jsonResponse({ ok: true }, 200, request, env);
      }

      if (isAppStoreWebhookRequest(request)) {
        const webhookResponse = await handleAppStoreWebhook(request, env);
        return response(webhookResponse.body, webhookResponse.status, request, env);
      }

      const isExtraction = url.pathname === "/api/alpha/extractions";
      if (url.pathname !== "/v1/chat/completions" && !isExtraction) {
        return jsonResponse({ error: "Not found." }, 404, request, env);
      }

      if (request.method === "OPTIONS") {
        return preflightResponse(request, env);
      }

      if (request.method !== "POST") {
        return jsonResponse({ error: "Method not allowed." }, 405, request, env, {
          "Allow": "POST, OPTIONS",
        });
      }

      enforceBrowserOrigin(request, env);
      authenticateRequest(request, env);
      ensureOpenRouterConfiguration(env);
      await enforceRateLimits(request, env);

      const body = await readJSONBody(request);
      const openRouterBody = isExtraction ? validateExtractionRequest(body, env) : validateChatRequest(body, env);
      return await forwardToOpenRouter(openRouterBody, request, env, isExtraction ? EXTRACTIONS_URL : OPENROUTER_URL);
    } catch (error) {
      if (error instanceof HTTPError || error instanceof AppStoreWebhookError) {
        return jsonResponse({ error: error.publicMessage }, error.status, request, env, error.headers);
      }

      console.error(JSON.stringify({
        message: "worker_request_failed",
        errorType: error instanceof Error ? error.name : "UnknownError",
      }));
      return jsonResponse({ error: "Request failed." }, 500, request, env);
    }
  },
};

async function forwardToOpenRouter(body, request, env, endpoint) {
  let upstream;
  try {
    upstream = await fetch(endpoint, {
      method: "POST",
      headers: {
        "Authorization": `Bearer ${env.OPENROUTER_API_KEY}`,
        "Content-Type": "application/json",
        "X-Title": "health-data-importer",
      },
      body: JSON.stringify(body),
      cache: "no-store",
      redirect: "manual",
    });
  } catch (error) {
    console.error(JSON.stringify({
      message: "openrouter_transport_failed",
      errorType: error instanceof Error ? error.name : "UnknownError",
    }));
    throw new HTTPError(502, "Model provider request failed.");
  }

  if (!upstream.ok) {
    console.error(JSON.stringify({
      message: "openrouter_request_failed",
      upstreamStatus: upstream.status,
    }));
    throw new HTTPError(502, "Model provider request failed.");
  }

  const contentType = upstream.headers.get("content-type");
  if (contentType?.split(";", 1)[0].trim().toLowerCase() !== "application/json") {
    console.error(JSON.stringify({
      message: "openrouter_invalid_response",
      upstreamStatus: upstream.status,
      contentTypePresent: contentType !== null,
    }));
    throw new HTTPError(502, "Model provider returned an invalid response.");
  }

  return response(upstream.body, upstream.status, request, env, upstreamResponseHeaders(upstream, contentType));
}

function upstreamResponseHeaders(upstream, contentType) {
  const headers = { "Content-Type": contentType };
  for (const name of ALLOWED_UPSTREAM_RESPONSE_HEADERS) {
    const value = upstream.headers.get(name);
    if (value !== null) {
      headers[name] = value;
    }
  }
  return headers;
}

async function readJSONBody(request) {
  const contentType = request.headers.get("content-type") || "";
  if (contentType.split(";", 1)[0].trim().toLowerCase() !== "application/json") {
    throw new HTTPError(415, "Content-Type must be application/json.");
  }

  const declaredLength = request.headers.get("content-length");
  if (declaredLength !== null) {
    if (!/^\d+$/.test(declaredLength)) {
      throw new HTTPError(400, "Content-Length is invalid.");
    }
    const parsedLength = Number(declaredLength);
    if (!Number.isSafeInteger(parsedLength)) {
      throw new HTTPError(400, "Content-Length is invalid.");
    }
    if (parsedLength > MAX_REQUEST_BYTES) {
      throw new HTTPError(413, "Request body is too large.");
    }
  }

  if (!request.body) {
    throw new HTTPError(400, "Request body must contain JSON.");
  }

  const reader = request.body.getReader();
  const chunks = [];
  let byteCount = 0;

  while (true) {
    const { done, value } = await reader.read();
    if (done) {
      break;
    }

    byteCount += value.byteLength;
    if (byteCount > MAX_REQUEST_BYTES) {
      await reader.cancel("request body exceeds limit").catch(() => {});
      throw new HTTPError(413, "Request body is too large.");
    }
    chunks.push(value);
  }

  const bytes = new Uint8Array(byteCount);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }

  let text;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new HTTPError(400, "Request body must be valid UTF-8 JSON.");
  }

  try {
    return JSON.parse(text);
  } catch {
    throw new HTTPError(400, "Request body contains malformed JSON.");
  }
}

function validateChatRequest(body, env) {
  requirePlainObject(body, "Request body must be a JSON object.");

  const unknownFields = Object.keys(body).filter((field) => !ALLOWED_REQUEST_FIELDS.has(field));
  if (unknownFields.length > 0) {
    throw new HTTPError(400, `Unsupported request field: ${unknownFields.sort()[0]}.`);
  }

  if (body.model !== undefined && typeof body.model !== "string") {
    throw new HTTPError(400, "Model is invalid.");
  }

  const model = body.model ?? env.OPENROUTER_MODEL ?? DEFAULT_MODEL;
  if (typeof model !== "string" || model.length === 0 || model.length > MAX_MODEL_LENGTH || !MODEL_PATTERN.test(model)) {
    throw new HTTPError(400, "Model is invalid.");
  }

  const allowedModels = configuredModels(env);
  if (!allowedModels.has(model)) {
    throw new HTTPError(400, "Model is not allowed.");
  }

  validateMessages(body.messages);
  validateOptionalNumber(body, "temperature", (value) => value >= 0 && value <= 2);
  validateOptionalNumber(body, "top_p", (value) => value > 0 && value <= 1);
  validateOptionalInteger(body, "seed", (value) => value >= 0 && value <= 2_147_483_647);
  validateOptionalInteger(body, "max_tokens", (value) => value >= 1 && value <= MAX_TOKENS);
  validateResponseFormat(body.response_format);
  validateProviderPreferences(body.provider);

  const validated = { model, messages: body.messages };
  for (const field of ALLOWED_REQUEST_FIELDS) {
    if (field !== "model" && field !== "messages" && body[field] !== undefined) {
      validated[field] = body[field];
    }
  }
  return validated;
}

function validateExtractionRequest(body, env) {
  requirePlainObject(body, "Request body must be a JSON object.");
  requireExactFields(body, ["fields", "model", "provider", "state"], "Extraction request");
  const configured = new Set(String(env.ALLOWED_EXTRACTION_MODELS ?? "").split(",").map((value) => value.trim()));
  if (!EXTRACTION_MODELS.has(body.model) || !configured.has(body.model)) {
    throw new HTTPError(400, "Extraction model is not allowed.");
  }
  if (typeof body.state !== "string" || body.state.trim().length === 0) {
    throw new HTTPError(400, "Extraction state must be non-empty text.");
  }
  requirePlainObject(body.fields, "Extraction fields must be an object.");
  const fields = Object.entries(body.fields);
  if (fields.length === 0 || fields.length > 128) {
    throw new HTTPError(400, "Extraction must contain between 1 and 128 fields.");
  }
  for (const [name, field] of fields) {
    if (!/^[A-Za-z][A-Za-z0-9_]{0,127}$/.test(name)) {
      throw new HTTPError(400, "Extraction field name is invalid.");
    }
    requirePlainObject(field, "Extraction field must be an object.");
    if (field.type !== "text" && field.type !== "list") {
      throw new HTTPError(400, "Only source-backed text extraction is allowed.");
    }
    requireExactFields(field, field.type === "text" ? ["instructions", "type"] : ["instructions", "items", "type"], "Extraction field");
    if (typeof field.instructions !== "string" || field.instructions.trim().length === 0 || field.instructions.length > 4_000) {
      throw new HTTPError(400, "Extraction instructions are invalid.");
    }
    if (field.type === "list" && field.items !== "text") {
      throw new HTTPError(400, "Extraction list items must be text.");
    }
  }
  if (body.model === "scaledown/extract") {
    validateProviderPreferences(body.provider);
  } else {
    requirePlainObject(body.provider, "provider must be an object.");
    requireExactFields(body.provider, ["options", "require_parameters"], "provider");
    if (body.provider.require_parameters !== true) {
      throw new HTTPError(400, "provider.require_parameters must be true.");
    }
    requirePlainObject(body.provider.options, "provider.options must be an object.");
    requireExactFields(body.provider.options, ["cloudflare"], "provider.options");
    requirePlainObject(body.provider.options.cloudflare, "Cloudflare options must be an object.");
    requireExactFields(body.provider.options.cloudflare, ["return_state_text"], "Cloudflare options");
    if (body.provider.options.cloudflare.return_state_text !== true) {
      throw new HTTPError(400, "return_state_text must be true.");
    }
  }
  return body;
}

function validateMessages(messages) {
  if (!Array.isArray(messages) || messages.length < 1 || messages.length > MAX_MESSAGES) {
    throw new HTTPError(400, `Messages must contain between 1 and ${MAX_MESSAGES} entries.`);
  }

  for (const message of messages) {
    requirePlainObject(message, "Each message must be an object.");
    const fields = Object.keys(message).sort();
    if (fields.length !== 2 || fields[0] !== "content" || fields[1] !== "role") {
      throw new HTTPError(400, "Each message must contain only role and content.");
    }
    if (message.role !== "system" && message.role !== "user") {
      throw new HTTPError(400, "Message role must be system or user.");
    }
    if (typeof message.content !== "string" || message.content.length === 0) {
      throw new HTTPError(400, "Message content must be a non-empty string.");
    }
  }
}

function validateResponseFormat(value) {
  if (value === undefined) {
    return;
  }

  requirePlainObject(value, "response_format must be an object.");
  requireExactFields(value, ["json_schema", "type"], "response_format");
  if (value.type !== "json_schema") {
    throw new HTTPError(400, "response_format.type must be json_schema.");
  }

  requirePlainObject(value.json_schema, "response_format.json_schema must be an object.");
  requireExactFields(value.json_schema, ["name", "schema", "strict"], "response_format.json_schema");
  if (typeof value.json_schema.name !== "string" || value.json_schema.name.length === 0) {
    throw new HTTPError(400, "response_format.json_schema.name must be a non-empty string.");
  }
  if (value.json_schema.strict !== true) {
    throw new HTTPError(400, "response_format.json_schema.strict must be true.");
  }
  requirePlainObject(value.json_schema.schema, "response_format.json_schema.schema must be an object.");
}

function validateProviderPreferences(value) {
  if (value === undefined) {
    return;
  }

  requirePlainObject(value, "provider must be an object.");
  requireExactFields(value, ["require_parameters"], "provider");
  if (value.require_parameters !== true) {
    throw new HTTPError(400, "provider.require_parameters must be true.");
  }
}

function validateOptionalNumber(body, field, predicate) {
  if (body[field] !== undefined
      && (typeof body[field] !== "number" || !Number.isFinite(body[field]) || !predicate(body[field]))) {
    throw new HTTPError(400, `${field} is outside its allowed range.`);
  }
}

function validateOptionalInteger(body, field, predicate) {
  if (body[field] !== undefined
      && (!Number.isSafeInteger(body[field]) || !predicate(body[field]))) {
    throw new HTTPError(400, `${field} is outside its allowed range.`);
  }
}

function requirePlainObject(value, message) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new HTTPError(400, message);
  }
}

function requireExactFields(value, expectedFields, fieldName) {
  const actualFields = Object.keys(value).sort();
  if (actualFields.length !== expectedFields.length
      || actualFields.some((field, index) => field !== expectedFields[index])) {
    throw new HTTPError(400, `${fieldName} contains unsupported fields.`);
  }
}

function configuredModels(env) {
  const configured = env.ALLOWED_MODELS ?? env.OPENROUTER_MODEL ?? DEFAULT_MODEL;
  const models = String(configured)
    .split(",")
    .map((model) => model.trim())
    .filter(Boolean);

  if (models.length === 0 || models.some((model) => !MODEL_PATTERN.test(model))) {
    throw new HTTPError(500, "Worker model allowlist is not configured securely.");
  }
  return new Set(models);
}

async function enforceRateLimits(request, env) {
  const clientLimiter = requireRateLimiter(env.CLIENT_RATE_LIMITER, "CLIENT_RATE_LIMITER");
  const ipLimiter = requireRateLimiter(env.IP_RATE_LIMITER, "IP_RATE_LIMITER");
  const clientID = request.headers.get("x-client-id")?.trim() || null;
  const ipAddress = request.headers.get("cf-connecting-ip")?.trim() || null;

  if (clientID && !CLIENT_ID_PATTERN.test(clientID)) {
    throw new HTTPError(400, "X-Client-ID is invalid.");
  }
  if (!clientID && !ipAddress) {
    throw new HTTPError(400, "Client identity is unavailable for quota enforcement.");
  }

  if (ipAddress) {
    const { success } = await ipLimiter.limit({ key: `ip:${ipAddress}` });
    if (!success) {
      throw rateLimitError();
    }
  }

  if (clientID) {
    const { success } = await clientLimiter.limit({ key: `client:${clientID}` });
    if (!success) {
      throw rateLimitError();
    }
  }
}

function requireRateLimiter(binding, name) {
  if (!binding || typeof binding.limit !== "function") {
    throw new HTTPError(500, `${name} is not configured.`);
  }
  return binding;
}

function rateLimitError() {
  return new HTTPError(429, "Request quota exceeded.", { "Retry-After": "60" });
}

function ensureOpenRouterConfiguration(env) {
  if (!env.OPENROUTER_API_KEY) {
    throw new HTTPError(500, "OPENROUTER_API_KEY is not configured.");
  }
}

function authenticateRequest(request, env) {
  const expectedToken = env.OPENROUTER_PROXY_AUTH_TOKEN || "";
  if (expectedToken.length < MIN_AUTH_TOKEN_LENGTH) {
    throw new HTTPError(500, "OPENROUTER_PROXY_AUTH_TOKEN is not configured securely.");
  }

  const authorization = request.headers.get("authorization") || "";
  const prefix = "Bearer ";
  if (!authorization.startsWith(prefix)) {
    throw unauthorizedError();
  }

  const actualToken = authorization.slice(prefix.length).trim();
  if (!timingSafeEqual(actualToken, expectedToken)) {
    throw unauthorizedError();
  }
}

function unauthorizedError() {
  return new HTTPError(401, "Unauthorized.", { "WWW-Authenticate": "Bearer" });
}

function enforceBrowserOrigin(request, env) {
  const origin = request.headers.get("origin");
  if (origin && !isAllowedOrigin(origin, env)) {
    throw new HTTPError(403, "Browser origin is not allowed.");
  }
}

function preflightResponse(request, env) {
  const origin = request.headers.get("origin");
  if (!origin || !isAllowedOrigin(origin, env)) {
    throw new HTTPError(403, "Browser origin is not allowed.");
  }

  if (request.headers.get("access-control-request-method")?.toUpperCase() !== "POST") {
    throw new HTTPError(405, "CORS method is not allowed.", { "Allow": "POST, OPTIONS" });
  }

  const allowedHeaders = new Set(["authorization", "content-type", "x-client-id"]);
  const requestedHeaders = (request.headers.get("access-control-request-headers") || "")
    .split(",")
    .map((header) => header.trim().toLowerCase())
    .filter(Boolean);
  if (requestedHeaders.some((header) => !allowedHeaders.has(header))) {
    throw new HTTPError(403, "CORS request headers are not allowed.");
  }

  return response(null, 204, request, env, {
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "Authorization, Content-Type, X-Client-ID",
    "Access-Control-Max-Age": "600",
  });
}

function isAllowedOrigin(origin, env) {
  const allowedOrigin = env.ALLOWED_ORIGIN?.trim() || "";
  return allowedOrigin.length > 0 && allowedOrigin !== "*" && origin === allowedOrigin;
}

function jsonResponse(value, status, request, env, headers = {}) {
  return response(JSON.stringify(value), status, request, env, {
    "Content-Type": "application/json",
    ...headers,
  });
}

function response(body, status, request, env, headers = {}) {
  const responseHeaders = new Headers(headers);
  responseHeaders.set("Cache-Control", "no-store");
  responseHeaders.set("X-Content-Type-Options", "nosniff");
  responseHeaders.set("Vary", "Origin");

  const origin = request.headers.get("origin");
  if (origin && isAllowedOrigin(origin, env)) {
    responseHeaders.set("Access-Control-Allow-Origin", origin);
  }

  return new Response(body, { status, headers: responseHeaders });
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

class HTTPError extends Error {
  constructor(status, publicMessage, headers = {}) {
    super(publicMessage);
    this.name = "HTTPError";
    this.status = status;
    this.publicMessage = publicMessage;
    this.headers = headers;
  }
}
