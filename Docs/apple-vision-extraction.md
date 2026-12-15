# Apple Vision Document Extraction

Apple Vision is the default for new app settings. Existing persisted selections,
including Apple Foundation Models, remain explicit choices. Choose Apple Vision
in Settings to switch an existing installation. The CLI accepts
`--provider apple-vision` or `LLM_PROVIDER=apple-vision`.
Apple Vision remains available in builds with managed hosting disabled. Saved
analysis provenance identifies it as Apple Vision and on-device processing;
existing Apple Foundation and hosted provenance is preserved.

## Processing

PDF pages are rendered in memory, with their longer edge limited to 3,200 pixels,
and read sequentially using `RecognizeDocumentsRequest` on iOS/macOS 26 or newer.
This Vision API is independent of the generative Foundation Models provider.
Other supported document formats continue using their existing local readers.
Photo-file imports are not added by this change.

The reading stage retains lines, table cells, row/column ranges, normalized
page regions, and any selectable PDF text in `ImportedDocument.layout`. Original
layout JSON is available in `ProcessedImport.processingData.documentLayoutJSON`;
it is sensitive source data, not model input. It follows the existing in-memory
processing-data lifecycle and is not sent to a provider or independently archived.

The normalized text contains table blocks with tab-separated cells. A shared
header-based parser selects exactly one measurement column and result column,
with an optional unit column. Reordered columns are supported. Reference ranges
and other columns remain visible but cannot become observations through the
generic prose parser. Source verification binds results to the selected cells
and exact original row text, with UTF-16 evidence spans.

The on-device provider uses local candidate classification and labelled metadata
extraction only. It makes zero language-model requests. Values and units are never
generated or converted by that provider. Tokenization, source date binding,
patient identity validation, prompt-injection validation, and HealthKit validation
still run. The full raw layout and selectable text are included in the security
scan, even if their layout projection is different.
Leading calendar dates are excluded from measurement-label parsing, including
masked named dates, while the complete original row remains the cited source.
Dates still require independent source-context validation; this does not repair
or infer a measurement value, unit or date.

## Conservative Behavior

- OCR and selectable PDF numeric tokens, including signs and repeated values,
  must agree. Known catalogue units must also agree. Disagreement stops the import;
  the importer does not silently choose a different provider or merge readings.
- Selectable PDFs additionally require each recognized line/cell to match text
  selected from its original page region. Parsed measurement tuples are checked
  against the native text too, so page-wide totals alone cannot approve swapped
  values. Side-by-side tables/date headings and unrepresented table text stop
  processing rather than losing context or choosing an arbitrary date.
- Blank/unreadable pages retain explicit partial-document coverage and require
  the existing readable-page consent. A request failure is not treated as blank.
- Unrecognized headers, merged/ambiguous result columns, historical/date-column
  tables, comparators and ranges are not guessed. Safe rows may remain available
  while the response warns that other rows need source review.
- Dates inside comment/reference cells never override the surrounding source date.
  Times in those cells are ignored too; only an associated date heading can supply
  a time for structured results.
  A dated, uninterpreted metadata table clears older date context, so later results
  remain unresolved rather than inheriting an unrelated date.
- Fixed-field extraction rejects custom chat-prompt overrides; it never claims
  to have used an ignored prompt file.
- Narrative medications, conditions and other clinical meaning are not inferred.
  Unfamiliar measurements remain unresolved under the normal validation rules.
- Long documents are still subject to the existing complete-input limit; no
  sections are silently dropped. Cancellation is checked before and between pages.

OCR and table recognition are not infallible. Agreement checks do not prove the
correct row association, and scanned-only documents have no embedded text to
cross-check. This path needs testing on representative, anonymized lab reports
and real iPhones before release. Existing human/device release gates still apply.

## Verification

Deterministic tests inject page-recognition results and cover source mismatches,
partial pages, cancellation, metadata, tokenization, settings, table ambiguity,
and exact evidence. Tests do not require Apple Intelligence to generate responses.

The optional live Vision check uses only a synthetic PDF, never personal data:

```sh
RUN_LIVE_VISION_TESTS=1 swift test --filter VisionDocumentReaderTests
```

Live OCR results depend on the OS model and are reported separately from the
deterministic tests. Run `./scripts/quality-gate.sh` before declaring changes
complete; no existing coverage or mutation threshold is reduced.

## Design References

The existing Health Data Importer Figma file contains the updated editable states:

- [Default local settings](https://www.figma.com/design/prWLc8sp1mlUMG60eLuy6G/Health-Data-Importer?node-id=47-130)
- [ScaleDown Extract](https://www.figma.com/design/prWLc8sp1mlUMG60eLuy6G/Health-Data-Importer?node-id=347-2)
- [Cloudflare Clairic](https://www.figma.com/design/prWLc8sp1mlUMG60eLuy6G/Health-Data-Importer?node-id=347-65)
- [Hosted model picker](https://www.figma.com/design/prWLc8sp1mlUMG60eLuy6G/Health-Data-Importer?node-id=347-123)

## Hosted release dependency

Vision runs locally. Before rolling out the hosted picker, verify the authenticated,
rate-limited extraction route from [PR #322](https://github.com/arjanvandermeer/health-data-importer/pull/322)
and run `node scripts/check-deployed-models.mjs` against the active Worker.
The picker catalog test in `scripts/check-openrouter-models.test.mjs` ties the
Swift routes to both Worker lists and simulates a stale one-percent deployment.
Record live verification separately. A passing simulation cannot confirm rollout.
