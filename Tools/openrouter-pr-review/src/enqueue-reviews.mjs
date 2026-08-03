import { GitHubClient } from "./github-client.mjs";
import { reviewedDecisionForSHA } from "./review-policy.mjs";

const repository = process.env.GITHUB_REPOSITORY;
const token = process.env.GITHUB_TOKEN;
if (!repository || !token) {
  throw new Error("GITHUB_REPOSITORY and GITHUB_TOKEN are required.");
}

const github = new GitHubClient({ repository, token });
const pullRequests = await github.listOpenPullRequests();

for (const pullRequest of pullRequests) {
  const reviews = await github.listReviews(pullRequest.number);
  if (reviewedDecisionForSHA(reviews, pullRequest.head.sha)) {
    console.log(`PR #${pullRequest.number}: current head already has an automated decision.`);
    continue;
  }
  await github.dispatchWorkflow(
    "openrouter-pr-review.yml",
    process.env.GITHUB_REF_NAME || "main",
    { pr_number: String(pullRequest.number) }
  );
  console.log(`PR #${pullRequest.number}: dispatched review for ${pullRequest.head.sha}.`);
}
