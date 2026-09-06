const markerPattern = /<!-- openrouter-pr-review head:([0-9a-f]{40}) decision:(APPROVE|REQUEST_CHANGES|HUMAN_ACTION_REQUIRED|REVIEW_BLOCKED) -->\s*$/i;

export const severities = ["critical", "high", "medium", "low"];

export function reviewMarker(headSHA, decision) {
  return `<!-- openrouter-pr-review head:${headSHA} decision:${decision} -->`;
}

export function reviewedDecisionForSHA(reviews, headSHA) {
  const outcome = reviewedOutcomeForSHA(reviews, headSHA);
  return outcome === "REVIEW_BLOCKED" ? null : outcome;
}

export function reviewedOutcomeForSHA(reviews, headSHA) {
  for (const review of reviews) {
    const outcome = workflowReviewOutcome(review);
    if (outcome?.headSHA === headSHA.toLowerCase()) {
      return outcome.decision;
    }
  }
  return null;
}

export function extractIssueNumbers(text, repository) {
  const value = String(text ?? "");
  const numbers = new Set();
  const escapedRepository = repository.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const patterns = [
    new RegExp(`https://github\\.com/${escapedRepository}/issues/(\\d+)`, "gi"),
    /(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|relate[sd]?\s+to|address(?:e[sd])?)\s+#(\d+)/gi,
  ];

  for (const pattern of patterns) {
    for (const match of value.matchAll(pattern)) {
      numbers.add(Number(match[1]));
    }
  }
  return [...numbers].sort((left, right) => left - right);
}

export function normalizeModelReview(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("OpenRouter review output must be a JSON object.");
  }

  const decision = String(value.decision ?? "").toUpperCase();
  if (!["APPROVE", "REQUEST_CHANGES", "HUMAN_ACTION_REQUIRED"].includes(decision)) {
    throw new Error(`Unsupported model decision '${value.decision ?? ""}'.`);
  }
  const humanActionReason = typeof value.humanActionReason === "string"
    ? value.humanActionReason.trim()
    : "";
  if (decision === "HUMAN_ACTION_REQUIRED" && humanActionReason === "") {
    throw new Error("Human-action-required review output is missing a reason.");
  }
  if (typeof value.summary !== "string" || value.summary.trim() === "") {
    throw new Error("OpenRouter review output is missing a summary.");
  }
  if (!Array.isArray(value.findings)) {
    throw new Error("OpenRouter review output findings must be an array.");
  }

  const findings = value.findings.map((finding, index) => {
    if (!finding || typeof finding !== "object" || Array.isArray(finding)) {
      throw new Error(`Finding ${index + 1} must be an object.`);
    }
    const severity = String(finding.severity ?? "").toLowerCase();
    if (!severities.includes(severity)) {
      throw new Error(`Finding ${index + 1} has unsupported severity '${finding.severity ?? ""}'.`);
    }
    for (const field of ["title", "evidence", "recommendation"]) {
      if (typeof finding[field] !== "string" || finding[field].trim() === "") {
        throw new Error(`Finding ${index + 1} is missing ${field}.`);
      }
    }
    if (finding.path !== null && typeof finding.path !== "string") {
      throw new Error(`Finding ${index + 1} path must be a string or null.`);
    }
    if (finding.line !== null && (!Number.isInteger(finding.line) || finding.line < 1)) {
      throw new Error(`Finding ${index + 1} line must be a positive integer or null.`);
    }
    if (Boolean(finding.blocking) && (typeof finding.path !== "string" || !Number.isInteger(finding.line))) {
      throw new Error(`Blocking finding ${index + 1} must cite a file path and line.`);
    }
    return {
      severity,
      blocking: Boolean(finding.blocking),
      path: finding.path,
      line: finding.line,
      title: finding.title.trim(),
      evidence: finding.evidence.trim(),
      recommendation: finding.recommendation.trim(),
    };
  });

  if (!Array.isArray(value.criterionAssessments)) {
    throw new Error("OpenRouter review output criterionAssessments must be an array.");
  }
  if (!Array.isArray(value.priorFindingAssessments)) {
    throw new Error("OpenRouter review output priorFindingAssessments must be an array.");
  }

  const criterionAssessments = value.criterionAssessments.map((assessment, index) => {
    const normalized = normalizeAssessment(assessment, index, "criterion", ["SATISFIED", "UNSATISFIED", "NOT_APPLICABLE"]);
    return {
      ...normalized,
      implementationEvidence: normalizeEvidence(assessment.implementationEvidence, `Criterion assessment ${index + 1} implementationEvidence`),
      testEvidence: normalizeEvidence(assessment.testEvidence, `Criterion assessment ${index + 1} testEvidence`),
    };
  });
  ensureUniqueIDs(criterionAssessments, "criterion assessment");

  const priorFindingAssessments = value.priorFindingAssessments.map((assessment, index) => {
    const normalized = normalizeAssessment(assessment, index, "prior finding", ["RESOLVED", "UNRESOLVED"]);
    return {
      ...normalized,
      evidence: normalizeEvidence(assessment.evidence, `Prior finding assessment ${index + 1} evidence`),
    };
  });
  ensureUniqueIDs(priorFindingAssessments, "prior finding assessment");

  return {
    decision,
    humanActionReason: humanActionReason || null,
    summary: value.summary.trim(),
    findings,
    criterionAssessments,
    priorFindingAssessments,
    reviewedAreas: Array.isArray(value.reviewedAreas)
      ? value.reviewedAreas.filter((item) => typeof item === "string" && item.trim() !== "").map((item) => item.trim())
      : [],
  };
}

