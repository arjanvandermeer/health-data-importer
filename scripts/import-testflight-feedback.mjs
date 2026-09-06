#!/usr/bin/env node

import { createSign } from "node:crypto";
import { execFileSync } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const APP_STORE_API = "https://api.appstoreconnect.apple.com";
const OPENROUTER_API = "https://openrouter.ai/api/v1/chat/completions";
const MAX_SCREENSHOTS = 5;
const MAX_SCREENSHOT_BYTES = 10_000_000;
const MAX_CRASH_LOG_CHARACTERS = 45_000;
const EXACT_MARKER_PREFIX = "TestFlight feedback ID:";

export function createAppStoreToken({ issuerID, keyID, privateKey, now = Date.now() }) {
  requireText(issuerID, "APP_STORE_CONNECT_ISSUER_ID");
  requireText(keyID, "APP_STORE_CONNECT_KEY_ID");
  requireText(privateKey, "APP_STORE_CONNECT_PRIVATE_KEY");
  const issuedAt = Math.floor(now / 1000);
  const header = base64url(JSON.stringify({ alg: "ES256", kid: keyID, typ: "JWT" }));
  const payload = base64url(JSON.stringify({
    iss: issuerID,
    iat: issuedAt,
    exp: issuedAt + 15 * 60,
    aud: "appstoreconnect-v1",
  }));
  const input = `${header}.${payload}`;
  const signature = createSign("SHA256").update(input).end().sign({
    key: privateKey.replace(/\\n/g, "\n"),
    dsaEncoding: "ieee-p1363",
  });
  return `${input}.${signature.toString("base64url")}`;
}

export function parseDispatchPayload(raw) {
  if (!raw) return null;
  let payload;
  try {
    payload = JSON.parse(raw);
  } catch {
    throw new Error("TESTFLIGHT_DISPATCH_PAYLOAD must be valid JSON.");
  }
  const feedbackType = payload.feedback_type;
  const feedbackID = payload.feedback_id;
  if (!(["screenshot", "crash"].includes(feedbackType)) || !/^[A-Za-z0-9_-]{1,200}$/.test(feedbackID || "")) {
    throw new Error("TESTFLIGHT_DISPATCH_PAYLOAD contains an invalid feedback reference.");
  }
  return { feedbackType, feedbackID };
}

export function feedbackMarker(kind, id) {
  return `<!-- ${EXACT_MARKER_PREFIX} ${kind}:${id} -->`;
}

export function feedbackTitle(feedback) {
  const prefix = feedback.kind === "crash" ? "TestFlight crash" : "TestFlight feedback";
  const firstLine = String(feedback.attributes.comment || "")
    .split(/\r?\n/, 1)[0]
    .replace(/\s+/g, " ")
    .trim();
  return firstLine ? `[${prefix}] ${firstLine.slice(0, 120)}` : `[${prefix}] ${feedback.attributes.deviceModel || "Tester report"}`;
}

export function feedbackBody(feedback, crashLog = "") {
  const attributes = feedback.attributes;
  const rows = [
    ["TestFlight reference", `${feedback.kind}:${feedback.id}`],
    ["Submitted", attributes.createdDate],
    ["Tester email", attributes.email],
    ["Bundle ID", attributes.buildBundleId],
    ["Platform", attributes.appPlatform || attributes.devicePlatform],
    ["Device", attributes.deviceModel],
    ["OS", attributes.osVersion],
    ["Locale", attributes.locale],
    ["Time zone", attributes.timeZone],
    ["Architecture", attributes.architecture],
    ["Connection", attributes.connectionType],
    ["Battery", Number.isFinite(attributes.batteryPercentage) ? `${attributes.batteryPercentage}%` : ""],
  ].filter(([, value]) => value !== undefined && value !== null && String(value).length > 0);
  const metadata = rows.map(([name, value]) => `- **${name}:** ${escapeMarkdown(String(value))}`).join("\n");
  const comment = String(attributes.comment || "No written tester comment.").trim();
  const crashSection = crashLog
    ? `\n\n## Crash log\n\n\`\`\`text\n${crashLog.slice(0, MAX_CRASH_LOG_CHARACTERS)}\n\`\`\`${crashLog.length > MAX_CRASH_LOG_CHARACTERS ? "\n\nCrash log truncated to fit GitHub's issue body limit." : ""}`
    : "";
  return `${feedbackMarker(feedback.kind, feedback.id)}\n## Tester feedback\n\n${comment}\n\n## TestFlight metadata\n\n${metadata}${crashSection}\n\n_Source: App Store Connect TestFlight feedback. Copied automatically before the source submission was deleted._`;
}

