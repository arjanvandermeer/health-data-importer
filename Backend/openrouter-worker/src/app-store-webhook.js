const WEBHOOK_PATH = "/webhooks/app-store-connect";
const MAX_WEBHOOK_BYTES = 64_000;
const MIN_SECRET_LENGTH = 32;
const REPOSITORY_PATTERN = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/;
const FEEDBACK_ID_PATTERN = /^[A-Za-z0-9_-]{1,200}$/;
const EVENT_TYPES = new Map([
  ["betaFeedbackScreenshotSubmissionCreated", "screenshot"],
  ["betaFeedbackCrashSubmissionCreated", "crash"],
]);

export function isAppStoreWebhookRequest(request) {
  return new URL(request.url).pathname === WEBHOOK_PATH;
}

export async function handleAppStoreWebhook(request, env) {
  if (request.method !== "POST") {
    throw new AppStoreWebhookError(405, "Method not allowed.", { Allow: "POST" });
  }

  const secret = requireSecret(env.APP_STORE_CONNECT_WEBHOOK_SECRET, "APP_STORE_CONNECT_WEBHOOK_SECRET");
  const token = requireSecret(env.GITHUB_DISPATCH_TOKEN, "GITHUB_DISPATCH_TOKEN");
  const repository = String(env.GITHUB_REPOSITORY || "").trim();
  if (!REPOSITORY_PATTERN.test(repository)) {
    throw new AppStoreWebhookError(500, "GITHUB_REPOSITORY is not configured securely.");
  }

  const body = await readBoundedBody(request);
  const signature = request.headers.get("x-apple-signature") || "";
  if (!await validSignature(body, signature, secret)) {
    throw new AppStoreWebhookError(401, "Invalid webhook signature.");
  }

  const payload = parsePayload(body);
  if (payload.type === "webhookPing") {
    return new Response(null, { status: 204 });
  }

  const feedbackType = EVENT_TYPES.get(payload.type);
  if (!feedbackType) {
    return new Response(null, { status: 204 });
  }

  const feedbackID = payload.feedbackID;
  if (!FEEDBACK_ID_PATTERN.test(feedbackID)) {
    throw new AppStoreWebhookError(400, "Webhook feedback identifier is invalid.");
  }

  let result;
  try {
    result = await fetch(`https://api.github.com/repos/${repository}/dispatches`, {
      method: "POST",
      headers: {
        "Accept": "application/vnd.github+json",
        "Authorization": `Bearer ${token}`,
        "Content-Type": "application/json",
        "User-Agent": "health-data-importer-testflight-webhook",
        "X-GitHub-Api-Version": "2022-11-28",
      },
      body: JSON.stringify({
        event_type: "testflight_feedback",
        client_payload: {
          feedback_type: feedbackType,
          feedback_id: feedbackID,
          webhook_event_id: payload.eventID,
        },
      }),
    });
  } catch {
    throw new AppStoreWebhookError(502, "GitHub dispatch failed.");
  }

  if (result.status !== 204) {
    throw new AppStoreWebhookError(502, "GitHub dispatch failed.");
  }
  return new Response(null, { status: 204 });
}

function requireSecret(value, name) {
  const secret = String(value || "");
  if (secret.length < MIN_SECRET_LENGTH) {
    throw new AppStoreWebhookError(500, `${name} is not configured securely.`);
  }
  return secret;
}

async function readBoundedBody(request) {
  const contentType = request.headers.get("content-type") || "";
  if (contentType.split(";", 1)[0].trim().toLowerCase() !== "application/json") {
    throw new AppStoreWebhookError(415, "Content-Type must be application/json.");
  }
  const declaredLength = request.headers.get("content-length");
  if (declaredLength && (!/^\d+$/.test(declaredLength) || Number(declaredLength) > MAX_WEBHOOK_BYTES)) {
    throw new AppStoreWebhookError(413, "Webhook body is too large.");
  }
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.byteLength > MAX_WEBHOOK_BYTES) {
    throw new AppStoreWebhookError(413, "Webhook body is too large.");
  }
  return bytes;
}

function parsePayload(bytes) {
  let value;
  try {
    value = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
  } catch {
    throw new AppStoreWebhookError(400, "Webhook body contains malformed JSON.");
  }
  const data = value?.data;
  const type = typeof data?.type === "string" ? data.type : "";
  const eventID = typeof data?.id === "string" ? data.id : "";
  const feedbackID = data?.relationships?.instance?.data?.id;
  return {
    type,
    eventID: eventID.slice(0, 200),
    feedbackID: typeof feedbackID === "string" ? feedbackID : "",
  };
}

async function validSignature(body, header, secret) {
  const match = /^hmacsha256=([a-f0-9]{64})$/i.exec(header);
  if (!match) {
    return false;
  }
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const digest = new Uint8Array(await crypto.subtle.sign("HMAC", key, body));
  const expected = Uint8Array.from(match[1].match(/../g), (byte) => Number.parseInt(byte, 16));
  let difference = digest.length ^ expected.length;
  for (let index = 0; index < Math.max(digest.length, expected.length); index += 1) {
    difference |= (digest[index] || 0) ^ (expected[index] || 0);
  }
  return difference === 0;
}

export class AppStoreWebhookError extends Error {
  constructor(status, publicMessage, headers = {}) {
    super(publicMessage);
    this.name = "AppStoreWebhookError";
    this.status = status;
    this.publicMessage = publicMessage;
    this.headers = headers;
  }
}