export function determineDecision({
  modelReview,
  requiredChecks,
  issueNumbers,
  diffTruncated,
  acceptanceCriteria = [],
  priorFindings = [],
  changedLines = null,
}) {
  const citationErrors = [];
  const blockers = {
    reviewInfrastructure: [],
    policy: [],
    acceptanceCriteria: [],
    priorFindings: [],
    code: [],
  };
  const failedChecks = requiredChecks.filter(
    (check) => check.status !== "completed" || check.conclusion !== "success"
  );
  if (failedChecks.length > 0) {
    blockers.reviewInfrastructure.push(`Required checks are not successful: ${failedChecks.map((check) => `${check.name} (${check.status}/${check.conclusion ?? "none"})`).join(", ")}.`);
  }
  if (issueNumbers.length === 0) {
    blockers.policy.push("The pull request does not contain a credible linked GitHub issue.");
  }
  if (diffTruncated) {
    blockers.reviewInfrastructure.push("The pull request diff was incomplete or exceeded the configured review limit.");
  }

  const criterionAssessments = new Map(modelReview.criterionAssessments.map((assessment) => [assessment.id, assessment]));
  for (const criterion of acceptanceCriteria) {
    const assessment = criterionAssessments.get(criterion.id);
    if (!assessment) {
      blockers.acceptanceCriteria.push(`${criterion.id} was not assessed: ${criterion.text}`);
      continue;
    }
    if (assessment.status === "NOT_APPLICABLE" && criterion.allowsNotApplicable === true) {
      continue;
    }
    if (assessment.status !== "SATISFIED") {
      blockers.acceptanceCriteria.push(`${criterion.id} is ${assessment.status.toLowerCase()}: ${criterion.text}`);
      continue;
    }
    if (assessment.implementationEvidence.length === 0 || assessment.testEvidence.length === 0) {
      blockers.acceptanceCriteria.push(`${criterion.id} lacks both implementation and regression-test evidence: ${criterion.text}`);
      continue;
    }
    const unsupportedEvidence = [
      ...assessment.implementationEvidence,
      ...assessment.testEvidence,
    ].filter((evidence) => !isChangedEvidence(evidence, changedLines));
    if (unsupportedEvidence.length > 0) {
      const message = `The model cited acceptance-criterion evidence outside the changed diff for ${criterion.id}: ${formatEvidenceLocations(unsupportedEvidence)}.`;
      citationErrors.push(message);
      blockers.reviewInfrastructure.push(message);
    }
  }

  const priorAssessments = new Map(modelReview.priorFindingAssessments.map((assessment) => [assessment.id, assessment]));
  for (const finding of priorFindings) {
    const assessment = priorAssessments.get(finding.id);
    if (!assessment) {
      blockers.priorFindings.push(`${finding.id} was not explicitly resolved: ${finding.description}`);
      continue;
    }
    if (assessment.status !== "RESOLVED" || assessment.evidence.length === 0) {
      blockers.priorFindings.push(`${finding.id} remains unresolved: ${finding.description}`);
      continue;
    }
    const unsupportedEvidence = assessment.evidence.filter(
      (evidence) => !isChangedEvidence(evidence, changedLines)
    );
    if (unsupportedEvidence.length > 0) {
      const message = `The model cited prior-finding evidence outside the changed diff for ${finding.id}: ${formatEvidenceLocations(unsupportedEvidence)}.`;
      citationErrors.push(message);
      blockers.reviewInfrastructure.push(message);
    }
  }

  const modelBlockingFindings = modelReview.findings.filter((item) => item.blocking);
  for (const finding of modelBlockingFindings) {
    if (!isChangedLocation(finding.path, finding.line, changedLines)) {
      blockers.reviewInfrastructure.push(`The model supplied a blocking finding outside the changed diff: ${finding.path}:${finding.line}.`);
    } else {
      blockers.code.push(`${finding.title} (${finding.path}:${finding.line}).`);
    }
  }
  const hasSubstantiveBlocker = [
    ...blockers.policy,
    ...blockers.acceptanceCriteria,
    ...blockers.priorFindings,
    ...blockers.code,
  ].length > 0;
  if (modelReview.decision === "REQUEST_CHANGES" && modelBlockingFindings.length === 0 && !hasSubstantiveBlocker) {
    blockers.reviewInfrastructure.push("The model requested changes without a blocking finding or deterministic blocker.");
  }

  const hasInfrastructureBlocker = blockers.reviewInfrastructure.length > 0;
  const hasChangesBlocker = Object.entries(blockers)
    .filter(([category]) => category !== "reviewInfrastructure")
    .some(([, values]) => values.length > 0);
  return {
    decision: hasInfrastructureBlocker
      ? "REVIEW_BLOCKED"
      : modelReview.decision === "HUMAN_ACTION_REQUIRED"
        ? "HUMAN_ACTION_REQUIRED"
      : hasChangesBlocker
        ? "REQUEST_CHANGES"
        : "APPROVE",
    blockers,
    citationErrors,
    deterministicBlockers: Object.values(blockers).flat(),
  };
}

