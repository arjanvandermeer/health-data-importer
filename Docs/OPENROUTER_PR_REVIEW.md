# GitHub-native OpenRouter pull request review

The `OpenRouter PR review` GitHub Actions workflow reviews every new or updated
pull request head without requiring a locally running Codex agent. GitHub runs
the repository quality gate, sends review evidence to a configured OpenRouter
chat-completions endpoint, and submits either an `APPROVE` or
`REQUEST_CHANGES` pull request review.

The workflow never merges a pull request and never writes to its branch. A
maintainer or separate merge automation remains responsible for merging.

## Repository setup

1. Merge the workflow into the default branch. `pull_request_target` workflows
   are loaded from the default branch, so the workflow cannot review its own
   first pull request.
2. Open **Settings > Actions > General > Workflow permissions**. Enable
   **Allow GitHub Actions to create and approve pull requests**. Keep the
   repository's default `GITHUB_TOKEN` permission read-only; the workflow grants
   narrowly scoped permissions per job.
3. Add an Actions repository secret named `OPENROUTER_GITHUBPR_APIKEY`.
4. Optionally add these Actions repository variables:

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENROUTER_REVIEW_ENDPOINT` | `https://openrouter.ai/api/v1/chat/completions` | OpenRouter-compatible chat-completions endpoint |
| `OPENROUTER_REVIEW_MODEL` | `openrouter/auto` | Model or OpenRouter router slug |
| `OPENROUTER_REVIEW_MAX_DIFF_CHARACTERS` | `180000` | Maximum diff characters sent for review |

`openrouter/auto` lets OpenRouter select a suitable model. To control cost,
providers, retention, or allowed models, configure those policies in the
OpenRouter account or replace the variable with a specific model slug.

The API key should be dedicated to this workflow, constrained by OpenRouter
limits where possible, and rotated if exposed. Never put it in a repository
file, workflow variable, pull request, issue, or Actions log.

## How it works

- `pull_request_target` starts the orchestration for opened, reopened,
  synchronized, and ready-for-review pull requests.
- A read-only **PR review preflight** job checks out the exact PR head into `candidate`, without
  credentials or secrets. It executes the default branch's trusted
  `quality-gate.sh` against that candidate checkout. Reviewer-infrastructure
  tests run from the trusted checkout, so PRs created before the reviewer was
  introduced remain compatible.
- A separate privileged job checks out only the default branch. It fetches the
  PR diff through GitHub's API, calls OpenRouter, applies deterministic policy,
  and submits the review for the exact head SHA.
- A SHA marker prevents repeat reviews of an unchanged head. A 15-minute
  scheduler recovers events missed while Actions was unavailable. Dismissed
  reviews no longer count as completed markers, allowing a maintainer to retry
  a review invalidated by an infrastructure failure.
- A daily scheduler examines in-progress issues. Work with no meaningful
  activity for more than seven days and no related PR is returned to open.

The deterministic layer requests changes when the trusted quality job fails,
the PR has no explicit linked issue, the diff is truncated, the model requests
changes, or the model reports a blocking finding. The head SHA is fetched again
before submission so a review cannot be attached to newer, unseen code.

## Security and privacy

PR titles, descriptions, linked issue text, diffs, selected repository
instructions, check summaries, and available failed-check excerpts are sent to
OpenRouter. Do not enable this workflow for source code that may not be shared
under the repository's privacy and data-processing policy. Review OpenRouter's
provider and data-retention settings before use.

PR content is treated as untrusted input and the prompt explicitly rejects
instructions embedded in code, comments, filenames, logs, or issue text. This
reduces prompt-injection risk but cannot prove that a model is correct or
immune to manipulation. Branch protection, human review for sensitive changes,
least-privilege permissions, and the deterministic quality gate remain
necessary.

The OpenRouter secret is available only to the trusted review job. It is never
provided to code checked out from a pull request. Third-party Actions are pinned
to immutable commit SHAs.

## Operation

The workflow starts automatically after setup. To rerun it manually, open
**Actions > OpenRouter PR review > Run workflow** and enter the PR number. A new
commit creates a new head SHA and therefore a new review.

The review body records the exact SHA, final decision, routed model, preflight
result, findings, and deterministic blockers. Linked issues receive a comment
with the decision and review URL; they stay open until the PR is merged.

If no review appears, check that the workflow exists on the default branch, the
secret is present, Actions approvals are enabled, and the workflow run has not
been blocked by an environment or organization policy. OpenRouter failures are
reported as failed workflow runs and do not produce a false approval.
