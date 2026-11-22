# Mutation runner review

This restores a bounded, manual mutation check for issue #102. It does not close
the whole quality audit or establish a whole-application score.

## Immutable inputs

- Source: [Muter `28f31592fc2779fa69a7c373aaa765106782d70a`](https://github.com/muter-mutation-testing/muter/tree/28f31592fc2779fa69a7c373aaa765106782d70a).
- The archive SHA-256 and separate `Package.resolved` SHA-256 are checked against
  `scripts/muter-pin.json` before compilation. Swift uses `--force-resolved-versions`;
  the lockfile is checked again afterward. No Homebrew tap, trust command, moving
  branch checkout or binary fallback is used.
- `scripts/muter-compatibility.patch` backports the one-line assertion-log fix from
  [upstream `7f1f258`](https://github.com/muter-mutation-testing/muter/commit/7f1f2584e0a27fc05c952a5c8cdd52b10cc9513f).
  It also rewrites child blocks before wrapping their parent, preserving nested
  mutation activation. It also swaps the complete else-expression of an unresolved ternary, rather
  than its first operand. Each change has a failing-before/passing-after probe.
  Applying them requires an exact patch with zero fuzz. The patch checksum is
  included in each run's provenance. Runtime crashes remain distinct.

## Why this revision

A local activation probe against upstream `7f1f258` found two relational
mutations but reported both as survivors. The asserted `value > 0` function
remained unchanged in the copied source. The later memory optimization reparses
syntax nodes in `ApplySchemata`, while `SchemataMutationMapping` keys mappings by
syntax-node identity. The reviewed earlier revision retains the parsed syntax
used to discover the mutation points. Its dependency lockfile is identical.

A second probe exposed an older nested-block defect: wrapping a parent before
visiting its children changes syntax identities, so inner side-effect removal
was reported as surviving without being activated. The compatibility patch
visits children first and uses that instrumented body as the unmutated branch.
The mutated parent branch still contains its single requested mutation.

A third probe reproduces invalid generated Swift for a ternary whose branches
contain comparisons. The upstream swap moved only the first else operand,
leaving its operator behind. The patch moves the entire else-expression and
replaces its complete range with the original then-expression.

Every run must execute the same four-function probe and produce exactly six
assertion kills (including nested relation/side-effect mutations and the complete
ternary branches) and one survivor. A missing kill, crash, missing result or extra result prevents project
execution. Changing the pin requires rerunning
this probe; a successful build or an upstream aggregate score is insufficient.

## Reviewed execution and reporting paths

The review covered the package/lockfile, CLI/configuration loading, source-copy
and mutation application, process execution, update check, baseline test guard,
timeouts, and individual JSON outcomes. Update checking is disabled. Only a
tracked-file copy is mutated; checkout metadata, ignored files and inherited
credentials are excluded. Archive traversal, links and checksum changes are
rejected. Workflow jobs are disposable GitHub-hosted runners with read-only
repository permission, no persisted checkout credentials and no model secrets.
This is a scoped source review, not an independent audit of every transitive
Swift dependency; their revisions are locked and building remains third-party
code execution.

Muter's native score counts runtime errors as kills. The repository adapter
ignores it, requires complete individual outcomes for the declared file,
rejects duplicates and unknown states, and enforces 40% with crashes fatal and
timeouts/uncovered outcomes in the denominator. The retained HTML is generated
from these corrected results, with escaped content, rather than displaying the
upstream aggregate. Source commit, working-tree diff hash, tool pin, patch hash,
scope and operators are recorded alongside the logs.

## Scope and limitations

The first workflow covers the five files already subject to critical coverage
floors, separately, with all four operators supported by this Muter version.
All offline package tests run, and uncovered mutation points are not filtered
out. This is narrower than full application/platform mutation coverage and is
not equivalent to the inactive previous tool's seven-operator configuration.
No coverage or mutation-score threshold is reduced. The check is manual until
execution cost and survivors have been assessed. Missing reports, baseline
failures, activation failures and timeouts fail visibly and retain logs.

## Qualification evidence

The initial prompt-injection-validator experiment reported 19 kills and five
survivors (79.17%), but survivor inspection contradicted existing hex/source-map
tests and exposed the nested activation defect. That score is **provisional and
not release evidence**. It must not be substituted for a run using the corrected
activation fixture and patch. Both the failed qualification evidence and the
corrected result are retained separately; no test or threshold is weakened.


### Local qualification, 3 October 2026

| Scope | Assertion kills | Survivors | Timeouts | Score |
| --- | ---: | ---: | ---: | ---: |
| HealthDataImporterEngine.swift | 2 | 1 | 0 | 66.67% |
| DocumentTokenizer.swift | 26 | 18 | 0 | 59.09% |
| HealthKitValidation.swift | 1 | 0 | 0 | 100.00% |
| PromptInjectionValidator.swift | 23 | 1 | 0 | 95.83% |
| ImportedFileStore.swift | 17 | 6 | 1 | 70.83% |

All five meet the unchanged 40% floor; none reports a crash or compile-error
outcome. The storage timeout remains in the denominator and is not a kill.
The engine and validation-entry-point denominators are small; these are scoped
results, not whole-platform or whole-application qualification.

The prompt-validator run used the checked-in wrapper end to end. The remaining
runs reused the locally built, checksum-recorded tool in independent temporary
copies, with the same cleared environment, all offline package tests and report
adapter. This was a sequential local qualification, not a single remote workflow
run. Engine/tokenizer/validation used source commit `0bc2d67`; storage used that
same application/test source plus the recorded ternary-tool patch. The prompt
run records its earlier base and working-tree diff separately. Rebase onto
`cef727f` changes only the already-merged UI regression and README, not package
application/test source. Exact commit, patch/diff/binary hashes where applicable,
raw results, generated reports and logs are retained with each local run.

The initial storage attempt failed baseline compilation due to the partial
ternary swap; it has no score. The corrected run is separate evidence, with a
synthetic regression that fails before the patch and passes afterward. The
26 surviving mutants remain follow-up work: engine partial-input acceptance,
tokenizer boundaries/side effects, prompt finding aggregation, and storage
listing/order/cleanup behavior. A survivor must be assessed for observable
behavior and an appropriate regression; equivalent mutations must be justified,
not silently deleted or excluded.

### Current-main workflow, 6 November 2026

The first complete GitHub workflow qualification ran at
`19dc2ed8a6b511c445411c001c5273e0929b19d5`. All five existing scopes passed their
unchanged floors. The 26 survivors and one storage timeout were reproduced, not
resolved by a passing workflow. See the
[exact results and point-by-point disposition](MUTATION_QUALIFICATION_2026-11-06.md).
That document distinguishes new regression coverage from unresolved equivalence,
concurrency and timeout work. Issue #293 remains open until the remaining
requirements are assessed and verified.
