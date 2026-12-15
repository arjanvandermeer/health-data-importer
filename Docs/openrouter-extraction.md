# OpenRouter Extraction Models

Proxy deployment and app delivery are separate release steps. The app integration
is tracked in [PR #321](https://github.com/arjanvandermeer/health-data-importer/pull/321).
Deploying this Worker alone does not add model choices to an already installed app.

The companion app in PR #321 adds **ScaleDown Extract** (`scaledown/extract`) and
**Cloudflare Clairic** (`cloudflare/clairic`). Both use OpenRouter's alpha
Extractions API, not chat completions. Existing saved model selections are unchanged;
these selections persist as `scaledown-extract` and `cloudflare-clairic`.
The user-owned OpenRouter model discovery list also includes these exact model
IDs when the account-filtered response permits them, without requiring chat-only
structured-output capabilities. Other unstructured or decision models remain
excluded. Discovery still requires consent, followed by the existing fictional
connection test before activation.

## Deploy the Proxy First

Deploy the updated `Backend/openrouter-worker` before selecting either model in an
app using the managed proxy. The worker now accepts exactly:

- `POST /v1/chat/completions` for the existing chat model catalogue.
- `POST /api/alpha/extractions` for the two extraction models.

In the deployment configuration, retain the existing chat-model `ALLOWED_MODELS`
value and set the separate variable:

```json
{
  "ALLOWED_EXTRACTION_MODELS": "scaledown/extract,cloudflare/clairic"
}
```

The checked-in `wrangler.jsonc` already includes it. Custom deployment environments
must include it too. Keep the existing `OPENROUTER_API_KEY` and
`OPENROUTER_PROXY_AUTH_TOKEN` secrets, client/IP rate limiter bindings, and optional
exact browser origin configuration. Do not place the upstream API key in the app.

Run the worker tests, then deploy through the existing authorized deployment flow:

```sh
npm --prefix Backend/openrouter-worker test
npm --prefix Backend/openrouter-worker run deploy
node scripts/check-deployed-models.mjs
```

The read-only verification requires `CLOUDFLARE_ACCOUNT_ID` and
`CLOUDFLARE_API_TOKEN` in the environment. It checks both model allowlists on every
version currently receiving traffic and fails if the deployment changes mid-check.
The verifier rejects a missing extraction list, extra or missing extractors,
and overlap with the chat catalog before it contacts Cloudflare. A successful
configuration check cannot establish app availability or model accuracy.
Deployment does not change production secrets. A proxy still running the previous
worker will return 404 for the extraction route; there is no silent chat fallback.

The app can keep its configured `https://<worker>/v1/chat/completions` endpoint:
selecting an extractor preserves the HTTPS host and credentials and changes only
the path to `/api/alpha/extractions`. Direct OpenRouter configurations similarly
use `https://openrouter.ai/api/alpha/extractions`. Unknown paths, embedded URL
credentials, queries, fragments, insecure HTTP, and nonstandard ports are rejected.
Redirects are refused both by the app transport and the worker's upstream request.

## Request and Safety Contract

Requests contain `model`, `state`, `fields`, and `provider`. `state` is the existing
prepared document text. Only `text` and `list` of `text` fields are requested, which
both models support. No PDFs, images, assets, chat messages, generated numeric
fields, estimated dates, or unit conversions are sent or requested.

Clairic receives `provider.options.cloudflare.return_state_text: true`; an echoed
state must match the submitted text exactly. ScaleDown receives no provider-specific
options. In particular, no `null_threshold` is sent: ScaleDown does not support it.
Both routes retain `provider.require_parameters: true`.

Responses may identify the request alias or its explicitly pinned canonical slug:
`scaledown/extract-20260928` or `cloudflare/clairic-20261029`, verified through
OpenRouter's Models API on 2026-11-22. Other models and unlisted dated versions are
rejected, not accepted by prefix. Patient birth dates are not requested from the
model: only the existing unique, labelled local source-field check may populate
them. A measurement/report date cannot become a model-assigned birth date.

Every non-null answer used by the adapter needs `[start, end)` offsets counted in
Unicode code points, with an exact byte-for-byte matching source quote. List spans
must align one-to-one with values. Missing offsets, null entries for non-null
items, normalized cross-line quotes, partial placeholders, malformed values,
unsupported types, wrong model IDs, conflicting state echoes, and explicit
truncation fail validation. There is no approximate text matching.

The API reference requires response `model` and `answers`; `usage` is required
billing metadata and is not consumed by this adapter. `truncated`, `state_text`,
confidence scores, and null probabilities are optional. Omitted `truncated` is
accepted; explicit `true` is rejected. Missing/null answers remain unknown; `guess`
is never used. Present probability scores must be within zero and one, and
per-item confidences must align with values. A non-null value with `p_null > 0.5`
is rejected because the request uses the default null threshold.

Confidence scores are not treated as evidence or as a calibrated acceptance
threshold. Low confidence cannot bypass source checks, and missing confidence does
not invalidate an otherwise exact source span. All extracted roles and
classifications still pass through existing local validation and import review.

The adapter produces the existing metadata and `observationClassifications`
response shape. Candidate values, units, source rows, repeated occurrences,
measurement dates, and identity checks remain owned by deterministic local code.
An extractor cannot add a numeric observation or rewrite its value or unit. A
classification must identify the exact candidate label on its source row;
conflicting category assignments are omitted. All local candidates remain present
even when the model omits their classifications.

## Limits and Validation

- Alpha API changes may require adapter updates; these models are marked `alpha`
  rather than presented as version-pinned releases.
- Original names and some other personal information can remain in prepared text.
  Existing tokenization is limited and is not anonymization. Disabling it sends
  original text under the existing hosted consent flow.
- Raw PDF/image extraction is intentionally unsupported, even though the providers
  support some assets: this integration requires text offsets for provenance.
- Numeric extraction completeness is limited by the local candidate/table parser.
  The model cannot recover rows that local parsing does not support.
- The extraction schema is fixed. Chat prompt overrides are rejected rather than
  silently ignored. Prompt provenance records the built-in field schema, not an
  unused chat-prompt file. Patient identifier lists and inferred primary dates are
  not requested; existing deterministic identity/date policies still run.
- Automated tests use synthetic text and mocked responses. Manual fictional
  connection checks on 2026-11-22 exposed canonical-response-ID, birth-date-role
  and leading-date parsing defects. Six failed calls were retained; after
  regression-backed fixes, one final call per model passed the unchanged
  production connection test using the local CLI key. These checks do not
  qualify accuracy, reliability, production-proxy account access or real-device
  behavior. No real health data was sent, and the proxy has not been deployed.
- The old `scripts/check-openrouter-models.mjs` probes chat models only. The new
  extraction allowlist is separate so that script does not accidentally send
  extraction models to the chat endpoint.

Verified API references:

- [Extractions API guide](https://openrouter.ai/docs/guides/community/extractions)
- [API reference](https://openrouter.ai/docs/api/api-reference/alphaextractions/submit-an-extractions-request)
- [ScaleDown Extract](https://openrouter.ai/scaledown/extract)
- [Cloudflare Clairic](https://openrouter.ai/cloudflare/clairic)


## Release evidence across the two components

Track deployment and app delivery together in [release #320](https://github.com/arjanvandermeer/health-data-importer/issues/320).
The [backend task](https://github.com/arjanvandermeer/health-data-importer/issues/323)
covers the Worker, quota and authentication checks in `test/extractions.test.js`
and per-version verification in `scripts/check-deployed-models.test.mjs`.
After approval and deployment, record the verified deployment ID and version
count before releasing the app. Stop rollout if either list differs.

The [app task](https://github.com/arjanvandermeer/health-data-importer/issues/324)
owns the following checks in the [companion source snapshot](https://github.com/arjanvandermeer/health-data-importer/tree/fa98c000ff337dfe3890e8160f646b6d636afb0e).
Repeat them on the final app revision before closing the release.

| App behavior | Implementation | Regression evidence |
| --- | --- | --- |
| New installations use Vision and saved Foundation selections survive | ImportSettings.swift and VisionDocumentReader.swift | ImportSettingsTests.swift and VisionDocumentReaderTests.swift |
| OCR disagreements and ambiguous columns fail closed while repeated rows retain their source | StructuredTableText.swift and SourceEvidenceVerifier.swift | StructuredTableTextTests.swift and VisionDocumentReaderTests.swift |
| Both picker choices use exact model IDs and source spans | HostedImportModel.swift, OpenRouterExtractionRequest.swift and OpenRouterExtractionAdapter.swift | OpenRouterExtractionTests.swift and OwnModelCatalogTests.swift |
| Vision works without managed hosting and shows on-device provenance | OwnModelSelectionStore.swift and ImportedDocumentsPresentation.swift | OwnModelSelectionTests.swift and ImportedDocumentsPresentationTests.swift |

Compare the [settings designs](https://www.figma.com/design/prWLc8sp1mlUMG60eLuy6G/Health-Data-Importer?node-id=347-123)
with the app settings and the limits in `Docs/apple-vision-extraction.md` on the
app branch. Record the full quality gate, affected iPhone tests, Xcode Cloud
build start, TestFlight availability and device qualification separately.
