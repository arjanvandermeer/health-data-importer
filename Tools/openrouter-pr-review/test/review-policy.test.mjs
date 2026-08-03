import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { OpenRouterClient } from "../src/openrouter-client.mjs";
import { issueActivity, shouldReopenIssue } from "../src/issue-policy.mjs";
import {
  determineDecision,
  extractIssueNumbers,
  formatReviewBody,
  normalizeModelReview,
  prepareDiff,
  reviewMarker,
  reviewedDecisionForSHA,
  truncateText,
} from "../src/review-policy.mjs";

const headSHA = "a".repeat(40);

test("extractIssueNumbers requires explicit issue relationships", () => {
  const body = `Fixes #34\nSee https://github.com/arjanvandermeer/health-data-importer/issues/12\nUnrelated #99`;
  assert.deepEqual(
    extractIssueNumbers(body, "arjanvandermeer/health-data-importer"),
    [12, 34]
  );
});

test("review markers deduplicate only the exact head SHA", () => {
  const reviews = [{ body: `Approved\n\n${reviewMarker(headSHA, "APPROVE")}` }];
  assert.equal(reviewedDecisionForSHA(reviews, headSHA), "APPROVE");
  assert.equal(reviewedDecisionForSHA(reviews, "b".repeat(40)), null);
});

test("dismissed reviews do not prevent a corrected infrastructure rerun", () => {
  const reviews = [{
    body: reviewMarker(headSHA, "REQUEST_CHANGES"),
    state: "DISMISSED",
  }];
  assert.equal(reviewedDecisionForSHA(reviews, headSHA), null);
});

test("deterministic policy rejects a model approval when CI fails", () => {
  const result = determineDecision({
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "failure" }],
    issueNumbers: [34],
    diffTruncated: false,
  });
  assert.equal(result.decision, "REQUEST_CHANGES");
  assert.match(result.deterministicBlockers[0], /quality/);
});

test("deterministic policy rejects missing issue linkage and incomplete diffs", () => {
  const result = determineDecision({
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "success" }],
    issueNumbers: [],
    diffTruncated: true,
  });
  assert.equal(result.decision, "REQUEST_CHANGES");
  assert.equal(result.deterministicBlockers.length, 2);
});

test("deterministic policy approves only a clean model review and successful checks", () => {
  const result = determineDecision({
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "success" }],
    issueNumbers: [34],
    diffTruncated: false,
  });
  assert.deepEqual(result, { decision: "APPROVE", deterministicBlockers: [] });
});

test("normalization rejects malformed findings", () => {
  assert.throws(
    () => normalizeModelReview({ ...validReview(), findings: [{ severity: "urgent" }] }),
    /unsupported severity/
  );
});

test("request changes body starts with REJECTED and records the exact SHA", () => {
  const body = formatReviewBody({
    decision: "REQUEST_CHANGES",
    headSHA,
    model: "openrouter/auto",
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "failure", url: null }],
    deterministicBlockers: ["Required check failed."],
  });
  assert.ok(body.startsWith("REJECTED\n"));
  assert.match(body, new RegExp(reviewMarker(headSHA, "REQUEST_CHANGES")));
  assert.match(body, /never merges or modifies/);
});

test("truncation is explicit and cannot result in approval", () => {
  const result = truncateText("123456", 4);
  assert.equal(result.truncated, true);
  assert.match(result.text, /DIFF TRUNCATED/);
});

test("diff completeness is checked independently of its character limit", () => {
  const complete = prepareDiff("diff --git a/a b/a\ndiff --git a/b b/b\n", 2, 1_000);
  assert.equal(complete.truncated, false);
  assert.equal(complete.returnedFileCount, 2);

  const incomplete = prepareDiff("diff --git a/a b/a\n", 2, 1_000);
  assert.equal(incomplete.truncated, true);
  assert.match(incomplete.text, /DIFF INCOMPLETE/);
});

test("OpenRouter request uses strict structured output and reports the routed model", async () => {
  let requestBody;
  const client = new OpenRouterClient({
    endpoint: "https://openrouter.example/v1/chat/completions",
    apiKey: "test-key",
    model: "openrouter/auto",
    repository: "owner/repository",
    fetchImplementation: async (_url, request) => {
      requestBody = JSON.parse(request.body);
      return Response.json({
        model: "provider/review-model",
        choices: [{ message: { content: JSON.stringify(validReview()) } }],
      });
    },
  });

  const result = await client.review({ diff: "untrusted" });

  assert.equal(requestBody.model, "openrouter/auto");
  assert.equal(requestBody.response_format.type, "json_schema");
  assert.equal(requestBody.response_format.json_schema.strict, true);
  assert.equal(requestBody.provider.require_parameters, true);
  assert.equal(result.model, "provider/review-model");
  assert.equal(result.review.decision, "APPROVE");
});