export function shouldRetryCitationReview(policy) {
  if (!policy || !Array.isArray(policy.citationErrors) || policy.citationErrors.length === 0) {
    return false;
  }

  const citationErrors = new Set(policy.citationErrors);
  const unrelatedInfrastructure = policy.blockers.reviewInfrastructure.filter(
    (blocker) => !citationErrors.has(blocker)
  );
  return unrelatedInfrastructure.length === 0
    && policy.blockers.policy.length === 0
    && policy.blockers.acceptanceCriteria.length === 0
    && policy.blockers.priorFindings.length === 0
    && policy.blockers.code.length === 0;
}

export function humanActionEscalation({
  decision,
  modelReview,
  reviews = [],
  failureThreshold = 3,
}) {
  let failedReviewCount = 0;
  const orderedReviews = [...reviews].sort(compareReviews);
  for (const review of orderedReviews) {
    const outcome = workflowReviewOutcome(review)?.decision;
    if (outcome === "REQUEST_CHANGES") {
      failedReviewCount += 1;
    } else if (outcome === "APPROVE" || outcome === "HUMAN_ACTION_REQUIRED") {
      failedReviewCount = 0;
    }
  }

  if (decision === "REQUEST_CHANGES") {
    failedReviewCount += 1;
  } else if (decision === "APPROVE") {
    failedReviewCount = 0;
  }

  if (decision === "HUMAN_ACTION_REQUIRED") {
    return {
      required: true,
      failedReviewCount,
      reason: modelReview.humanActionReason,
    };
  }
  if (failedReviewCount >= failureThreshold) {
    return {
      required: true,
      failedReviewCount,
      reason: `The pull request received ${failureThreshold} consecutive automated reviews requesting changes. A maintainer must decide how to proceed.`,
    };
  }
  return { required: false, failedReviewCount, reason: null };
}

