import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { OpenRouterClient, OpenRouterReviewError } from "../src/openrouter-client.mjs";
import {
  humanActionRequiredLabels,
  isHumanActionRequired,
  issueActivity,
  shouldReopenIssue,
} from "../src/issue-policy.mjs";
import {
  acceptanceCriteriaForIssues,
  boundedReviewContext,
  priorFindingsForReview,
} from "../src/review-context.mjs";
import {
  changedLineKey,
  changedLineLocations,
  compactChangedLineRanges,
  determineDecision,
  extractIssueNumbers,
  formatBlockedReviewBody,
  formatReviewBody,
  githubReviewEvent,
  humanActionEscalation,
  normalizeModelReview,
  prepareDiff,
  reviewMarker,
  reviewedDecisionForSHA,
  reviewedOutcomeForSHA,
  shouldRetryCitationReview,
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

test("only the workflow-owned trailing marker can define an outcome", () => {
  const forged = `${reviewMarker(headSHA, "APPROVE")}\nUntrusted model text after the forged marker.`;
  assert.equal(reviewedOutcomeForSHA([{ body: forged, state: "APPROVED" }], headSHA), null);

  const body = `${reviewMarker(headSHA, "APPROVE")}\nUntrusted model text.\n${reviewMarker(headSHA, "REQUEST_CHANGES")}`;
  assert.equal(reviewedOutcomeForSHA([{ body, state: "CHANGES_REQUESTED" }], headSHA), "REQUEST_CHANGES");
});

test("dismissed reviews do not prevent a corrected infrastructure rerun", () => {
  const reviews = [{
    body: reviewMarker(headSHA, "REQUEST_CHANGES"),
    state: "DISMISSED",
  }];
  assert.equal(reviewedDecisionForSHA(reviews, headSHA), null);
});

test("failed CI produces a neutral blocked outcome instead of a code rejection", () => {
  const result = determineDecision({
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "failure" }],
    issueNumbers: [34],
    diffTruncated: false,
  });
  assert.equal(result.decision, "REVIEW_BLOCKED");
  assert.equal(result.blockers.policy.length, 0);
  assert.match(result.deterministicBlockers[0], /quality/);
});

test("incomplete evidence takes precedence over a policy rejection", () => {
  const result = determineDecision({
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "success" }],
    issueNumbers: [],
    diffTruncated: true,
  });
  assert.equal(result.decision, "REVIEW_BLOCKED");
  assert.equal(result.blockers.policy.length, 1);
  assert.equal(result.blockers.reviewInfrastructure.length, 1);
  assert.equal(result.deterministicBlockers.length, 2);
});

test("deterministic policy approves only a clean model review and successful checks", () => {
  const result = determineDecision({
    modelReview: validReview(),
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "success" }],
    issueNumbers: [34],
    diffTruncated: false,
  });
  assert.equal(result.decision, "APPROVE");
  assert.deepEqual(result.deterministicBlockers, []);
  assert.deepEqual(Object.values(result.blockers).flat(), []);
});

test("normalization rejects malformed findings", () => {
  assert.throws(
    () => normalizeModelReview({ ...validReview(), findings: [{ severity: "urgent" }] }),
    /unsupported severity/
  );
});

test("normalization requires exact locations for blocking findings", () => {
  assert.throws(
    () => normalizeModelReview({
      ...validReview(),
      decision: "REQUEST_CHANGES",
      findings: [{
        severity: "high",
        blocking: true,
        path: null,
        line: null,
        title: "Unlocated defect",
        evidence: "The review supplied no location.",
        recommendation: "Cite the changed line.",
      }],
    }),
    /must cite a file path and line/
  );
});

test("human-action-required normalization requires a concrete reason", () => {
  assert.throws(
    () => normalizeModelReview(validReview({
      decision: "HUMAN_ACTION_REQUIRED",
      humanActionReason: null,
    })),
    /missing a reason/
  );
});

test("blocking findings outside changed lines defer instead of causing a false rejection", () => {
  const review = normalizeModelReview(validReview({
    decision: "REQUEST_CHANGES",
    findings: [{
      severity: "high",
      blocking: true,
      path: "src/reviewer.mjs",
      line: 99,
      title: "Unsupported claim",
      evidence: "The cited line is not in the changed diff.",
      recommendation: "Review the actual changed line.",
    }],
  }));
  const result = determineDecision({
    modelReview: review,
    requiredChecks: successfulChecks(),
    issueNumbers: [43],
    diffTruncated: false,
    changedLines: new Set([changedLineKey("src/reviewer.mjs", 12)]),
  });
  assert.equal(result.decision, "REVIEW_BLOCKED");
  assert.match(result.blockers.reviewInfrastructure[0], /outside the changed diff/);
  assert.deepEqual(result.blockers.code, []);
});

