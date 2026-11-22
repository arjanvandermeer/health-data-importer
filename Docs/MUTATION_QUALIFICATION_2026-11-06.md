# Current-main mutation qualification

## Baseline and provenance

Issue: [#293](https://github.com/arjanvandermeer/health-data-importer/issues/293).
This is partial qualification work, not a claim that the issue is complete.

The unchanged manual workflow ran on main commit
`19dc2ed8a6b511c445411c001c5273e0929b19d5`:
[run 42208863874](https://github.com/arjanvandermeer/health-data-importer/actions/runs/42208863874).
All five jobs completed successfully. The workflow retains each file's raw JSON,
adapted outcomes, HTML, survivor list, score, provenance and tool/smoke/mutation
logs for 14 days. Download them before expiry; this document is not a substitute
for the raw evidence.

All five downloaded provenance records were checked against the run SHA, the
checked-in tool pin and compatibility-patch SHA-256. Each records the empty
working-tree diff hash
`e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`.
Every activation smoke report contains exactly six assertion kills and one
survivor, with no other outcome. The reviewed wrapper checks their exact operator
and line identities before allowing project mutation execution.

No tool, patch, mutation operator, scope, test selection or 40% floor was changed.
Timeouts remain in the denominator, not in the assertion-kill count. Crashes and
compile errors are not silently accepted as kills.

## Current-main baseline results

| File | Assertion Kills | Survivors | Timeouts | Score |
| --- | ---: | ---: | ---: | ---: |
| HealthDataImporterEngine.swift | 2 | 1 | 0 | 66.67% |
| DocumentTokenizer.swift | 26 | 18 | 0 | 59.09% |
| HealthKitValidation.swift | 1 | 0 | 0 | 100.00% |
| PromptInjectionValidator.swift | 23 | 1 | 0 | 95.83% |
| ImportedFileStore.swift | 17 | 6 | 1 | 70.83% |

There are 96 scored points: 69 assertion kills, 26 survivors and one timeout.
No scope reports no-coverage, compile-error or infrastructure-crash outcomes.
The counts match the historical 3 October local qualification, but this is new
exact-main workflow evidence, not a relabeling of that historical run. These
five-file results do not establish whole-application or platform-adapter scores.

## Survivor assessment

Locations below refer to production source at the recorded baseline. The raw
report identity is `Sources/HealthDataImporterCore/<file>:<UTF8 offset>:<operator>`.
Production source is unchanged by the added tests, so those identities remain
comparable. A regression covering an observable case is not itself a claimed
new mutation score; candidate-run evidence must be reported separately in the
linked issue/PR before promoting a survivor to an assertion kill.

### Observable Gaps Covered By New Regressions

| File, Line, UTF-8 Offset | Operator | Observable Contract |
| --- | --- | --- |
| Engine 248, 10027 | ChangeLogicalConnector | A complete document must not claim partial-input consent even if the acceptance flag is true; partial input still requires explicit consent. |
| Tokenizer 111, 3537 | RemoveSideEffects | Separate documents and recovery after token-limit failure restart filename/email reserved tokens and clear old mappings/audit state. |
| Tokenizer 119, 3908 | RemoveSideEffects | Standalone filename tokenization records both typed audit entries with exact UTF-16 lengths, including a non-BMP filename character. |
| Tokenizer 353, 13871 | RelationalOperatorReplacement | A decimal followed by an unknown alphanumeric suffix keeps the entire decimal as one numeric source span. |
| Tokenizer 357, 14064 | ChangeLogicalConnector | Both dot and comma decimal boundaries reject a suffix-only identifier match. |
| Tokenizer 474, 17566 | RelationalOperatorReplacement | An overlapping honorific must not expose the beginning of a labeled full name. |
| Prompt validator 144, 4585 | RemoveSideEffects | An obfuscated first occurrence and a later literal occurrence retain two distinct source findings, evidence strings and offsets. |
| Store 246, 8683 | ChangeLogicalConnector | Unrelated JSON files do not become corrupt-metadata warnings. |
| Store 247, 8780 | RelationalOperatorReplacement | Corrupt-metadata issues are reported in deterministic metadata-filename order. |
| Store 278, 10090 | RelationalOperatorReplacement | Timestamp comparison is selected only for unequal dates; equal dates use the UUID tie-break. |
| Store 280, 10201 | RelationalOperatorReplacement | Newer uploads precede older uploads, independently of UUID order. |
| Store 280, 10216 | SwapTernary | Distinct-date and equal-date comparator branches cannot be exchanged. |

Eight new test functions cover these contracts, using synthetic input, fixed
archive UUIDs/dates and injected offline model results. Parameterized cases cover
both decimal separators, both original-presence states and all four
partial-source/acceptance combinations. No approved fixture expectations,
production behavior, privacy checks or thresholds were changed.

### Unresolved, Not Declared Equivalent

| File, Lines, UTF-8 Offsets | Operator | Required Remaining Assessment |
| --- | --- | --- |
| Tokenizer 142/147/148/156/157/158/163/164/165/166; 5157/5445/5535/5952/6044/6137/6421/6517/6614/6699 | ChangeLogicalConnector | Ten overlap-filter survivors may be masked by the final non-overlap selection, or need adversarial cross-category inputs. An equivalence proof or observable counterexample is still required for each; no exclusion is authorized. |
| Tokenizer 470/471; 17446/17502 | RelationalOperatorReplacement | Establish whether same-start, different-end ranges can reach these comparators through supported collectors. Repeated identical ranges alone do not prove equivalence. |
| Tokenizer 522; 19908 | RelationalOperatorReplacement | Determine whether changing number-word search order changes any complete segmentation. Backtracking suggests redundancy, but no universal equivalence claim is made. |
| Store 378; 14142 | RemoveSideEffects | Removing the operation lock survived the existing concurrent test. This is a concurrency-test gap, not an equivalent mutation. A deterministic synchronization boundary or reproducible interleaving is still needed; no timing-based retry test was added. |

These 14 baseline survivors remain explicitly open even if the new regression
targets are subsequently killed. A passing 40% floor is not a disposition for
them.

## Storage timeout

The mutation at Store line 40, UTF-8 offset 1468,
`RelationalOperatorReplacement`, timed out again. It changes the `hasOriginal`
predicate; it is not an assertion kill or an equivalent mutation. A direct,
parameterized original-presence regression was added for both timestamp states,
but that does not explain or erase the full-run timeout. Preserve the original
timeout report/logs and assess any candidate-run timeout separately. Do not
increase the timeout or reduce the floor to turn this result green.

## Delivery And Limits

The issue/PR must retain both baseline and candidate results, regression proof,
full quality-gate results, coverage impact and remaining findings. This work
does not complete #293 until the unresolved survivor and timeout requirements
are addressed. Use a non-closing PR link while those requirements remain.

No live-model request, signed-device check, visual-baseline approval, production
Quick Look qualification, release build or TestFlight distribution is established
by these offline mutation runs. No source health document, credential or patient
content belongs in the qualification evidence.

## Storage Timeout Checkpoint Follow-Up

After the partial qualification merged, an isolated probe on main
`16bbf28205d3be08f26c71fb36175c0b30362340` applied only the reported
`originalRemovedAt == nil` to `!= nil` mutation. With the existing test source,
the credential-cleared full offline test command reached the unchanged
120-second limit. The re-analysis cancellation test was waiting without a
deadline for retrieval to start, although the inverted original-presence flag
had already caused the view model to reject re-analysis before retrieval.

The test now requires both retrieval-start and retrieval-return signals within
five seconds. Missing signals fail the test; they do not skip any assertions or
permit successful completion. Failure cleanup cancels the import and releases
the retrieval gate. All existing checks for single retrieval, no processing,
temporary-file cleanup and cancelled state remain. Production source, provider
timeouts and mutation limits are unchanged.

A bounded overload of the test-only `AsyncSignal` checks a monotonic deadline
and cancellation without leaving an uncancellable continuation. Seven new
regressions cover an existing signal, an expired/missing signal, deterministic
clock advancement, delivery while paused, cancellation, pause failure and
invalid/non-finite deadlines. The legacy indefinite overload is unchanged for
other tests; this is not a claim that every asynchronous test wait is bounded.

With the checkpoint changes, the same deliberate mutant completed the full
offline test command with assertion failures instead of a timeout. The named
re-analysis test reported its missing-start assertion after 5.740 seconds;
the previously unflushed date/source tests also completed. The correct
production source passes the focused tests. The deliberate source mutation was
restored in the disposable checkout and is not part of the published changes.

Fresh scored storage-only evidence, exact candidate SHA and full quality-gate
results must be linked from the follow-up PR/issue before promoting this
historical timeout to an assertion kill. The historical report remains intact.
The 13 tokenizer survivors and storage-lock survivor remain separate open work.

## Sensitive Overlap Regression Follow-Up

A new test-only follow-up starts from main
`9ed409f631d5f147b60ad07426c355a485ca2bf1`. The tokenizer's production source is
unchanged. The historical thirteen-survivor inventory above remains the
qualification snapshot, not a waiver or a newly claimed score.

Four regression functions exercise seven supported cross-category cases:

- A `Dr` or `Prof` name candidate begins before, and overlaps, the local part of
  `Alex.Sample1985@example.org`. The complete email must retain its reserved
  email token; a shorter name replacement must not expose its suffix.
- The same honorific/name overlap precedes `Https://example.org/report1985`.
  The complete URL must retain its reserved URL token.
- A Unicode letter precedes `12alex@example.org`, forming a larger identifier
  candidate that starts before the ASCII email match. The existing email span
  still wins in full. These cases preserve the existing ASCII-email boundary;
  they do not claim new internationalized-email recognition.
- A name candidate in `Dr Abc123` begins before an identifier. The complete
  identifier must win, rather than leaving its digits outside the replacement.

The final non-overlap selector prefers earlier starts. It cannot be assumed to
repair a weakened earlier filter when the lower-priority candidate starts before
the protected span. These supported cases therefore test a boundary that
same-start or wholly contained matches do not establish.

Each case checks exact redacted output, the complete original token mapping,
one correctly typed audit entry with exact UTF-16 source location/length, an
audit that does not contain the source value, and exact detokenization. A
non-BMP prefix exercises the distinction between character and UTF-16 offsets.
All cases pass on unchanged production code without modifying existing corpus
fixtures, operators, scopes, timeout limits, privacy rules or coverage floors.

Fresh scored tokenizer-only evidence and exact candidate SHA must be published
in the linked PR/issue before promoting any historical survivor to an assertion
kill. Other file scopes are not requalified by this follow-up. The remaining
tokenizer range-order/overlap/number-word assessments and storage lock gap stay
open unless separately demonstrated and scored; this remains a partial issue
delivery with no unproven equivalence claims.

## Storage Operation-Lock Follow-Up

This bounded pass starts at main
`cf8c09fba618bed2ccc94bce39fb43e09d5bd7e3`. The historical storage lock-removal
survivor above is a genuine missing assertion, not an equivalent mutation. The
existing concurrent test uses different records, so successful final contents
alone do not establish that each critical section holds its operation mutex.

The internal I/O-injection initializer now accepts a real `NSLock`, defaulting
to a fresh native lock as before. The public initializer, operation guard,
shared-lock semantics of copied stores and I/O behavior are unchanged. No
replacement lock, subclass, public API, timing hook or scheduling delay is added.

Four regression functions exercise six cases. At existing copy/metadata-write
boundaries they use the native mutex's nonblocking `try()` to assert that the
store already holds it. Unexpected successful probes are immediately unlocked,
so the observation itself does not retain the mutex. Real copies and atomic
metadata writes still occur. The cases cover storing, retrieval, original
removal, and copy/metadata failures after partial output has been written.
They also require release after success/failure, verify exact original bytes,
date/output metadata and original-removal timestamps, and check partial-file
cleanup. A failed release assertion returns before attempting another locked
operation, rather than adding an indefinite wait. The existing concurrent test
is preserved unchanged.

The unchanged pinned storage runner on this exact main baseline reported
23 assertion kills, one survivor and zero timeouts (95.83%). Its only survivor
was `RemoveSideEffects` at byte 14142 / line 378, removing
`operationLock.lock()`. With the new regressions, a controlled removal of only
that call produced eight ordinary assertion failures across all four functions,
without a timeout or crash. The call was immediately restored before final
validation; the deliberate fault is not part of the candidate.

The first hosted validation of this follow-up caught a nondeterministic fixture:
the new retrieval test used the wall clock and required complete record equality
after JSON epoch-seconds persistence. A deterministic synthetic reproduction
showed `Double(800_000_000).nextUp` reference-date seconds decoding as
`800000000`, while the original bytes, identifier and digest were unchanged. This pre-existing
sub-microsecond persistence precision limit is not fixed or waived here.
The new lock fixtures now supply explicit epoch timestamps with an exactly
representable fractional second. All complete-record, native-mutex and byte
assertions remain, with extra timestamp assertions; no tolerance or production
date normalization is introduced. The failed hosted run and diagnostic must
remain linked, and final qualification must use the corrected head rather than
claiming the earlier observed mutation score proves deterministic validation.

Fresh baseline/candidate storage-only scores and exact source SHA evidence must
be published in the linked PR/issue before promoting the survivor to an
assertion kill. The initializer change shifts later UTF-8 mutation coordinates;
qualification must map those shifts explicitly and retain every operator/point,
not claim raw ID equality or silently remove points. No floor, fixture, timeout,
privacy safeguard or source traceability rule changes. The nine tokenizer
survivors plus tokenizer timeout remain separate unresolved work, and the other
four scopes are not requalified by this follow-up.

## Numeric And Identifier Overlap Follow-Up

This test-only follow-up starts from main
`ced8ed4705c332fec2e1c42fd8697bf05c2e61c3`. Two regression functions cover
four synthetic cases, without changing the tokenizer or its fixtures:

- An honorific/name match starts before a slash or caret numeric compound.
  The compound keeps its entire numeric token rather than losing a prefix to
  the earlier name match. These cases reinforce already-tested name-filter
  mutations; they are not counted as newly killed mutants.
- A signed numeric prefix begins before and overlaps a whole alphanumeric
  identifier. The identifier takes one token for the exact complete original,
  with the adjacent plus or minus sign retained. A lower-priority signed
  number must not win by starting earlier.

The cases require exact redacted output, a complete token map, a single typed
audit entry with the exact UTF-16 location and length after a non-BMP prefix,
no source value in audit metadata, and exact detokenization. They do not change
numeric or unit handling, source references, coverage floors, mutation
operators, scopes, or timeouts.

The linked issue/PR records fresh baseline and candidate outcomes, exact SHAs
and retained evidence before assigning any new assertion kills. Other scopes
are not requalified. A timeout is not an assertion kill or an equivalence
claim; the historical evidence remains intact.

## Current-Main Tokenizer Search-Order Audit

The unchanged pinned runner ran locally on clean main
`d5e7fd3bed122169a018d6fe7f1639393e211306`:

```sh
python3 scripts/run-mutation-tests.py --file DocumentTokenizer.swift --artifacts <new-directory>
```

The activation probe passed (six assertion kills and one survivor). The
tokenizer had **37 assertion kills, seven survivors and zero timeouts**
(37/44, **84.09%**). The exact point IDs, reported positions, operator snapshots
and outcomes all match the retained #309 candidate run at
`93af14ddc1312bdd9c61a306e830ff4c507ed1c5`. There were no crash, compile-error
or no-coverage results. The local evidence retains both reports, exact-point
comparison, provenance, smoke logs and the dictionary audit. The raw
current-main report SHA-256 is
`97a63caa73c55b1ec0e7cbbf4f9ae6779c3c3737d3dd2ac65d3bfae952ecaa0c`.

### Why the number-word order mutation survives

The runner's line-522 point `19908` reverses the length comparison
in `numberWordsByLength`. The tokenizer source SHA-256 is
`73c262c80f6cb610b7644d401aa020579129aea38193d08d2de26a07967f492b`.
The search returns the first **complete** parse, backtracking after failed
prefixes. Its fixed dictionary of 31 words has nine proper-prefix pairs:

| Shorter prefix | Longer word(s) | Remaining letters |
| --- | --- | --- |
| eight | eighteen, eighty | een, y |
| four | fourteen | teen |
| nine | nineteen, ninety | teen, ty |
| seven | seventeen, seventy | teen, ty |
| six | sixteen, sixty | teen, ty |

Enumerating all pairs of literal dictionary words produced exactly the four
tails above. For every tail and every dictionary word, neither starts with the
other. The same check detects the conflict in the control dictionary
`a, ab, b`. If two complete parses first diverged, their next words would
have to be a shorter prefix and its longer match. The shorter parse's
following word must then either start with the tail or be a prefix of it.
Both are impossible. Therefore any successful parse has exactly one sequence
of segments, regardless of search order; failed parses remain failures.
Standalone whole words are handled before the search.

For this dictionary, the mutation is equivalent for observable segment and
redaction output, including exact source spans and detokenization. This is
not a claim about runtime cost, timeouts, or a future dictionary. The point
remains a survivor in the score, not a kill or an exclusion. No new regression
is needed for a documentation-only equivalence assessment. No production,
test, fixture, tool, operator, timeout or floor changed.

The six other tokenizer survivors (6421, 6517, 6614, 6699, 17446, 17502)
remain open. Offset 6614 survived again; the historical timeout's cause is
not established. This local run does not requalify other files or establish
hosted, live-model or device validation.