export function formatReviewBody({
  decision,
  headSHA,
  model,
  modelReview,
  requiredChecks,
  deterministicBlockers,
  blockers,
}) {
  const lines = [];
  if (decision === "REQUEST_CHANGES") {
    lines.push("REJECTED", "");
  } else if (decision === "HUMAN_ACTION_REQUIRED") {
    lines.push("HUMAN ACTION REQUIRED", "");
  }
  lines.push(
    `Automated senior-engineer review for \`${headSHA}\`.`,
    "",
    `**Decision:** ${decision}`,
    `**Model:** \`${model}\``,
    "",
    modelReview.summary,
    ""
  );
  if (decision === "HUMAN_ACTION_REQUIRED") {
    lines.push("### Required human action", modelReview.humanActionReason, "");
  }
  lines.push("### Required checks");
  for (const check of requiredChecks) {
    lines.push(`- ${check.name}: ${check.status}/${check.conclusion ?? "none"}${check.url ? ` ([details](${check.url}))` : ""}`);
  }

  const categorizedBlockers = blockers ?? { policy: deterministicBlockers ?? [] };
  const blockerHeadings = {
    policy: "Policy blockers",
    acceptanceCriteria: "Acceptance-criterion blockers",
    priorFindings: "Unresolved prior findings",
    code: "Code blockers",
  };
  for (const [category, heading] of Object.entries(blockerHeadings)) {
    const values = categorizedBlockers[category] ?? [];
    if (values.length > 0) {
      lines.push("", `### ${heading}`);
      for (const blocker of values) {
        lines.push(`- ${blocker}`);
      }
    }
  }

  if (modelReview.criterionAssessments.length > 0) {
    lines.push("", "### Acceptance criteria evidence");
    for (const assessment of modelReview.criterionAssessments) {
      lines.push(`- ${assessment.id}: **${assessment.status}** - ${assessment.rationale}`);
      appendEvidenceLines(lines, "Implementation", assessment.implementationEvidence);
      appendEvidenceLines(lines, "Tests", assessment.testEvidence);
    }
  }

  if (modelReview.priorFindingAssessments.length > 0) {
    lines.push("", "### Prior finding resolutions");
    for (const assessment of modelReview.priorFindingAssessments) {
      lines.push(`- ${assessment.id}: **${assessment.status}** - ${assessment.rationale}`);
      appendEvidenceLines(lines, "Resolution", assessment.evidence);
    }
  }

  if (modelReview.findings.length > 0) {
    lines.push("", "### Findings");
    for (const finding of modelReview.findings) {
      const location = finding.path
        ? ` (${finding.path}${finding.line ? `:${finding.line}` : ""})`
        : "";
      lines.push(
        `- **${finding.severity.toUpperCase()}${finding.blocking ? " BLOCKING" : ""}: ${finding.title}**${location}`,
        `  Evidence: ${finding.evidence}`,
        `  Required action: ${finding.recommendation}`
      );
    }
  } else {
    lines.push("", "### Findings", "No blocking or non-blocking findings were identified.");
  }

  if (modelReview.reviewedAreas.length > 0) {
    lines.push("", "### Reviewed areas", modelReview.reviewedAreas.map((area) => `- ${area}`).join("\n"));
  }

  lines.push(
    "",
    "This workflow never merges or modifies the pull request branch.",
    "",
    reviewMarker(headSHA, decision)
  );
  return lines.join("\n");
}