export function parseDuplicateDecision(content, candidates, minimumConfidence = 0.85) {
  let decision;
  try {
    decision = JSON.parse(content);
  } catch {
    return null;
  }
  if (typeof decision.duplicate_key !== "string"
      || typeof decision.confidence !== "number"
      || decision.confidence < minimumConfidence) {
    return null;
  }
  return candidates.find((candidate) => candidate.duplicateKey === decision.duplicate_key) || null;
}

export async function runImporter(environment = process.env, dependencies = {}) {
  const fetchImpl = dependencies.fetch || fetch;
  const runGH = dependencies.runGH || defaultRunGH;
  const logger = dependencies.logger || console;
  const config = readConfiguration(environment);
  const appStoreToken = createAppStoreToken(config);
  const dispatch = parseDispatchPayload(environment.TESTFLIGHT_DISPATCH_PAYLOAD || "");
  const feedback = dispatch
    ? [await readFeedback(dispatch.feedbackType, dispatch.feedbackID, appStoreToken, fetchImpl)].filter(Boolean)
    : await listFeedback(config.appID, appStoreToken, fetchImpl);

  for (const item of feedback.sort((left, right) => String(left.attributes.createdDate).localeCompare(String(right.attributes.createdDate)))) {
    await processFeedback(item, { config, appStoreToken, fetchImpl, runGH, logger });
  }
  logger.log(`Processed ${feedback.length} TestFlight feedback submission(s).`);
}

async function processFeedback(feedback, context) {
  const { config, appStoreToken, fetchImpl, runGH, logger } = context;
  const marker = `${EXACT_MARKER_PREFIX} ${feedback.kind}:${feedback.id}`;
  const exact = parseGHJSON(runGH([
    "issue", "list", "--repo", config.repository, "--state", "all", "--limit", "1",
    "--search", `\"${marker}\" in:body,comments`, "--json", "number,title,url",
  ]));
  if (exact.length > 0) {
    await deleteFeedback(feedback, appStoreToken, fetchImpl);
    logger.log(`Removed already-copied TestFlight ${feedback.kind} ${feedback.id}.`);
    return;
  }

  const crashLog = feedback.kind === "crash"
    ? await readCrashLog(feedback.id, appStoreToken, fetchImpl)
    : "";
  const temporaryDirectory = await mkdtemp(path.join(tmpdir(), "testflight-feedback-"));
  try {
    const attachments = feedback.kind === "screenshot"
      ? await downloadScreenshots(feedback, temporaryDirectory, fetchImpl)
      : [];
    const candidates = parseGHJSON(runGH([
      "issue", "list", "--repo", config.repository, "--state", "open", "--limit", "100",
      "--json", "number,title,url",
    ]));
    const duplicate = await findSemanticDuplicate(feedback, candidates, config, fetchImpl);
    const bodyPath = path.join(temporaryDirectory, "feedback.md");
    await writeFile(bodyPath, feedbackBody(feedback, crashLog), { mode: 0o600 });
    const attachmentArguments = attachments.flatMap((attachment) => ["--attach", attachment]);

    if (duplicate) {
      runGH(["issue", "comment", String(duplicate.number), "--repo", config.repository, "--body-file", bodyPath, ...attachmentArguments]);
      logger.log(`Appended TestFlight ${feedback.kind} ${feedback.id} to issue #${duplicate.number}.`);
    } else {
      const issueURL = runGH([
        "issue", "create", "--repo", config.repository, "--label", "bug",
        "--title", feedbackTitle(feedback), "--body-file", bodyPath, ...attachmentArguments,
      ]).trim();
      if (!/^https:\/\/github\.com\//.test(issueURL)) {
        throw new Error("GitHub CLI did not return the created issue URL.");
      }
      logger.log(`Created ${issueURL} from TestFlight ${feedback.kind} ${feedback.id}.`);
    }
    await deleteFeedback(feedback, appStoreToken, fetchImpl);
  } finally {
    await rm(temporaryDirectory, { recursive: true, force: true });
  }
}

