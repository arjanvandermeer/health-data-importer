# Synthetic layout replay and release checkpoint

For #326, run `node scripts/score-layouts.mjs` and
`node --test scripts/score-layouts.test.mjs`. This supplements the Swift v2
golden corpus (locale, duplicates, decision boundaries, supported metrics and
adversarial text) and normal/out-of-range provider parity cases. It scores
hand-authored synthetic outputs independently of the model and Swift validator.
It cannot establish real provider performance.

In TestCorpus/layouts, each tuple records one-based line:column (pipe separated),
metric, literal value, unit or null, collection date and decision. Only the first
prediction at a location can match. Precision divides exact extractions by all
predictions, recall by all expected rows. Decision errors compare matched
locations independently. An accepted wrong extraction, duplicate, extra or
non-accepted reference counts as an unsafe acceptance.

| Language and layout | Exact | Precision | Recall | Date errors | Unit errors | Decision errors | Unsafe accepted |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Dutch multi-date | 3/4 | 75% | 75% | 1 | 0 | 0 | 1 |
| English dated list | 4/4 | 100% | 100% | 0 | 0 | 0 | 0 |

The Dutch error is deliberately seeded. Tests pin the replay and check source
cells. Review any change in scores against the original lines. Block new unsafe
acceptances or date/unit errors and investigate falling precision or recall.
Keep the missing-unit pressure example rejected. It provides no evidence about
a particular TestFlight document (#279).

## Release evidence for #296 and #320

Baseline 9ace4bf4e26d5bb85c198b5a4cd34276ff228c4d. GitHub reported successful
Xcode Cloud archive and Cloudflare build checks. Neither establishes device,
simulator, authenticated route or TestFlight behavior. No live provider calls
in this benchmark (no model selected, zero attempts, zero billed evaluation
cost). Live outcomes are unknown. The prior Gemini 3.8 Flash workbook
provider_error remains unretried. For a future bounded run use only the two
synthetic reports above, send lines only, record model ID and per-attempt cost
and errors, and keep device and hosted evidence separate.

## Follow-ups at this revision

- #277 remains sequenced after #320. ExtractionPromptBuilder filters
  unresolved candidates and requests appleHealthCategory. OpenRouterSchema
  requires that field. Test both provider contracts with the unsupported
  marker and absent pressure unit before changing classification ownership.
- #294. PLATFORM_ADAPTER_COVERAGE.md already inventories injected identity,
  deletion callbacks, metadata, partial saves and cancellation. The remaining
  boundary is delivery during native save/query and in-flight SDK generation.
  A late generated reply must never proceed to import after cancellation.
- #328. Use only decodable StoredImportedFile.processedOutput and accepted
  observationsForHealthSummary with a valid measurement date, finite canonical
  value, canonical unit and metric key. Label these archived results, without
  asserting HealthKit writes. Group by key and compatible unit. Deduplicate by
  contentSHA256 plus sourceOccurrenceID and metric, retaining distinct same-day
  occurrences. Omit ambiguous identities with a visible gap. Rebuild from
  the current file list on deletion. Zero points need an empty state and one
  point needs a dated value alone. Chart, accessible list and links remain open.