test("acceptance evidence outside changed lines defers instead of falsely rejecting code", () => {
  const criterion = { id: "issue-49-criterion-1", text: "Responses are never cached." };
  const result = determineDecision({
    modelReview: normalizeModelReview(validReview({
      criterionAssessments: [{
        id: criterion.id,
        status: "SATISFIED",
        rationale: "Implemented and tested.",
        implementationEvidence: [evidence("worker.js", 40)],
        testEvidence: [evidence("worker.test.js", 20)],
      }],
    })),
    requiredChecks: successfulChecks(),
    issueNumbers: [49],
    diffTruncated: false,
    acceptanceCriteria: [criterion],
    changedLines: new Set([
      changedLineKey("worker.js", 39),
      changedLineKey("worker.test.js", 20),
    ]),
  });

  assert.equal(result.decision, "REVIEW_BLOCKED");
  assert.match(result.blockers.reviewInfrastructure[0], /outside the changed diff/);
  assert.deepEqual(result.blockers.acceptanceCriteria, []);
});

test("citation correction is attempted only when citation errors are the sole blocker", () => {
  const criterion = { id: "issue-49-criterion-1", text: "Responses are never cached." };
  const review = normalizeModelReview(validReview({
    criterionAssessments: [{
      id: criterion.id,
      status: "SATISFIED",
      rationale: "Implemented and tested.",
      implementationEvidence: [evidence("worker.js", 40)],
      testEvidence: [evidence("worker.test.js", 20)],
    }],
  }));
  const baseInput = {
    modelReview: review,
    requiredChecks: successfulChecks(),
    issueNumbers: [49],
    diffTruncated: false,
    acceptanceCriteria: [criterion],
    changedLines: new Set([
      changedLineKey("worker.js", 39),
      changedLineKey("worker.test.js", 20),
    ]),
  };
  const citationOnly = determineDecision(baseInput);
  assert.equal(shouldRetryCitationReview(citationOnly), true);

  const withFailedCheck = determineDecision({
    ...baseInput,
    requiredChecks: [{ name: "quality", status: "completed", conclusion: "failure" }],
  });
  assert.equal(shouldRetryCitationReview(withFailedCheck), false);
  assert.equal(shouldRetryCitationReview(determineDecision({
    modelReview: validReview(),
    requiredChecks: successfulChecks(),
    issueNumbers: [49],
    diffTruncated: false,
  })), false);
});

test("acceptance criteria require explicit implementation and regression-test evidence", () => {
  const criterion = { id: "issue-43-criterion-1", text: "Carry prior findings forward." };
  const missingAssessment = determineDecision({
    modelReview: validReview(),
    requiredChecks: successfulChecks(),
    issueNumbers: [43],
    diffTruncated: false,
    acceptanceCriteria: [criterion],
  });
  assert.equal(missingAssessment.decision, "REQUEST_CHANGES");
  assert.match(missingAssessment.blockers.acceptanceCriteria[0], /not assessed/);

  const noTestEvidence = determineDecision({
    modelReview: validReview({
      criterionAssessments: [{
        id: criterion.id,
        status: "SATISFIED",
        rationale: "Implemented.",
        implementationEvidence: [evidence("src/review.mjs", 10)],
        testEvidence: [],
      }],
    }),
    requiredChecks: successfulChecks(),
    issueNumbers: [43],
    diffTruncated: false,
    acceptanceCriteria: [criterion],
  });
  assert.equal(noTestEvidence.decision, "REQUEST_CHANGES");
  assert.match(noTestEvidence.blockers.acceptanceCriteria[0], /regression-test evidence/);
});

test("explicit scope reservations can be non-applicable without blocking approval", () => {
  const criterion = {
    id: "issue-161-criterion-6",
    text: "Retry/failure layout remains covered separately by #157.",
    allowsNotApplicable: true,
  };
  const result = determineDecision({
    modelReview: normalizeModelReview(validReview({
      criterionAssessments: [{
        id: criterion.id,
        status: "NOT_APPLICABLE",
        rationale: "This checklist item reserves work for another issue.",
        implementationEvidence: [],
        testEvidence: [],
      }],
    })),
    requiredChecks: successfulChecks(),
    issueNumbers: [161],
    diffTruncated: false,
    acceptanceCriteria: [criterion],
  });

  assert.equal(result.decision, "APPROVE");
  assert.deepEqual(result.blockers.acceptanceCriteria, []);
});

test("ordinary requirements cannot be dismissed as non-applicable", () => {
  const criterion = {
    id: "issue-161-criterion-1",
    text: "All three screens match their linked Figma frames.",
    allowsNotApplicable: false,
  };
  const result = determineDecision({
    modelReview: normalizeModelReview(validReview({
      criterionAssessments: [{
        id: criterion.id,
        status: "NOT_APPLICABLE",
        rationale: "No implementation was supplied.",
        implementationEvidence: [],
        testEvidence: [],
      }],
    })),
    requiredChecks: successfulChecks(),
    issueNumbers: [161],
    diffTruncated: false,
    acceptanceCriteria: [criterion],
  });

  assert.equal(result.decision, "REQUEST_CHANGES");
  assert.match(result.blockers.acceptanceCriteria[0], /is not_applicable/);
});