test("OpenRouter does not retry permanent client errors", async () => {
  let attempts = 0;
  const client = new OpenRouterClient({
    endpoint: "https://openrouter.example/v1/chat/completions",
    apiKey: "test-key",
    model: "openrouter/auto",
    repository: "owner/repository",
    fetchImplementation: async () => {
      attempts += 1;
      return new Response("invalid request", { status: 400 });
    },
  });

  await assert.rejects(() => client.review({ diff: "untrusted" }), /HTTP 400/);
  assert.equal(attempts, 1);
});

test("workflow isolates untrusted validation from the privileged reviewer", async () => {
  const workflow = await readFile(
    new URL("../../../.github/workflows/openrouter-pr-review.yml", import.meta.url),
    "utf8"
  );
  assert.match(workflow, /pull_request_target:/);
  const validate = workflow.slice(workflow.indexOf("  validate:"), workflow.indexOf("  review:"));
  const review = workflow.slice(workflow.indexOf("  review:"));
  assert.match(validate, /name: PR review preflight/);
  assert.match(validate, /permissions:\n      contents: read/);
  assert.match(validate, /ref: \$\{\{ needs\.prepare\.outputs\.head_sha \}\}/);
  assert.match(validate, /path: candidate/);
  assert.match(validate, /ref: \$\{\{ github\.event\.repository\.default_branch \}\}/);
  assert.match(validate, /path: trusted/);
  assert.match(validate, /QUALITY_PROJECT_ROOT: \$\{\{ github\.workspace \}\}\/candidate/);
  assert.match(validate, /run: \.\/trusted\/scripts\/quality-gate\.sh/);
  assert.match(validate, /persist-credentials: false/);
  assert.doesNotMatch(validate, /OPENROUTER|pull-requests: write|issues: write/);
  assert.match(review, /ref: \$\{\{ github\.event\.repository\.default_branch \}\}/);
  assert.match(review, /OPENROUTER_API_KEY/);
  assert.doesNotMatch(review, /ref: \$\{\{ needs\.prepare\.outputs\.head_sha \}\}/);
  assert.doesNotMatch(workflow, /merge pull request|gh pr merge|git push/i);
});

test("quality gate supports a trusted script validating a separate candidate checkout", async () => {
  const gate = await readFile(
    new URL("../../../scripts/quality-gate.sh", import.meta.url),
    "utf8"
  );
  assert.match(gate, /project_root="\$\{QUALITY_PROJECT_ROOT:-\$gate_root\}"/);
  assert.match(gate, /node "\$gate_root\/scripts\/check-coverage\.mjs"/);
  assert.match(gate, /bash "\$gate_root\/scripts\/credential-scan\.sh"/);
  assert.match(gate, /npm --prefix "\$gate_root\/Tools\/openrouter-pr-review" test/);
  assert.doesNotMatch(gate, /npm --prefix Tools\/openrouter-pr-review test/);
});

test("fresh in-progress labeling prevents premature reopening", () => {
  const now = Date.parse("2026-08-03T12:00:00Z");
  const activity = issueActivity({
    issue: { created_at: "2026-01-01T00:00:00Z" },
    comments: [],
    events: [{
      event: "labeled",
      label: { name: "in progress" },
      created_at: "2026-08-02T12:00:00Z",
      actor: { login: "maintainer", type: "User" },
    }],
    commits: [],
    relatedPullRequests: [],
    inProgressLabel: "in progress",
  });
  assert.equal(shouldReopenIssue({ now, staleDays: 7, activity }), false);
});

test("stale issues reopen while related PR evidence keeps work active", () => {
  const now = Date.parse("2026-08-03T12:00:00Z");
  const base = {
    issue: { created_at: "2026-07-01T00:00:00Z" },
    comments: [{
      body: "Automated bookkeeping",
      created_at: "2026-08-03T00:00:00Z",
      user: { login: "status[bot]", type: "Bot" },
    }],
    events: [],
    commits: [],
    inProgressLabel: "in progress",
  };
  const stale = issueActivity({ ...base, relatedPullRequests: [] });
  const active = issueActivity({
    ...base,
    relatedPullRequests: [{ updated_at: "2026-07-20T00:00:00Z" }],
  });
  assert.equal(shouldReopenIssue({ now, staleDays: 7, activity: stale }), true);
  assert.equal(shouldReopenIssue({ now, staleDays: 7, activity: active }), false);
});

function validReview() {
  return {
    decision: "APPROVE",
    summary: "No blockers found.",
    reviewedAreas: ["architecture", "security", "tests"],
    findings: [],
  };
}
