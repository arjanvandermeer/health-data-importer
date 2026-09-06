import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";
import {
  createAppStoreToken,
  feedbackBody,
  feedbackMarker,
  feedbackTitle,
  parseDispatchPayload,
  parseDuplicateDecision,
  runImporter,
  redactEmailAddresses,
} from "./import-testflight-feedback.mjs";

test("App Store Connect token uses a short-lived ES256 JWT", () => {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const token = createAppStoreToken({
    issuerID: "issuer-123",
    keyID: "KEY123",
    privateKey: privateKey.export({ type: "pkcs8", format: "pem" }),
    now: 1_800_000_000_000,
  });
  const [header, payload, signature] = token.split(".");
  assert.deepEqual(JSON.parse(Buffer.from(header, "base64url")), { alg: "ES256", kid: "KEY123", typ: "JWT" });
  assert.deepEqual(JSON.parse(Buffer.from(payload, "base64url")), {
    iss: "issuer-123",
    iat: 1_800_000_000,
    exp: 1_800_000_900,
    aud: "appstoreconnect-v1",
  });
  assert.equal(Buffer.from(signature, "base64url").byteLength, 64);
});

test("repository dispatch accepts only known feedback kinds and opaque IDs", () => {
  assert.equal(parseDispatchPayload(""), null);
  assert.deepEqual(parseDispatchPayload('{"feedback_type":"screenshot","feedback_id":"abc_DEF-123"}'), {
    feedbackType: "screenshot",
    feedbackID: "abc_DEF-123",
  });
  assert.throws(() => parseDispatchPayload("{"), /valid JSON/);
  assert.throws(() => parseDispatchPayload('{"feedback_type":"other","feedback_id":"abc"}'), /invalid feedback reference/);
  assert.throws(() => parseDispatchPayload('{"feedback_type":"crash","feedback_id":"..\/secret"}'), /invalid feedback reference/);
});

test("GitHub issue content preserves TestFlight traceability and metadata", () => {
  const feedback = sampleFeedback();
  assert.equal(feedbackMarker("screenshot", "feedback-123"), "<!-- TestFlight feedback ID: screenshot:feedback-123 -->");
  assert.equal(feedbackTitle(feedback), "[TestFlight feedback] Save button is unresponsive");
  const body = feedbackBody(feedback);
  assert.match(body, /TestFlight feedback ID: screenshot:feedback-123/);
  assert.match(body, /Save button is unresponsive/);
  assert.match(body, /iPhone 17/);
  assert.doesNotMatch(body, /Tester email|tester@/);
  assert.match(body, /source submission remains in TestFlight/);
});

test("email redaction handles plain and Markdown-escaped addresses without changing diagnostic text", () => {
  for (const address of ["Tester+ios@example.com", "first.last@sub.example.co.uk", "tester@example\\.com", "first\\.last@sub\\.example\\.com"]) {
    assert.equal(redactEmailAddresses(`Contact ${address}; error 401.`), "Contact [email removed]; error 401.");
  }
  assert.equal(redactEmailAddresses("@MainActor error 401; build 52"), "@MainActor error 401; build 52");
});

test("published titles, comments, metadata and crash logs omit email addresses before truncation", () => {
  const feedback = sampleFeedback();
  feedback.attributes.comment = `Failure for ${"a".repeat(130)}@example.com`;
  feedback.attributes.deviceModel = "device@example.com";
  const title = feedbackTitle(feedback);
  const body = feedbackBody(feedback, "Crash for crash@example.com: error 401");
  assert.equal(title, "[TestFlight feedback] Failure for [email removed]");
  assert.doesNotMatch(body, /@|Tester email/);
  assert.match(body, /error 401/);
  assert.match(body, /TestFlight feedback ID: screenshot:feedback-123/);
  assert.equal(feedback.attributes.email, "tester@example.com");
});

