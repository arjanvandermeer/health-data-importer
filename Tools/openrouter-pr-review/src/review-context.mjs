const acceptanceHeading = /^#{1,6}\s+acceptance criteria\s*$/i;
const reviewFindingsHeading = /^#{1,6}\s+(?:reopened\s+)?review findings\b/i;
const explicitScopeReservation = /\b(?:covered|tracked|handled|owned)\s+separately\b|\bremains?\s+separate\s+from\b|\boutside\s+(?:the\s+)?scope\b|\bout\s+of\s+scope\b/i;

export function acceptanceCriteriaForIssues(issues) {
  const criteria = [];
  for (const issue of issues) {
    const values = bulletsInSection(issue.body, acceptanceHeading);
    values.forEach((text, index) => {
      criteria.push({
        id: `issue-${issue.number}-criterion-${index + 1}`,
        issueNumber: issue.number,
        text,
        allowsNotApplicable: explicitScopeReservation.test(text),
      });
    });
  }
  return criteria;
}

export function priorFindingsForReview({
  reviews,
  pullRequestComments = [],
  linkedIssueComments,
  currentHeadSHA,
}) {
  const findings = [];
  const latestReviewByAuthor = new Map();
  const orderedReviews = [...reviews].sort((left, right) =>
    String(left.submitted_at ?? "").localeCompare(String(right.submitted_at ?? ""))
  );

  for (const review of orderedReviews) {
    const author = review.user?.login;
    if (!author) {
      continue;
    }
    const state = String(review.state ?? "").toUpperCase();
    if (state === "DISMISSED") {
      latestReviewByAuthor.delete(author);
    } else if (["APPROVED", "CHANGES_REQUESTED"].includes(state)) {
      latestReviewByAuthor.set(author, review);
    }
  }

  for (const review of latestReviewByAuthor.values()) {
    if (String(review.state).toUpperCase() !== "CHANGES_REQUESTED") {
      continue;
    }
    const parsed = blockingItemsFromReview(review.body);
    const values = parsed.length > 0
      ? parsed
      : ["A prior reviewer requested changes without structured finding details."];
    values.forEach((description, index) => {
      findings.push({
        id: `review-${review.id}-finding-${index + 1}`,
        source: "pull_request_review",
        sourceURL: review.html_url ?? null,
        description,
        reviewedHeadSHA: review.commit_id ?? null,
        currentHeadSHA,
      });
    });
  }

  appendStructuredCommentFindings({
    findings,
    comments: pullRequestComments,
    idPrefix: "pull-request-comment",
    source: "pull_request_comment",
    currentHeadSHA,
  });

  for (const entry of linkedIssueComments) {
    appendStructuredCommentFindings({
      findings,
      comments: entry.comments,
      idPrefix: `issue-${entry.issueNumber}-comment`,
      source: "linked_issue_comment",
      currentHeadSHA,
    });
  }

  return findings;
}

function appendStructuredCommentFindings({ findings, comments, idPrefix, source, currentHeadSHA }) {
  for (const comment of comments) {
    if (!reviewFindingsHeading.test(firstHeading(comment.body))) {
      continue;
    }
    const values = allBulletsBeforeNextHeading(comment.body);
    values.forEach((description, index) => {
      findings.push({
        id: `${idPrefix}-${comment.id}-finding-${index + 1}`,
        source,
        sourceURL: comment.html_url ?? null,
        description,
        reviewedHeadSHA: referencedSHA(comment.body),
        currentHeadSHA,
      });
    });
  }
}

