export function issueActivity({ issue, comments, events, commits, relatedPullRequests, inProgressLabel }) {
  const timestamps = [issue.created_at];
  timestamps.push(...comments.filter(isMeaningfulComment).map((comment) => comment.created_at));
  timestamps.push(...events.filter(isMeaningfulEvent).map((event) => event.created_at));
  timestamps.push(...events.filter((event) =>
    event.event === "labeled" && event.label?.name === inProgressLabel
  ).map((event) => event.created_at));
  timestamps.push(...commits.map((item) => item.commit?.committer?.date).filter(Boolean));
  timestamps.push(...relatedPullRequests.map((pullRequest) => pullRequest.updated_at));

  const parsed = timestamps.map((value) => Date.parse(value)).filter(Number.isFinite);
  return {
    latestActivity: parsed.length > 0 ? Math.max(...parsed) : 0,
    hasPullRequest: relatedPullRequests.length > 0,
  };
}

export function shouldReopenIssue({ now, staleDays, activity }) {
  const threshold = staleDays * 24 * 60 * 60 * 1_000;
  return !activity.hasPullRequest && now - activity.latestActivity > threshold;
}

export function isHumanActionRequired(labels) {
  return labels.some((label) => {
    const name = typeof label === "string" ? label : label?.name;
    return /^(human[ -]?action[ -]?required)$/i.test(name ?? "");
  });
}

export function humanActionRequiredLabels(labels) {
  const names = labels
    .map((label) => typeof label === "string" ? label : label?.name)
    .filter((label) => label && !/^(in[ -]?progress|doing)$/i.test(label));
  if (!isHumanActionRequired(names)) {
    names.push("human action required");
  }
  return names;
}

export function isMeaningfulComment(comment) {
  const login = comment.user?.login ?? "";
  const body = comment.body ?? "";
  return comment.user?.type !== "Bot"
    && !login.endsWith("[bot]")
    && !body.startsWith("Reopened due to inactivity:")
    && !body.startsWith("OpenRouter PR review decision");
}

export function isMeaningfulEvent(event) {
  const login = event.actor?.login ?? "";
  return event.actor?.type !== "Bot"
    && !login.endsWith("[bot]")
    && ["committed", "cross-referenced", "referenced", "assigned"].includes(event.event);
}
