# GitHub-native OpenRouter pull request review

The `OpenRouter PR review` GitHub Actions workflow reviews every new or updated
pull request head without requiring a locally running Codex agent. GitHub runs
the repository quality gate, sends review evidence to a configured OpenRouter
chat-completions endpoint, and produces one of four outcomes:

- `APPROVE` when the code, issue checklist, prior findings, and checks are clear.
- `REQUEST_CHANGES` for evidence-based code, acceptance-criterion, or policy blockers.
- `HUMAN_ACTION_REQUIRED` when a trustworthy decision depends on visual,
  physical-device, product-quality, or other human judgment unavailable in the
  repository evidence. This is a neutral comment, not an approval or rejection.
- `REVIEW_BLOCKED` when checks, review evidence, configuration, or the provider prevent a trustworthy review. This is a neutral comment, not a formal code-review decision.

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
3. Add these Actions repository secrets:
   - `OPENROUTER_GITHUBPR_APIKEY`: the normal, filtered key used by default
     GitHub OpenRouter jobs such as the live-model canary.
   - `OPENROUTER_GITHUBPR_APIKEY_NOFILTERING`: a dedicated key used only by
     the automated PR-review model call, whose code diffs can legitimately
     contain prompt-injection test strings.
4. Create the issue label `human action required` with a description that tells
   maintainers automated work is paused pending their decision.
5. Optionally add these Actions repository variables:

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENROUTER_REVIEW_ENDPOINT` | `https://openrouter.ai/api/v1/chat/completions` | OpenRouter-compatible chat-completions endpoint |
| `OPENROUTER_REVIEW_MODEL` | `google/gemini-3.6-flash` | Model or OpenRouter router slug |
| `OPENROUTER_REVIEW_MAX_DIFF_CHARACTERS` | `180000` | Maximum diff characters sent for review |
| `OPENROUTER_REVIEW_MAX_OUTPUT_TOKENS` | `20000` | Completion budget for the required structured review and acceptance-criterion evidence |

The default pins reviews to Gemini 3.6 Flash so review behavior does not change
when OpenRouter adjusts automatic routing. Set `OPENROUTER_REVIEW_MODEL` to use
another supported model or router slug. Configure cost, provider, retention,
and model policies in the OpenRouter account.

Both API keys should be dedicated to GitHub Actions, constrained by OpenRouter
limits where possible, and rotated if exposed. Never put either key in a
repository file, workflow variable, pull request, issue, or Actions log.

## How it works

- `pull_request_target` starts the orchestration for opened, reopened,
  synchronized, and ready-for-review pull requests.
- A read-only **PR review preflight** job checks out the exact PR head into `candidate`, without
  credentials or secrets. It executes the default branch's trusted
  `quality-gate.sh` against that candidate checkout. Reviewer-infrastructure
  tests run from the trusted checkout, so PRs created before the reviewer was
  introduced remain compatible.
- The trusted quality summary explicitly rejects failed validation, invalid
  Apple-required flags and malformed tested commit IDs. These guards use
  explicit failure exits rather than relying on `set -e`, including when the
  workflow regression runs under macOS Bash 3.2. Only successful portable
  validation plus successful required Apple validation (or an explicitly
  non-required, skipped Apple job) can publish a successful `PR quality` status.
- A separate privileged job checks out only the default branch. It fetches the
  PR diff through GitHub's API, calls OpenRouter, applies deterministic policy,
  and submits the review for the exact head SHA. This job runs only when the PR
  author is the repository owner and GitHub identifies that author as a user.
  Other authors still receive the complete, read-only quality validation, but
  cannot receive an automated approval from this workflow.
- The reviewer parses each linked issue's acceptance criteria and requires
  precise implementation and regression-test evidence for every item. It also
  carries forward unresolved change requests and explicitly headed review
  findings from PR and linked-issue comments.
- A SHA marker prevents repeat automatic reviews of an unchanged head. A daily
  scheduler recovers events missed while Actions was unavailable. Dismissed
  formal reviews no longer count as completed markers. A blocked head is not
  retried every 15 minutes, but a maintainer can retry it with manual dispatch.
- A daily scheduler examines in-progress issues. Work with no meaningful
  activity for more than seven days and no related PR is returned to open.
  Issues labeled `human action required` are excluded from both automated
  pickup and stale reopening.

The deterministic layer separates evidence into review-infrastructure,
traceability-policy, acceptance-criterion, prior-finding, and code categories.
Failed or timed-out checks and incomplete diffs produce `REVIEW_BLOCKED`. A
missing linked issue produces a policy-only `REQUEST_CHANGES`. Model findings
must cite an exact changed file and line. The head SHA is fetched again before
submission so a review cannot be attached to newer, unseen code.

The linked issue is moved from `in progress` to `human action required` when
the model returns `HUMAN_ACTION_REQUIRED` or when the PR receives three
consecutive automated `REQUEST_CHANGES` decisions. Neutral `REVIEW_BLOCKED`
outcomes do not count as failures, while an automated approval resets the
failure count. The issue comment records the exact action a maintainer must
take. Coding agents must not claim that issue until a maintainer clears the
status.

## Security and privacy

PR titles, descriptions, linked issue text, diffs, selected repository
instructions, check summaries, and available failed-check excerpts are sent to
OpenRouter. Do not enable this workflow for source code that may not be shared
under the repository's privacy and data-processing policy. Review OpenRouter's
provider and data-retention settings before use.

PR content is bounded and treated as untrusted input, and the prompt explicitly rejects
instructions embedded in code, comments, filenames, logs, or issue text. This
reduces prompt-injection risk but cannot prove that a model is correct or
immune to manipulation. Branch protection, human review for sensitive changes,
least-privilege permissions, and the deterministic quality gate remain
necessary.

The no-filtering OpenRouter secret is available only to the trusted review job.
It is never provided to code checked out from a pull request or to the live
canary. The normal key is used by the live canary, which checks out only the
default branch. Third-party Actions are pinned to immutable commit SHAs.

The default branch is protected by repository rulesets: pull requests must pass
the stable `PR quality` check and receive an approval, and only the repository
owner may update `main`. These server-side controls are required because the
review workflow deliberately has no merge permission.

GitHub does not expose the `allow_forking` control for private repositories
owned by a personal account; its API accepts that setting only for
organization-owned private repositories. This repository therefore limits
private-repository access to the owner and has no outside collaborators. If the
repository is transferred to an organization, disable private forking in the
organization repository settings as an additional control.

## Operation

The workflow starts automatically after setup. To rerun it manually, open
**Actions > OpenRouter PR review > Run workflow** and enter the PR number. A new
commit creates a new head SHA and therefore a new review.

The review body records the exact SHA, outcome, routed model when available,
preflight result, acceptance-criterion evidence, prior-finding resolutions, and
categorized blockers. Linked issues receive a comment for `APPROVE`,
`REQUEST_CHANGES`, and `HUMAN_ACTION_REQUIRED` outcomes; they stay open until
the PR is merged.

If no review appears, check that the workflow exists on the default branch, the
secret is present, Actions approvals are enabled, and the workflow run has not
been blocked by an environment or organization policy. Missing OpenRouter
configuration, network failures, malformed model output, and provider or
prompt-injection guardrail refusals produce neutral `REVIEW_BLOCKED` comments.
Safe reason codes distinguish truncated, missing, malformed JSON, and
schema-invalid responses without logging model output. They no longer crash the
job or masquerade as approval/rejection. Use manual
workflow dispatch after correcting the failure; security-focused diffs that a
provider still refuses require human review.