export function formatBlockedReviewBody({ headSHA, reason, details, requiredChecks = [] }) {
  const lines = [
    "REVIEW BLOCKED",
    "",
    `Automated review for \`${headSHA}\` did not produce a code decision.`,
    "",
    `**Reason:** ${reason}`,
    "",
    details,
  ];
  if (requiredChecks.length > 0) {
    lines.push("", "### Observed checks");
    for (const check of requiredChecks) {
      lines.push(`- ${check.name}: ${check.status}/${check.conclusion ?? "none"}${check.url ? ` ([details](${check.url}))` : ""}`);
    }
  }
  lines.push(
    "",
    "No APPROVE or REQUEST_CHANGES review was submitted. A maintainer may rerun the workflow after the blocker is resolved or perform a human review.",
    "",
    "This workflow never merges or modifies the pull request branch.",
    "",
    reviewMarker(headSHA, "REVIEW_BLOCKED")
  );
  return lines.join("\n");
}

export function githubReviewEvent(decision) {
  if (decision === "APPROVE") {
    return "APPROVE";
  }
  if (decision === "REQUEST_CHANGES") {
    return "REQUEST_CHANGES";
  }
  if (decision === "REVIEW_BLOCKED") {
    return "COMMENT";
  }
  if (decision === "HUMAN_ACTION_REQUIRED") {
    return "COMMENT";
  }
  throw new Error(`Unsupported review decision '${decision}'.`);
}

function workflowReviewOutcome(review) {
  const match = String(review.body ?? "").match(markerPattern);
  if (!match) {
    return null;
  }
  const decision = match[2].toUpperCase();
  const expectedState = decision === "APPROVE"
    ? "APPROVED"
    : decision === "REQUEST_CHANGES"
      ? "CHANGES_REQUESTED"
      : "COMMENTED";
  if (review.state && String(review.state).toUpperCase() !== expectedState) {
    return null;
  }
  return { headSHA: match[1].toLowerCase(), decision };
}

function compareReviews(left, right) {
  const timestampOrder = String(left.submitted_at ?? "").localeCompare(String(right.submitted_at ?? ""));
  if (timestampOrder !== 0) {
    return timestampOrder;
  }
  return String(left.id ?? "").localeCompare(String(right.id ?? ""));
}

export function truncateText(value, maximumLength) {
  const text = String(value ?? "");
  if (text.length <= maximumLength) {
    return { text, truncated: false };
  }
  return {
    text: `${text.slice(0, maximumLength)}\n\n[DIFF TRUNCATED BY REVIEW WORKFLOW]`,
    truncated: true,
  };
}

export function prepareDiff(value, expectedFileCount, maximumLength) {
  const rawDiff = String(value ?? "");
  const returnedFileCount = [...rawDiff.matchAll(/^diff --git /gm)].length;
  const incomplete = !Number.isInteger(expectedFileCount)
    || expectedFileCount < 1
    || returnedFileCount !== expectedFileCount;
  const truncated = truncateText(rawDiff, maximumLength);
  const changedLines = changedLineLocations(rawDiff);
  return {
    text: incomplete
      ? `${truncated.text}\n\n[DIFF INCOMPLETE: expected ${expectedFileCount} files, received ${returnedFileCount}]`
      : truncated.text,
    truncated: truncated.truncated || incomplete,
    returnedFileCount,
    changedLines,
    changedLineRanges: compactChangedLineRanges(changedLines),
  };
}

export function changedLineLocations(value) {
  const locations = new Set();
  let path = null;
  let newLine = null;
  for (const line of String(value ?? "").split(/\r?\n/)) {
    const fileMatch = line.match(/^\+\+\+ b\/(.+)$/);
    if (fileMatch) {
      path = fileMatch[1];
      newLine = null;
      continue;
    }
    const hunkMatch = line.match(/^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/);
    if (hunkMatch) {
      newLine = Number(hunkMatch[1]);
      continue;
    }
    if (!path || newLine === null || line.startsWith("\\ No newline")) {
      continue;
    }
    if (line.startsWith("+") && !line.startsWith("+++")) {
      locations.add(changedLineKey(path, newLine));
      newLine += 1;
    } else if (!line.startsWith("-")) {
      newLine += 1;
    }
  }
  return locations;
}