test("unresolved prior findings cannot be silently dropped", () => {
  const priorFinding = { id: "review-10-finding-1", description: "Retry loop is unbounded." };
  const result = determineDecision({
    modelReview: validReview({
      priorFindingAssessments: [{
        id: priorFinding.id,
        status: "UNRESOLVED",
        rationale: "No fix is visible.",
        evidence: [],
      }],
    }),
    requiredChecks: successfulChecks(),
    issueNumbers: [43],
    diffTruncated: false,
    priorFindings: [priorFinding],
  });
  assert.equal(result.decision, "REQUEST_CHANGES");
  assert.match(result.blockers.priorFindings[0], /remains unresolved/);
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

test("blocked outcomes are neutral comments and remain manually rerunnable", () => {
  const body = formatBlockedReviewBody({
    headSHA,
    reason: "OpenRouter review infrastructure",
    details: "The provider refused the review payload.",
    requiredChecks: successfulChecks(),
  });
  const reviews = [{ body, state: "COMMENTED" }];
  assert.equal(githubReviewEvent("REVIEW_BLOCKED"), "COMMENT");
  assert.equal(reviewedOutcomeForSHA(reviews, headSHA), "REVIEW_BLOCKED");
  assert.equal(reviewedDecisionForSHA(reviews, headSHA), null);
  assert.match(body, /did not produce a code decision/);
  assert.doesNotMatch(body, /\*\*Decision:\*\* APPROVE|\*\*Decision:\*\* REQUEST_CHANGES/);
});

test("visual verification produces a neutral human-action-required outcome", () => {
  const modelReview = normalizeModelReview(validReview({
    decision: "HUMAN_ACTION_REQUIRED",
    humanActionReason: "A maintainer must compare the rendered screen with the reference image.",
  }));
  const result = determineDecision({
    modelReview,
    requiredChecks: successfulChecks(),
    issueNumbers: [96],
    diffTruncated: false,
  });
  const body = formatReviewBody({
    decision: result.decision,
    headSHA,
    model: "openrouter/auto",
    modelReview,
    requiredChecks: successfulChecks(),
    deterministicBlockers: result.deterministicBlockers,
    blockers: result.blockers,
  });

  assert.equal(result.decision, "HUMAN_ACTION_REQUIRED");
  assert.equal(githubReviewEvent(result.decision), "COMMENT");
  assert.match(body, /^HUMAN ACTION REQUIRED\n/);
  assert.match(body, /compare the rendered screen/);
  assert.match(body, new RegExp(reviewMarker(headSHA, "HUMAN_ACTION_REQUIRED")));
  assert.equal(reviewedDecisionForSHA([{ body, state: "COMMENTED" }], headSHA), "HUMAN_ACTION_REQUIRED");
});

test("three consecutive automated change requests require human action", () => {
  const escalation = humanActionEscalation({
    decision: "REQUEST_CHANGES",
    modelReview: validReview({ decision: "REQUEST_CHANGES" }),
    reviews: [
      workflowReview("REQUEST_CHANGES", "b", "2026-08-01T10:00:00Z"),
      workflowReview("REVIEW_BLOCKED", "c", "2026-08-01T11:00:00Z"),
      workflowReview("REQUEST_CHANGES", "d", "2026-08-01T12:00:00Z"),
    ],
  });

  assert.equal(escalation.required, true);
  assert.equal(escalation.failedReviewCount, 3);
  assert.match(escalation.reason, /3 consecutive automated reviews/);
});

test("approval resets the repeated-review escalation counter", () => {
  const escalation = humanActionEscalation({
    decision: "REQUEST_CHANGES",
    modelReview: validReview({ decision: "REQUEST_CHANGES" }),
    reviews: [
      workflowReview("REQUEST_CHANGES", "b", "2026-08-01T10:00:00Z"),
      workflowReview("APPROVE", "c", "2026-08-01T11:00:00Z"),
      workflowReview("REQUEST_CHANGES", "d", "2026-08-01T12:00:00Z"),
    ],
  });

  assert.equal(escalation.required, false);
  assert.equal(escalation.failedReviewCount, 2);
});

test("human-action-required labels are excluded from automated issue pickup", () => {
  assert.equal(isHumanActionRequired(["enhancement", "human action required"]), true);
  assert.equal(isHumanActionRequired([{ name: "Human-Action-Required" }]), true);
  assert.equal(isHumanActionRequired(["enhancement", "in progress"]), false);
  assert.deepEqual(
    humanActionRequiredLabels(["enhancement", { name: "in progress" }]),
    ["enhancement", "human action required"]
  );
});

test("issue criteria and prior review findings are parsed into stable ids", () => {
  const criteria = acceptanceCriteriaForIssues([{
    number: 43,
    body: "## Acceptance Criteria\n- [ ] First requirement\n- Second requirement\n- Retry behavior remains covered separately by #157\n\n## Notes\n- ignored",
  }]);
  assert.deepEqual(criteria, [
    {
      id: "issue-43-criterion-1",
      issueNumber: 43,
      text: "First requirement",
      allowsNotApplicable: false,
    },
    {
      id: "issue-43-criterion-2",
      issueNumber: 43,
      text: "Second requirement",
      allowsNotApplicable: false,
    },
    {
      id: "issue-43-criterion-3",
      issueNumber: 43,
      text: "Retry behavior remains covered separately by #157",
      allowsNotApplicable: true,
    },
  ]);

  const findings = priorFindingsForReview({
    currentHeadSHA: headSHA,
    reviews: [{
      id: 8,
      state: "CHANGES_REQUESTED",
      submitted_at: "2026-08-01T10:00:00Z",
      commit_id: "b".repeat(40),
      user: { login: "reviewer" },
      body: "### Code blockers\n- Existing defect (`src/a.mjs:12`).",
    }],
    pullRequestComments: [{
      id: 9,
      body: "## Review findings\n- PR comment defect.",
    }],
    linkedIssueComments: [{
      issueNumber: 43,
      comments: [{ id: 10, body: "## Reopened review findings\n- Issue defect." }],
    }],
  });
  assert.deepEqual(findings.map((finding) => finding.id), [
    "review-8-finding-1",
    "pull-request-comment-9-finding-1",
    "issue-43-comment-10-finding-1",
  ]);
});

test("an approval by the same reviewer supersedes that reviewer's older change request", () => {
  const findings = priorFindingsForReview({
    currentHeadSHA: headSHA,
    reviews: [
      { id: 1, state: "CHANGES_REQUESTED", submitted_at: "2026-08-01", user: { login: "reviewer" }, body: "" },
      { id: 2, state: "APPROVED", submitted_at: "2026-08-02", user: { login: "reviewer" }, body: "" },
    ],
    linkedIssueComments: [],
  });
  assert.deepEqual(findings, []);
});

test("review context is bounded before it is sent to the provider", () => {
  const context = boundedReviewContext({
    reviews: Array.from({ length: 25 }, (_, id) => ({ id, body: "r".repeat(9_000) })),
    pullRequestComments: Array.from({ length: 25 }, (_, id) => ({ id, body: "p".repeat(5_000) })),
    linkedIssueComments: [{ issueNumber: 43, comments: Array.from({ length: 25 }, (_, id) => ({ id, body: "i".repeat(5_000) })) }],
  });
  assert.equal(context.priorReviews.length, 20);
  assert.equal(context.pullRequestComments.length, 20);
  assert.equal(context.linkedIssueComments[0].comments.length, 20);
  assert.match(context.priorReviews[0].body, /CONTEXT TRUNCATED/);
});

test("dismissed and infrastructure-only automated reviews are excluded from model context", () => {
  const blockedBody = `REVIEW BLOCKED\n\n${reviewMarker(headSHA, "REVIEW_BLOCKED")}`;
  const context = boundedReviewContext({
    reviews: [
      { id: 1, state: "DISMISSED", body: "stale citation" },
      { id: 2, state: "COMMENTED", body: blockedBody },
      { id: 3, state: "CHANGES_REQUESTED", body: "active finding" },
    ],
    pullRequestComments: [],
    linkedIssueComments: [],
  });

  assert.deepEqual(context.priorReviews.map((review) => review.id), [3]);
});

test("truncation is explicit and cannot result in approval", () => {
  const result = truncateText("123456", 4);
  assert.equal(result.truncated, true);
  assert.match(result.text, /DIFF TRUNCATED/);
});

test("diff completeness is checked independently of its character limit", () => {
  const complete = prepareDiff(
    "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -2,2 +2,3 @@\n context\n+added\n old\ndiff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-old\n+new\n",
    2,
    1_000
  );
  assert.equal(complete.truncated, false);
  assert.equal(complete.returnedFileCount, 2);
  assert.deepEqual([...complete.changedLines], [changedLineKey("a", 3), changedLineKey("b", 1)]);
  assert.deepEqual(complete.changedLineRanges, [
    { path: "a", ranges: ["3"] },
    { path: "b", ranges: ["1"] },
  ]);

  const incomplete = prepareDiff("diff --git a/a b/a\n", 2, 1_000);
  assert.equal(incomplete.truncated, true);
  assert.match(incomplete.text, /DIFF INCOMPLETE/);
});

test("changed-line indexing ignores removals and unchanged context", () => {
  const lines = changedLineLocations(
    "diff --git a/file.mjs b/file.mjs\n--- a/file.mjs\n+++ b/file.mjs\n@@ -10,3 +10,3 @@\n context\n-removed\n+added\n context\n"
  );
  assert.deepEqual([...lines], [changedLineKey("file.mjs", 11)]);
});

test("changed-line ranges are compact, sorted, and use new-file line numbers", () => {
  const ranges = compactChangedLineRanges(new Set([
    changedLineKey("z.js", 10),
    changedLineKey("a.js", 8),
    changedLineKey("a.js", 7),
    changedLineKey("a.js", 10),
  ]));
  assert.deepEqual(ranges, [
    { path: "a.js", ranges: ["7-8", "10"] },
    { path: "z.js", ranges: ["10"] },
  ]);
});

test("OpenRouter request uses strict structured output and authoritative changed-line ranges", async () => {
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

  const changedLineRanges = [{ path: "src/file.js", ranges: ["4-7", "10"] }];
  const citationCorrection = { errors: ["src/file.js:3 is unchanged"] };
  const acceptanceCriteria = [{
    id: "issue-161-criterion-6",
    text: "Retry behavior remains covered separately.",
    allowsNotApplicable: true,
  }];
  const result = await client.review({
    diff: "untrusted",
    changedLineRanges,
    citationCorrection,
    acceptanceCriteria,
  });

  assert.equal(requestBody.model, "openrouter/auto");
  assert.equal(requestBody.max_tokens, 20_000);
  assert.equal(requestBody.response_format.type, "json_schema");
  assert.equal(requestBody.response_format.json_schema.strict, true);
  assert.ok(requestBody.response_format.json_schema.schema.required.includes("criterionAssessments"));
  assert.ok(requestBody.response_format.json_schema.schema.required.includes("humanActionReason"));
  assert.ok(
    requestBody.response_format.json_schema.schema.properties.decision.enum.includes("HUMAN_ACTION_REQUIRED")
  );
  assert.ok(requestBody.response_format.json_schema.schema.required.includes("priorFindingAssessments"));
  assert.equal(requestBody.provider.require_parameters, true);
  const modelInput = JSON.parse(requestBody.messages[1].content);
  assert.deepEqual(modelInput.changedLineRanges, changedLineRanges);
  assert.deepEqual(modelInput.citationCorrection, citationCorrection);
  assert.deepEqual(modelInput.acceptanceCriteria, acceptanceCriteria);
  assert.match(requestBody.messages[0].content, /authoritative new-file line numbers/);
  assert.match(requestBody.messages[0].content, /complete fresh review/);
  assert.match(requestBody.messages[0].content, /allowsNotApplicable=true/);
  assert.match(requestBody.messages[0].content, /Never use NOT_APPLICABLE for an ordinary requirement/);
  assert.match(requestBody.messages[0].content, /Be concise/);
  assert.equal(result.model, "provider/review-model");
  assert.equal(result.review.decision, "APPROVE");
});

test("OpenRouter output budget is configurable for evidence-heavy reviews", async () => {
  let requestBody;
  const client = new OpenRouterClient({
    endpoint: "https://openrouter.example/v1/chat/completions",
    apiKey: "test-key",
    model: "provider/model",
    repository: "owner/repository",
    maximumOutputTokens: 24_000,
    fetchImplementation: async (_url, request) => {
      requestBody = JSON.parse(request.body);
      return Response.json({
        choices: [{ finish_reason: "stop", message: { content: JSON.stringify(validReview()) } }],
      });
    },
  });

  await client.review({
    acceptanceCriteria: Array.from({ length: 20 }, (_, index) => ({ id: `${index}` })),
  });
  assert.equal(requestBody.max_tokens, 24_000);
});

test("OpenRouter classifies token-limited structured output without logging content", async () => {
  const client = new OpenRouterClient({
    endpoint: "https://openrouter.example/v1/chat/completions",
    apiKey: "test-key",
    model: "provider/model",
    repository: "owner/repository",
    fetchImplementation: async () => Response.json({
      choices: [{
        finish_reason: "length",
        message: { content: "sensitive partial model output" },
      }],
    }),
  });

  await assert.rejects(
    () => client.review({ diff: "untrusted" }),
    (error) => error instanceof OpenRouterReviewError
      && error.category === "provider_response"
      && error.reason === "output_truncated"
      && error.finishReason === "length"
      && !error.message.includes("sensitive partial model output")
  );
});

test("OpenRouter reports distinct safe reasons for unusable structured responses", async () => {
  const cases = [
    {
      expectedReason: "missing_content",
      payload: { choices: [{ finish_reason: "stop", message: { content: "" } }] },
    },
    {
      expectedReason: "invalid_json",
      payload: { choices: [{ finish_reason: "stop", message: { content: "not-json" } }] },
    },
    {
      expectedReason: "invalid_review",
      payload: { choices: [{ finish_reason: "stop", message: { content: "{}" } }] },
    },
  ];

  for (const testCase of cases) {
    const client = new OpenRouterClient({
      endpoint: "https://openrouter.example/v1/chat/completions",
      apiKey: "test-key",
      model: "provider/model",
      repository: "owner/repository",
      fetchImplementation: async () => Response.json(testCase.payload),
    });
    await assert.rejects(
      () => client.review({ diff: "untrusted" }),
      (error) => error instanceof OpenRouterReviewError
        && error.category === "provider_response"
        && error.reason === testCase.expectedReason
    );
  }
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

test("OpenRouter guardrail refusal is a typed, non-retried infrastructure result", async () => {
  let attempts = 0;
  const client = new OpenRouterClient({
    endpoint: "https://openrouter.example/v1/chat/completions",
    apiKey: "test-key",
    model: "openrouter/auto",
    repository: "owner/repository",
    fetchImplementation: async () => {
      attempts += 1;
      return new Response("Prompt injection guardrail refused the payload", { status: 403 });
    },
  });

  await assert.rejects(
    () => client.review({ diff: "untrusted" }),
    (error) => error instanceof OpenRouterReviewError
      && error.category === "provider_guardrail"
      && error.status === 403
  );
  assert.equal(attempts, 1);
});

test("versioned incident corpus preserves decisions for PRs 31, 32, 33, 35, 39, 40, 41, 42, and 49", async () => {
  const corpus = JSON.parse(await readFile(
    new URL("./fixtures/review-regressions.v1.json", import.meta.url),
    "utf8"
  ));
  assert.equal(corpus.version, 1);
  assert.deepEqual(corpus.cases.map((item) => item.pullRequest), [31, 32, 33, 35, 39, 40, 41, 42, 49]);

  for (const fixture of corpus.cases) {
    const actual = regressionDecision(fixture);
    assert.equal(actual.decision, fixture.expectedOutcome, `PR #${fixture.pullRequest}`);
    assert.equal(actual.category, fixture.expectedCategory, `PR #${fixture.pullRequest}`);
    assert.match(actual.evidence, new RegExp(fixture.expectedEvidence, "i"), `PR #${fixture.pullRequest} evidence`);
  }
});

test("workflow isolates untrusted validation from the privileged reviewer", async () => {
  const workflow = await readFile(
    new URL("../../../.github/workflows/openrouter-pr-review.yml", import.meta.url),
    "utf8"
  );
  assert.match(workflow, /pull_request_target:/);
  const portable = workflow.slice(
    workflow.indexOf("  validate-portable:"),
    workflow.indexOf("  validate-apple:")
  );
  const apple = workflow.slice(workflow.indexOf("  validate-apple:"), workflow.indexOf("  review:"));
  const validate = portable + apple;
  const review = workflow.slice(workflow.indexOf("  review:"));
  assert.match(portable, /name: PR portable preflight/);
  assert.match(portable, /runs-on: ubuntu-latest/);
  assert.match(portable, /QUALITY_SCOPE: portable/);
  assert.match(apple, /name: PR Apple preflight/);
  assert.match(apple, /runs-on: macos-latest/);
  assert.match(apple, /needs\.prepare\.outputs\.apple_required == 'true'/);
  assert.match(apple, /QUALITY_SCOPE: apple/);
  assert.match(apple, /actions\/cache\/restore@0400d5f644dc74513175e3cd8d07132dd4860809/);
  assert.doesNotMatch(apple, /actions\/cache@/);
  assert.match(apple, /XCODE_SOURCE_PACKAGES_PATH:/);
  assert.match(validate, /permissions:\n      contents: read/);
  assert.match(validate, /ref: \$\{\{ needs\.prepare\.outputs\.head_sha \}\}/);
  assert.match(validate, /path: candidate/);
  assert.match(validate, /ref: \$\{\{ github\.event\.repository\.default_branch \}\}/);
  assert.match(validate, /path: trusted/);
  assert.match(validate, /QUALITY_PROJECT_ROOT: \$\{\{ github\.workspace \}\}\/candidate/);
  assert.match(validate, /run: \.\/trusted\/scripts\/quality-gate\.sh/);
  assert.match(validate, /persist-credentials: false/);
  assert.doesNotMatch(validate, /OPENROUTER|pull-requests: write|issues: write/);
  assert.match(
    workflow,
    /github\.event_name == 'workflow_dispatch' \|\| github\.event\.pull_request\.draft == false/
  );
  assert.match(workflow, /cron: "7 3 \* \* \*"/);
  assert.doesNotMatch(workflow, /7,22,37,52/);
  assert.match(workflow, /classify-ci-change-scope\.mjs/);
  assert.match(workflow, /REPOSITORY_OWNER: \$\{\{ github\.repository_owner \}\}/);
  assert.match(workflow, /author_login=.*\.user\.login/);
  assert.match(workflow, /author_type=.*\.user\.type/);
  assert.match(workflow, /author_login.*REPOSITORY_OWNER.*author_type.*User/);
  assert.match(workflow, /review_allowed=\$review_allowed/);
  assert.doesNotMatch(validate, /needs\.prepare\.outputs\.review_allowed/);
  const quality = workflow.slice(workflow.indexOf("  quality:"), workflow.indexOf("  review:"));
  assert.match(quality, /name: PR quality/);
  assert.doesNotMatch(quality, /REVIEW_ALLOWED|review_allowed/);
  assert.match(quality, /\[\[ "\$PORTABLE_RESULT" == "success" \]\]/);
  assert.match(quality, /\[\[ "\$APPLE_RESULT" == "success" \]\]/);
  assert.match(review, /ref: \$\{\{ github\.event\.repository\.default_branch \}\}/);
  assert.match(
    review,
    /OPENROUTER_REVIEW_API_KEY: \$\{\{ secrets\.OPENROUTER_GITHUBPR_APIKEY_NOFILTERING \}\}/
  );
  assert.match(
    review,
    /OPENROUTER_REVIEW_MODEL: \$\{\{ vars\.OPENROUTER_REVIEW_MODEL \|\| 'google\/gemini-3\.6-flash' \}\}/
  );
  assert.match(
    review,
    /MAX_OUTPUT_TOKENS: \$\{\{ vars\.OPENROUTER_REVIEW_MAX_OUTPUT_TOKENS \|\| '20000' \}\}/
  );
  assert.doesNotMatch(review, /OPENROUTER_API_KEY:.*OPENROUTER_GITHUBPR_APIKEY_NOFILTERING/);
  assert.doesNotMatch(review, /secrets\.OPENROUTER_GITHUBPR_APIKEY \}\}/);
  assert.doesNotMatch(review, /ref: \$\{\{ needs\.prepare\.outputs\.head_sha \}\}/);
  assert.match(review, /needs: \[prepare, validate-portable, validate-apple, quality\]/);
  assert.match(review, /needs\.prepare\.outputs\.review_allowed == 'true'/);
  assert.match(review, /TRUSTED_QUALITY_RESULT: \$\{\{ needs\.quality\.result \}\}/);
  assert.doesNotMatch(workflow, /merge pull request|gh pr merge|git push/i);

  const runner = await readFile(
    new URL("../src/run-review.mjs", import.meta.url),
    "utf8"
  );
  assert.match(runner, /changedLineRanges: diff\.changedLineRanges/);
  assert.match(runner, /shouldRetryCitationReview\(policy\)/);
  assert.match(runner, /citationCorrection:/);
  assert.match(
    runner,
    /environment\.OPENROUTER_REVIEW_API_KEY \|\| environment\.OPENROUTER_API_KEY \|\| null/
  );
  assert.match(
    runner,
    /const DEFAULT_OPENROUTER_REVIEW_MODEL = "google\/gemini-3\.6-flash";/
  );
  assert.match(
    runner,
    /environment\.OPENROUTER_REVIEW_MODEL \|\| DEFAULT_OPENROUTER_REVIEW_MODEL/
  );
  assert.match(runner, /maximumOutputTokens: positiveInteger\(environment\.MAX_OUTPUT_TOKENS, 20_000\)/);
  assert.match(runner, /humanActionEscalation\(\{/);
  assert.match(runner, /humanActionRequiredLabels\(issue\.labels\)/);
  assert.match(runner, /error\.reason/);
  assert.match(runner, /error\.finishReason/);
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
  assert.match(gate, /QUALITY_SCOPE:-all/);
  assert.match(gate, /run_apple_checks/);
  assert.match(gate, /run_portable_checks/);
  const iosGate = await readFile(
    new URL("../../../scripts/test-ios.sh", import.meta.url),
    "utf8"
  );
  assert.match(gate, /"\$gate_root\/scripts\/test-ios\.sh" "\$project_root" "\$derived_data"/);
  assert.match(iosGate, /-clonedSourcePackagesDirPath "\$XCODE_SOURCE_PACKAGES_PATH"/);
  assert.match(iosGate, /-project "\$project_root\/iOS\/HealthDataImporterIOS\.xcodeproj"/);
  assert.match(iosGate, /node "\$gate_root\/scripts\/select-ios-test-device\.mjs"/);
  assert.doesNotMatch(gate, /npm --prefix Tools\/openrouter-pr-review test/);
});

test("main and pull request workflows avoid duplicate macOS quality gates", async () => {
  const continuousIntegration = await readFile(
    new URL("../../../.github/workflows/ci.yml", import.meta.url),
    "utf8"
  );
  assert.doesNotMatch(continuousIntegration, /\n  pull_request:/);
  assert.match(continuousIntegration, /portable-quality:[\s\S]*runs-on: ubuntu-latest/);
  assert.match(continuousIntegration, /apple-quality:[\s\S]*runs-on: macos-latest/);
  assert.match(continuousIntegration, /QUALITY_SCOPE: portable/);
  assert.match(continuousIntegration, /QUALITY_SCOPE: apple/);
  assert.match(continuousIntegration, /actions\/cache@0400d5f644dc74513175e3cd8d07132dd4860809/);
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

function validReview(overrides = {}) {
  return {
    decision: "APPROVE",
    humanActionReason: null,
    summary: "No blockers found.",
    reviewedAreas: ["architecture", "security", "tests"],
    findings: [],
    criterionAssessments: [],
    priorFindingAssessments: [],
    ...overrides,
  };
}

function successfulChecks() {
  return [{ name: "quality", status: "completed", conclusion: "success", url: null }];
}

function workflowReview(decision, shaPrefix, submittedAt) {
  const state = decision === "APPROVE"
    ? "APPROVED"
    : decision === "REQUEST_CHANGES"
      ? "CHANGES_REQUESTED"
      : "COMMENTED";
  return {
    id: submittedAt,
    state,
    submitted_at: submittedAt,
    body: reviewMarker(shaPrefix.repeat(40), decision),
  };
}

function evidence(path, line) {
  return { path, line, description: "Changed-line evidence." };
}

function regressionDecision(fixture) {
  if (fixture.failureMode === "provider_guardrail") {
    return {
      decision: "REVIEW_BLOCKED",
      category: "reviewInfrastructure",
      evidence: "provider_guardrail HTTP 403",
    };
  }

  const criterion = { id: "criterion-1", text: "Fixture acceptance criterion." };
  const priorFinding = { id: "prior-1", description: "Fixture prior finding." };
  const review = validReview();
  const input = {
    modelReview: review,
    requiredChecks: successfulChecks(),
    issueNumbers: [fixture.issueNumber ?? fixture.pullRequest],
    diffTruncated: false,
    acceptanceCriteria: [],
    priorFindings: [],
  };

  if (fixture.failureMode === "unresolved_prior_finding") {
    input.priorFindings = [priorFinding];
    review.priorFindingAssessments = [{
      id: priorFinding.id,
      status: "UNRESOLVED",
      rationale: "The current diff does not resolve it.",
      evidence: [],
    }];
  } else if (fixture.failureMode === "unsatisfied_acceptance_criterion") {
    input.acceptanceCriteria = [criterion];
    review.criterionAssessments = [{
      id: criterion.id,
      status: "UNSATISFIED",
      rationale: "The current diff does not implement it.",
      implementationEvidence: [],
      testEvidence: [],
    }];
  } else if (fixture.failureMode === "failed_required_check") {
    input.requiredChecks = [{ name: "quality", status: "completed", conclusion: "failure" }];
  } else if (fixture.failureMode === "incomplete_diff") {
    input.diffTruncated = true;
  } else if (fixture.failureMode === "missing_issue_link") {
    input.issueNumbers = [];
  } else if (fixture.failureMode === "blocking_code_finding") {
    review.decision = "REQUEST_CHANGES";
    review.findings = [{
      severity: "high",
      blocking: true,
      path: "src/openrouter-client.mjs",
      line: 88,
      title: "Dependency range is unsafe",
      evidence: "The changed line accepts an unsupported dependency range.",
      recommendation: "Use the supported range and add a regression test.",
    }];
  } else if (fixture.failureMode === "unsupported_acceptance_evidence") {
    input.acceptanceCriteria = [criterion];
    input.changedLines = new Set([
      changedLineKey("worker.js", 10),
      changedLineKey("worker.test.js", 20),
    ]);
    review.criterionAssessments = [{
      id: criterion.id,
      status: "SATISFIED",
      rationale: "Implemented and tested, but the implementation citation was miscounted.",
      implementationEvidence: [evidence("worker.js", 11)],
      testEvidence: [evidence("worker.test.js", 20)],
    }];
  }

  const result = determineDecision(input);
  const category = Object.entries(result.blockers).find(([, values]) => values.length > 0)?.[0] ?? "none";
  return { decision: result.decision, category, evidence: result.deterministicBlockers.join(" ") };
}

test("PR quality publishes the verdict only for the validated SHA", async () => {
  const { spawnSync } = await import("node:child_process");
  const workflow = await readFile(
    new URL("../../../.github/workflows/openrouter-pr-review.yml", import.meta.url), "utf8"
  );
  const quality = workflow.slice(workflow.indexOf("  quality:"), workflow.indexOf("  review:"));
  assert.match(quality, /permissions:\n      statuses: write/);
  assert.doesNotMatch(quality, /\buses:|checkout/);
  assert.match(quality, /HEAD_SHA: \$\{\{ needs.prepare.outputs.head_sha \}\}/);
  assert.match(quality, /VERDICT: \$\{\{ steps.verdict.outcome \}\}/);
  assert.match(quality, /Report PR quality on the tested commit\n        if: always\(\)/);
  const [validate, report] = [...quality.matchAll(/run: \|\n((?:          .*\n)+)/g)]
    .map(match => match[1]);
  const sha = "a".repeat(40);
  for (const [required, portable, apple, expected] of [
    ["true", "success", "success", "success"],
    ["true", "failure", "success", "failure"],
    ["true", "success", "failure", "failure"],
    ["true", "success", "cancelled", "failure"],
    ["true", "success", "skipped", "failure"],
    ["false", "success", "skipped", "success"],
    ["false", "failure", "skipped", "failure"],
    ["false", "cancelled", "skipped", "failure"],
    ["false", "skipped", "skipped", "failure"],
    ["false", "", "skipped", "failure"],
    ["false", "success", "success", "failure"],
    ["", "success", "skipped", "failure"],
    ["unexpected", "success", "skipped", "failure"],
  ]) {
    const result = spawnSync("bash", ["-c", validate], {
      encoding: "utf8",
      env: { APPLE_REQUIRED: required, PORTABLE_RESULT: portable, APPLE_RESULT: apple }
    });
    assert.equal(result.status, expected === "success" ? 0 : 1,
      `Unexpected verdict for ${JSON.stringify({ required, portable, apple })}: ${result.stderr}`);
    const posted = spawnSync("bash", ["-c", 'gh() { echo "$@"; }\n' + report], {
      encoding: "utf8",
      env: {
        HEAD_SHA: sha, VERDICT: result.status === 0 ? "success" : "failure",
        GITHUB_REPOSITORY: "owner/repo", GITHUB_SERVER_URL: "https://github.com",
        GITHUB_RUN_ID: "23", GITHUB_RUN_ATTEMPT: "2"
      }
    });
    assert.equal(posted.status, 0, posted.stderr);
    assert.ok(posted.stdout.includes("repos/owner/repo/statuses/" + sha));
    assert.ok(posted.stdout.includes("context=PR quality -f state=" + expected));
  }
  for (const invalidHead of ["", "a".repeat(39), "G".repeat(40), sha + "/other"]) {
    const posted = spawnSync("bash", ["-c", 'gh() { echo "$@"; }\n' + report], {
      encoding: "utf8",
      env: {
        HEAD_SHA: invalidHead, VERDICT: "success",
        GITHUB_REPOSITORY: "owner/repo", GITHUB_SERVER_URL: "https://github.com",
        GITHUB_RUN_ID: "23", GITHUB_RUN_ATTEMPT: "2"
      }
    });
    assert.equal(posted.status, 1, posted.stderr);
    assert.equal(posted.stdout, "", "Invalid heads must not publish a status");
  }
});