test("long crash logs are bounded and explicitly marked as truncated", () => {
  const feedback = { ...sampleFeedback(), kind: "crash" };
  const body = feedbackBody(feedback, "x".repeat(50_000));
  assert.match(body, /## Crash log/);
  assert.match(body, /Crash log truncated/);
  assert.ok(body.length < 60_000);
});

test("semantic duplicate decisions require a known issue and high confidence", () => {
  const candidates = [{ number: 42, duplicateKey: "ISSUE_A", title: "Save broken", url: "https://github.test/42" }];
  assert.deepEqual(parseDuplicateDecision('{"duplicate_key":"ISSUE_A","confidence":0.91,"reason":"same"}', candidates), candidates[0]);
  assert.equal(parseDuplicateDecision('{"duplicate_key":"ISSUE_A","confidence":0.5,"reason":"maybe"}', candidates), null);
  assert.equal(parseDuplicateDecision('{"duplicate_key":"ISSUE_B","confidence":1,"reason":"unknown"}', candidates), null);
  assert.equal(parseDuplicateDecision("not json", candidates), null);
  assert.equal(parseDuplicateDecision('{"duplicate_key":null,"confidence":1,"reason":"none"}', candidates), null);
});

test("workflow has webhook, daily recovery, manual triggers, and least privilege", async () => {
  const workflow = await readFile(new URL("../.github/workflows/testflight-feedback.yml", import.meta.url), "utf8");
  assert.match(workflow, /repository_dispatch:/);
  assert.match(workflow, /types: \[testflight_feedback\]/);
  assert.match(workflow, /schedule:/);
  assert.match(workflow, /workflow_dispatch:/);
  assert.match(workflow, /contents: read/);
  assert.doesNotMatch(workflow, /issues: write/);
  assert.doesNotMatch(workflow, /runs-on: macos/);
  assert.doesNotMatch(workflow, /xcodebuild|quality-gate/);
  assert.match(workflow, /APP_STORE_CONNECT_PRIVATE_KEY: \$\{\{ secrets\./);
  assert.match(workflow, /GH_TOKEN: \$\{\{ secrets\.TESTFLIGHT_ATTACHMENT_TOKEN \}\}/);
  assert.doesNotMatch(workflow, /secrets\.GITHUB_/);
  assert.match(workflow, /OPENROUTER_TESTFLIGHT_API_KEY: \$\{\{ secrets\.OPENROUTER_GITHUBPR_APIKEY_NOFILTERING \}\}/);
  assert.match(workflow, /gh_2\.99\.0_linux_amd64\.tar\.gz/);
  assert.match(workflow, /ed4960225d2833e04a61590d9fa2b5773d147f3aa375459e5466a40c102f3832/);
  assert.match(workflow, /node scripts\/import-testflight-feedback\.mjs/);
});

test("successful issue attachment never deletes TestFlight feedback", async () => {
  const calls = [];
  const runGH = (arguments_) => {
    calls.push(["gh", ...arguments_]);
    if (arguments_[1] === "list") return "[]";
    assert.ok(arguments_.includes("--attach"));
    return "https://github.com/example/project/issues/7\n";
  };
  await runImporter(testEnvironment(), {
    runGH,
    logger: { log() {} },
    fetch: async (url, options = {}) => {
      const value = String(url);
      calls.push([options.method || "GET", value]);
      if (value.includes("betaFeedbackScreenshotSubmissions/feedback-123")) {
        return jsonResponse({ data: { ...sampleFeedback(), type: "betaFeedbackScreenshotSubmissions" } });
      }
      if (value === "https://images.apple.test/feedback.png") {
        return new Response(new Uint8Array([137, 80, 78, 71]), { headers: { "Content-Type": "image/png" } });
      }
      throw new Error(`unexpected fetch ${value}`);
    },
  });
  const createIndex = calls.findIndex((call) => call[0] === "gh" && call[2] === "create");
  const deleteIndex = calls.findIndex((call) => call[0] === "DELETE");
  const exactSearch = calls.find((call) => call[0] === "gh" && call.includes("--search"));
  assert.ok(createIndex >= 0);
  assert.equal(deleteIndex, -1);
  assert.match(exactSearch[exactSearch.indexOf("--search") + 1], /in:body,comments/);
});

test("daily sweep skips an existing marker and imports the rest of the backlog without deletion", async () => {
  const methods = [];
  const createdTitles = [];
  const environment = { ...testEnvironment(), TESTFLIGHT_DISPATCH_PAYLOAD: "" };
  await runImporter(environment, {
    logger: { log() {} },
    runGH(arguments_) {
      if (arguments_[1] === "list" && arguments_.includes("--search")) {
        const search = arguments_[arguments_.indexOf("--search") + 1];
        return search.includes("feedback-old")
          ? '[{"number":7,"title":"Already copied","url":"https://github.test/7"}]'
          : "[]";
      }
      if (arguments_[1] === "list") return "[]";
      if (arguments_[1] === "create") {
        createdTitles.push(arguments_[arguments_.indexOf("--title") + 1]);
        return "https://github.com/example/project/issues/8\n";
      }
      throw new Error(`unexpected gh call ${arguments_.join(" ")}`);
    },
    fetch: async (url, options = {}) => {
      methods.push(options.method || "GET");
      const value = String(url);
      if (value.includes("/apps/app-123/betaFeedbackScreenshotSubmissions")) {
        return jsonResponse({ data: [
          { ...sampleFeedback(), id: "feedback-old", type: "betaFeedbackScreenshotSubmissions" },
          { ...sampleFeedback(), id: "feedback-new", type: "betaFeedbackScreenshotSubmissions" },
        ] });
      }
      if (value.includes("/apps/app-123/betaFeedbackCrashSubmissions")) return jsonResponse({ data: [] });
      if (value === "https://images.apple.test/feedback.png") {
        return new Response(new Uint8Array([137, 80, 78, 71]), { headers: { "Content-Type": "image/png" } });
      }
      throw new Error(`unexpected fetch ${value}`);
    },
  });
  assert.deepEqual(createdTitles, ["[TestFlight feedback] Save button is unresponsive"]);
  assert.doesNotMatch(methods.join(","), /DELETE/);
});

test("failed GitHub creation retains TestFlight feedback for retry", async () => {
  let deleted = false;
  await assert.rejects(() => runImporter(testEnvironment(), {
    logger: { log() {} },
    runGH(arguments_) {
      if (arguments_[1] === "list") return "[]";
      throw new Error("GitHub unavailable");
    },
    fetch: async (url, options = {}) => {
      const value = String(url);
      if (options.method === "DELETE") {
        deleted = true;
        return new Response(null, { status: 204 });
      }
      if (value.includes("betaFeedbackScreenshotSubmissions/feedback-123")) {
        return jsonResponse({ data: { ...sampleFeedback(), type: "betaFeedbackScreenshotSubmissions" } });
      }
      if (value === "https://images.apple.test/feedback.png") {
        return new Response(new Uint8Array([137, 80, 78, 71]), { headers: { "Content-Type": "image/png" } });
      }
      throw new Error(`unexpected fetch ${value}`);
    },
  }), /GitHub unavailable/);
  assert.equal(deleted, false);
});

test("duplicate classifier uses alphabetic handles and appends to its resolved issue", async () => {
  let issueListCalls = 0;
  let classifierBody;
  let commentArguments;
  await runImporter(testEnvironment(), {
    logger: { log() {} },
    runGH(arguments_) {
      if (arguments_[1] === "list") {
        issueListCalls += 1;
        return issueListCalls === 1 ? "[]" : '[{"number":42,"title":"Save is broken for candidate@example.com","url":"https://github.test/42"}]';
      }
      commentArguments = arguments_;
      return "https://github.test/42#issuecomment-1";
    },
    fetch: async (url, options = {}) => {
      const value = String(url);
      if (value.includes("betaFeedbackScreenshotSubmissions/feedback-123")) {
        const feedback = sampleFeedback();
        feedback.attributes.comment = "Save is broken for feedback@example.com";
        feedback.attributes.deviceModel = "device@example.com";
        feedback.attributes.osVersion = "os@example.com";
        return jsonResponse({ data: { ...feedback, type: "betaFeedbackScreenshotSubmissions" } });
      }
      if (value === "https://images.apple.test/feedback.png") {
        return new Response(new Uint8Array([137, 80, 78, 71]), { headers: { "Content-Type": "image/png" } });
      }
      if (value === "https://openrouter.ai/api/v1/chat/completions") {
        classifierBody = JSON.parse(options.body);
        return jsonResponse({ choices: [{ message: { content: '{"duplicate_key":"ISSUE_A","confidence":0.95,"reason":"same save defect"}' } }] });
      }
      throw new Error(`unexpected fetch ${value}`);
    },
  });
  const classifierPrompt = classifierBody.messages[1].content;
  assert.match(classifierPrompt, /ISSUE_A/);
  assert.doesNotMatch(classifierPrompt, /"number":42/);
  assert.doesNotMatch(classifierPrompt, /@/);
  assert.match(classifierPrompt, /\[email removed\]/);
  assert.deepEqual(commentArguments.slice(0, 3), ["issue", "comment", "42"]);
  assert.ok(commentArguments.includes("--attach"));
});

function sampleFeedback() {
  return {
    id: "feedback-123",
    kind: "screenshot",
    attributes: {
      comment: "Save button is unresponsive",
      createdDate: "2026-09-06T10:00:00Z",
      email: "tester@example.com",
      buildBundleId: "com.example.health",
      appPlatform: "IOS",
      deviceModel: "iPhone 17",
      osVersion: "26.0",
      locale: "en-GB",
      timeZone: "Europe/London",
      architecture: "arm64",
      connectionType: "WIFI",
      batteryPercentage: 80,
      screenshots: [{ url: "https://images.apple.test/feedback.png" }],
    },
  };
}

function testEnvironment() {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  return {
    APP_STORE_CONNECT_APP_ID: "app-123",
    APP_STORE_CONNECT_ISSUER_ID: "issuer-123",
    APP_STORE_CONNECT_KEY_ID: "KEY123",
    APP_STORE_CONNECT_PRIVATE_KEY: privateKey.export({ type: "pkcs8", format: "pem" }),
    GITHUB_REPOSITORY: "example/project",
    OPENROUTER_TESTFLIGHT_API_KEY: "openrouter-test-key",
    TESTFLIGHT_DISPATCH_PAYLOAD: '{"feedback_type":"screenshot","feedback_id":"feedback-123"}',
  };
}

function jsonResponse(value) {
  return new Response(JSON.stringify(value), { headers: { "Content-Type": "application/json" } });
}