export function changedLineKey(path, line) {
  return `${path}\u0000${line}`;
}

export function compactChangedLineRanges(changedLines) {
  const linesByPath = new Map();
  for (const location of changedLines ?? []) {
    const separator = location.lastIndexOf("\u0000");
    const path = location.slice(0, separator);
    const line = Number(location.slice(separator + 1));
    if (separator < 1 || !Number.isSafeInteger(line) || line < 1) {
      continue;
    }
    const lines = linesByPath.get(path) ?? [];
    lines.push(line);
    linesByPath.set(path, lines);
  }

  return [...linesByPath.entries()]
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([path, lines]) => ({ path, ranges: compactRanges(lines) }));
}

function compactRanges(values) {
  const sorted = [...new Set(values)].sort((left, right) => left - right);
  const ranges = [];
  let start = sorted[0];
  let end = sorted[0];

  for (const value of sorted.slice(1)) {
    if (value === end + 1) {
      end = value;
      continue;
    }
    ranges.push(start === end ? `${start}` : `${start}-${end}`);
    start = value;
    end = value;
  }
  if (start !== undefined) {
    ranges.push(start === end ? `${start}` : `${start}-${end}`);
  }
  return ranges;
}

function normalizeAssessment(value, index, label, statuses) {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`${label} assessment ${index + 1} must be an object.`);
  }
  if (typeof value.id !== "string" || value.id.trim() === "") {
    throw new Error(`${label} assessment ${index + 1} is missing id.`);
  }
  const status = String(value.status ?? "").toUpperCase();
  if (!statuses.includes(status)) {
    throw new Error(`${label} assessment ${index + 1} has unsupported status '${value.status ?? ""}'.`);
  }
  if (typeof value.rationale !== "string" || value.rationale.trim() === "") {
    throw new Error(`${label} assessment ${index + 1} is missing rationale.`);
  }
  return { id: value.id.trim(), status, rationale: value.rationale.trim() };
}

function normalizeEvidence(value, label) {
  if (!Array.isArray(value)) {
    throw new Error(`${label} must be an array.`);
  }
  return value.map((evidence, index) => {
    if (!evidence || typeof evidence !== "object" || Array.isArray(evidence)) {
      throw new Error(`${label} item ${index + 1} must be an object.`);
    }
    if (typeof evidence.path !== "string" || evidence.path.trim() === "") {
      throw new Error(`${label} item ${index + 1} is missing path.`);
    }
    if (!Number.isInteger(evidence.line) || evidence.line < 1) {
      throw new Error(`${label} item ${index + 1} line must be a positive integer.`);
    }
    if (typeof evidence.description !== "string" || evidence.description.trim() === "") {
      throw new Error(`${label} item ${index + 1} is missing description.`);
    }
    return {
      path: evidence.path.trim(),
      line: evidence.line,
      description: evidence.description.trim(),
    };
  });
}

function ensureUniqueIDs(values, label) {
  const ids = new Set();
  for (const value of values) {
    if (ids.has(value.id)) {
      throw new Error(`Duplicate ${label} id '${value.id}'.`);
    }
    ids.add(value.id);
  }
}

function isChangedEvidence(evidence, changedLines) {
  return isChangedLocation(evidence.path, evidence.line, changedLines);
}

function isChangedLocation(path, line, changedLines) {
  return changedLines === null || changedLines.has(changedLineKey(path, line));
}

function formatEvidenceLocations(values) {
  return values.map((evidence) => `${evidence.path}:${evidence.line}`).join(", ");
}

function appendEvidenceLines(lines, label, evidence) {
  for (const item of evidence) {
    lines.push(`  ${label}: \`${item.path}:${item.line}\` - ${item.description}`);
  }
}
