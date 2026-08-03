const markerPattern = /<!-- openrouter-pr-review head:([0-9a-f]{40}) decision:(APPROVE|REQUEST_CHANGES) -->/i;

export const severities = ["critical", "high", "medium", "low"];

export function reviewMarker(headSHA, decision) {
  return `<!-- openrouter-pr-review head:${headSHA} decision:${decision} -->`;
}

export function reviewedDecisionForSHA(reviews, headSHA) {
  for (const review of reviews) {
    const match = String(review.body ?? "").match(markerPattern);
    if (match?.[1].toLowerCase() === headSHA.toLowerCase()) {
      const decision = match[2].toUpperCase();
      const expectedState = decision === "APPROVE" ? "APPROVED" : "CHANGES_REQUESTED";
      if (review.state && String(review.state).toUpperCase() !== expectedState) {
        continue;
      }
      return decision;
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
  if (!["APPROVE", "REQUEST_CHANGES"].includes(decision)) {
    throw new Error(`Unsupported model decision '${value.decision ?? ""}'.`);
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

  return {
    decision,
    summary: value.summary.trim(),
    findings,
    reviewedAreas: Array.isArray(value.reviewedAreas)
      ? value.reviewedAreas.filter((item) => typeof item === "string" && item.trim() !== "").map((item) => item.trim())
      : [],
  };
}

export function determineDecision({ modelReview, requiredChecks, issueNumbers, diffTruncated }) {
  const blockers = [];
  const failedChecks = requiredChecks.filter(
    (check) => check.status !== "completed" || check.conclusion !== "success"
  );
  if (failedChecks.length > 0) {
    blockers.push(`Required checks are not successful: ${failedChecks.map((check) => `${check.name} (${check.status}/${check.conclusion ?? "none"})`).join(", ")}.`);
  }
  if (issueNumbers.length === 0) {
    blockers.push("The pull request does not contain a credible linked GitHub issue.");
  }
  if (diffTruncated) {
    blockers.push("The pull request diff exceeded the configured review limit and was not reviewed completely.");
  }
  if (modelReview.decision !== "APPROVE") {
    blockers.push("The model review recommends changes.");
  }
  if (modelReview.findings.some((finding) => finding.blocking)) {
    blockers.push("The model review contains blocking findings.");
  }

  return {
    decision: blockers.length === 0 ? "APPROVE" : "REQUEST_CHANGES",
    deterministicBlockers: blockers,
  };
}

export function formatReviewBody({
  decision,
  headSHA,
  model,
  modelReview,
  requiredChecks,
  deterministicBlockers,
}) {
  const lines = [];
  if (decision === "REQUEST_CHANGES") {
    lines.push("REJECTED", "");
  }
  lines.push(
    `Automated senior-engineer review for \`${headSHA}\`.`,
    "",
    `**Decision:** ${decision}`,
    `**Model:** \`${model}\``,
    "",
    modelReview.summary,
    "",
    "### Required checks"
  );
  for (const check of requiredChecks) {
    lines.push(`- ${check.name}: ${check.status}/${check.conclusion ?? "none"}${check.url ? ` ([details](${check.url}))` : ""}`);
  }

  if (deterministicBlockers.length > 0) {
    lines.push("", "### Deterministic blockers");
    for (const blocker of deterministicBlockers) {
      lines.push(`- ${blocker}`);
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
  return {
    text: incomplete
      ? `${truncated.text}\n\n[DIFF INCOMPLETE: expected ${expectedFileCount} files, received ${returnedFileCount}]`
      : truncated.text,
    truncated: truncated.truncated || incomplete,
    returnedFileCount,
  };
}