async function listFeedback(appID, token, fetchImpl) {
  const all = [];
  for (const kind of ["screenshot", "crash"]) {
    const resource = resourceFor(kind);
    let next = `${APP_STORE_API}/v1/apps/${encodeURIComponent(appID)}/${resource}?limit=200&sort=createdDate`;
    while (next) {
      const response = await appStoreRequest(next, token, fetchImpl);
      for (const item of response.data || []) all.push(normalizeFeedback(item, kind));
      next = response.links?.next || "";
      if (next && new URL(next).origin !== APP_STORE_API) throw new Error("App Store Connect returned an unsafe pagination URL.");
    }
  }
  return all;
}

async function readFeedback(kind, id, token, fetchImpl) {
  const url = `${APP_STORE_API}/v1/${resourceFor(kind)}/${encodeURIComponent(id)}`;
  const response = await appStoreRequest(url, token, fetchImpl, true);
  return response ? normalizeFeedback(response.data, kind) : null;
}

function normalizeFeedback(item, kind) {
  if (!item || !/^[A-Za-z0-9_-]{1,200}$/.test(item.id || "")) {
    throw new Error("App Store Connect returned an invalid feedback identifier.");
  }
  return { id: item.id, kind, attributes: item.attributes || {} };
}

async function readCrashLog(id, token, fetchImpl) {
  const response = await appStoreRequest(`${APP_STORE_API}/v1/betaFeedbackCrashSubmissions/${encodeURIComponent(id)}/crashLog`, token, fetchImpl);
  return String(response.data?.attributes?.logText || "");
}

async function downloadScreenshots(feedback, directory, fetchImpl) {
  const screenshots = Array.isArray(feedback.attributes.screenshots) ? feedback.attributes.screenshots.slice(0, MAX_SCREENSHOTS) : [];
  if (screenshots.length === 0) throw new Error(`TestFlight screenshot ${feedback.id} did not include an image.`);
  const paths = [];
  for (let index = 0; index < screenshots.length; index += 1) {
    const url = new URL(screenshots[index].url);
    if (url.protocol !== "https:") throw new Error("TestFlight returned an unsafe screenshot URL.");
    const response = await fetchImpl(url, { redirect: "error", signal: AbortSignal.timeout(30_000) });
    if (!response.ok) throw new Error(`TestFlight screenshot download failed (${response.status}).`);
    const declaredLength = Number(response.headers.get("content-length") || 0);
    if (declaredLength > MAX_SCREENSHOT_BYTES) throw new Error("TestFlight screenshot exceeds the attachment size limit.");
    const bytes = new Uint8Array(await response.arrayBuffer());
    if (bytes.byteLength > MAX_SCREENSHOT_BYTES) throw new Error("TestFlight screenshot exceeds the attachment size limit.");
    const extension = imageExtension(response.headers.get("content-type"));
    const destination = path.join(directory, `testflight-${feedback.id}-${index + 1}.${extension}`);
    await writeFile(destination, bytes, { mode: 0o600 });
    paths.push(destination);
  }
  return paths;
}