export function boundedReviewContext({ reviews, pullRequestComments, linkedIssueComments }) {
  const relevantReviews = reviews.filter((review) => {
    if (String(review.state ?? "").toUpperCase() === "DISMISSED") {
      return false;
    }
    return !/<!-- openrouter-pr-review head:[0-9a-f]{40} decision:REVIEW_BLOCKED -->\s*$/i.test(review.body ?? "");
  });

  return {
    priorReviews: relevantReviews.slice(-20).map((review) => ({
      id: review.id,
      author: review.user?.login ?? "unknown",
      state: review.state,
      commitSHA: review.commit_id ?? null,
      submittedAt: review.submitted_at ?? null,
      body: truncate(review.body, 8_000),
    })),
    pullRequestComments: pullRequestComments.slice(-20).map((comment) => ({
      id: comment.id,
      author: comment.user?.login ?? "unknown",
      createdAt: comment.created_at ?? null,
      body: truncate(comment.body, 4_000),
    })),
    linkedIssueComments: linkedIssueComments.map((entry) => ({
      issueNumber: entry.issueNumber,
      comments: entry.comments.slice(-20).map((comment) => ({
        id: comment.id,
        author: comment.user?.login ?? "unknown",
        createdAt: comment.created_at ?? null,
        body: truncate(comment.body, 4_000),
      })),
    })),
  };
}

function bulletsInSection(value, headingPattern) {
  const lines = String(value ?? "").split(/\r?\n/);
  let inSection = false;
  let headingLevel = null;
  const bullets = [];

  for (const line of lines) {
    const heading = line.match(/^(#{1,6})\s+/);
    if (heading) {
      const level = heading[1].length;
      if (inSection && level <= headingLevel) {
        break;
      }
      if (headingPattern.test(line.trim())) {
        inSection = true;
        headingLevel = level;
      }
      continue;
    }
    if (!inSection) {
      continue;
    }
    const bullet = normalizedBullet(line);
    if (bullet) {
      bullets.push(bullet);
    }
  }
  return bullets;
}

function blockingItemsFromReview(value) {
  const lines = String(value ?? "").split(/\r?\n/);
  const findings = [];
  let section = null;
  for (const line of lines) {
    if (/^###\s+(?:deterministic blockers?|policy blockers?|acceptance-criterion blockers?|unresolved prior findings|code blockers?)\s*$/i.test(line.trim())) {
      section = "deterministic";
      continue;
    }
    if (/^###\s+findings\s*$/i.test(line.trim())) {
      section = "findings";
      continue;
    }
    if (/^#{1,3}\s+/.test(line) && section) {
      section = null;
      continue;
    }
    const bullet = normalizedBullet(line);
    if (!bullet) {
      continue;
    }
    if (section === "deterministic" || (section === "findings" && /\bBLOCKING\b/i.test(line))) {
      findings.push(stripMarkdown(bullet));
    }
  }
  return findings;
}

function firstHeading(value) {
  return String(value ?? "").split(/\r?\n/).find((line) => /^#{1,6}\s+/.test(line.trim()))?.trim() ?? "";
}

function allBulletsBeforeNextHeading(value) {
  const lines = String(value ?? "").split(/\r?\n/);
  let sawHeading = false;
  const bullets = [];
  for (const line of lines) {
    if (/^#{1,6}\s+/.test(line.trim())) {
      if (sawHeading) {
        break;
      }
      sawHeading = true;
      continue;
    }
    if (!sawHeading || /^Next step:/i.test(line.trim())) {
      continue;
    }
    const bullet = normalizedBullet(line);
    if (bullet) {
      bullets.push(stripMarkdown(bullet));
    }
  }
  return bullets;
}

function normalizedBullet(line) {
  const match = String(line).match(/^\s*(?:[-*+]\s+|\d+[.)]\s+)(.+)$/);
  return match?.[1].replace(/^\[[ xX]\]\s*/, "").trim() || null;
}

function stripMarkdown(value) {
  return String(value).replace(/\*\*/g, "").replace(/`/g, "").trim();
}

function referencedSHA(value) {
  return String(value ?? "").match(/Reviewed head:\s*`([0-9a-f]{40})`/i)?.[1] ?? null;
}

function truncate(value, maximumLength) {
  const text = String(value ?? "");
  return text.length <= maximumLength ? text : `${text.slice(0, maximumLength)}\n[CONTEXT TRUNCATED]`;
}