async function findSemanticDuplicate(feedback, candidates, config, fetchImpl) {
  if (candidates.length === 0) return null;
  const keyedCandidates = candidates.map((candidate, index) => ({
    ...candidate,
    duplicateKey: `ISSUE_${alphabeticKey(index)}`,
  }));
  const prompt = {
    feedback: {
      type: feedback.kind,
      comment: String(feedback.attributes.comment || "").slice(0, 4_000),
      device: feedback.attributes.deviceModel || null,
      os: feedback.attributes.osVersion || null,
    },
    open_issues: keyedCandidates.map(({ duplicateKey, title }) => ({ key: duplicateKey, title })),
  };
  const response = await fetchImpl(config.openRouterEndpoint, {
    method: "POST",
    headers: { "Authorization": `Bearer ${config.openRouterKey}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      model: config.openRouterModel,
      temperature: 0,
      max_tokens: 300,
      messages: [
        { role: "system", content: "Identify whether TestFlight feedback is clearly the same defect as one open GitHub issue. Prefer null when uncertain. Return only JSON." },
        { role: "user", content: JSON.stringify(prompt) },
      ],
      response_format: {
        type: "json_schema",
        json_schema: {
          name: "testflight_duplicate",
          strict: true,
          schema: {
            type: "object",
            properties: {
              duplicate_key: { anyOf: [{ type: "string", enum: keyedCandidates.map((candidate) => candidate.duplicateKey) }, { type: "null" }] },
              confidence: { type: "number", minimum: 0, maximum: 1 },
              reason: { type: "string" },
            },
            required: ["duplicate_key", "confidence", "reason"],
            additionalProperties: false,
          },
        },
      },
    }),
    signal: AbortSignal.timeout(30_000),
  });
  if (!response.ok) throw new Error(`Duplicate classification failed (${response.status}).`);
  const result = await response.json();
  return parseDuplicateDecision(result.choices?.[0]?.message?.content || "", keyedCandidates, config.duplicateConfidence);
}

async function deleteFeedback(feedback, token, fetchImpl) {
  const url = `${APP_STORE_API}/v1/${resourceFor(feedback.kind)}/${encodeURIComponent(feedback.id)}`;
  const response = await fetchImpl(url, { method: "DELETE", headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(30_000) });
  if (response.status !== 204 && response.status !== 404) throw new Error(`App Store Connect feedback deletion failed (${response.status}).`);
}

async function appStoreRequest(url, token, fetchImpl, allowNotFound = false) {
  const parsed = new URL(url);
  if (parsed.origin !== APP_STORE_API) throw new Error("Refusing to send App Store credentials to an unexpected host.");
  const response = await fetchImpl(parsed, { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(30_000) });
  if (allowNotFound && response.status === 404) return null;
  if (!response.ok) throw new Error(`App Store Connect request failed (${response.status}).`);
  return response.json();
}

function readConfiguration(environment) {
  const config = {
    issuerID: environment.APP_STORE_CONNECT_ISSUER_ID,
    keyID: environment.APP_STORE_CONNECT_KEY_ID,
    privateKey: environment.APP_STORE_CONNECT_PRIVATE_KEY,
    appID: environment.APP_STORE_CONNECT_APP_ID,
    repository: environment.GITHUB_REPOSITORY,
    openRouterKey: environment.OPENROUTER_TESTFLIGHT_API_KEY,
    openRouterEndpoint: environment.OPENROUTER_TESTFLIGHT_ENDPOINT || OPENROUTER_API,
    openRouterModel: environment.OPENROUTER_TESTFLIGHT_MODEL || "google/gemini-3.6-flash",
    duplicateConfidence: Number(environment.TESTFLIGHT_DUPLICATE_CONFIDENCE || "0.85"),
  };
  for (const [name, value] of [
    ["APP_STORE_CONNECT_APP_ID", config.appID],
    ["GITHUB_REPOSITORY", config.repository],
    ["OPENROUTER_TESTFLIGHT_API_KEY", config.openRouterKey],
  ]) requireText(value, name);
  if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(config.repository)) throw new Error("GITHUB_REPOSITORY is invalid.");
  if (!Number.isFinite(config.duplicateConfidence) || config.duplicateConfidence < 0.5 || config.duplicateConfidence > 1) {
    throw new Error("TESTFLIGHT_DUPLICATE_CONFIDENCE must be between 0.5 and 1.");
  }
  return config;
}

function defaultRunGH(arguments_) {
  return execFileSync("gh", arguments_, { encoding: "utf8", stdio: ["ignore", "pipe", "inherit"] });
}

function parseGHJSON(output) {
  const value = JSON.parse(output);
  if (!Array.isArray(value)) throw new Error("GitHub CLI returned invalid JSON.");
  return value;
}

function resourceFor(kind) {
  return kind === "screenshot" ? "betaFeedbackScreenshotSubmissions" : "betaFeedbackCrashSubmissions";
}

function imageExtension(contentType) {
  const normalized = String(contentType || "").split(";", 1)[0].trim().toLowerCase();
  const extensions = { "image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp" };
  const extension = extensions[normalized];
  if (!extension) throw new Error(`Unsupported TestFlight screenshot content type: ${normalized || "missing"}.`);
  return extension;
}

function alphabeticKey(index) {
  let value = index + 1;
  let result = "";
  while (value > 0) {
    value -= 1;
    result = String.fromCharCode(65 + (value % 26)) + result;
    value = Math.floor(value / 26);
  }
  return result;
}

function escapeMarkdown(value) {
  return value.replace(/[\\`*_{}[\]()<>#+.!|>-]/g, "\\$&");
}

function requireText(value, name) {
  if (typeof value !== "string" || value.trim().length === 0) throw new Error(`${name} is required.`);
}

function base64url(value) {
  return Buffer.from(value).toString("base64url");
}

function isMain(url) {
  return process.argv[1] && fileURLToPath(url) === path.resolve(process.argv[1]);
}

if (isMain(import.meta.url)) {
  runImporter().catch((error) => {
    console.error(error instanceof Error ? error.message : "TestFlight import failed.");
    process.exitCode = 1;
  });
}
