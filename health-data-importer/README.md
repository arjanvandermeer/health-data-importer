# health-data-importer

A standalone Swift command-line app for importing a local PDF, HTML, or Office document and asking an LLM to extract Apple Health-ready JSON. The current target is macOS, with the identity validation code kept portable for a later iOS app.

## Run

```bash
swift run health-data-importer path/to/document.pdf
```

The tool infers the document's primary report, visit, specimen, or measurement date and prints JSON for that date only.

Override the model if needed:

```bash
swift run health-data-importer --provider openrouter --model google/gemini-2.5-flash-lite path/to/document.pdf
```

It prints to stdout only. It does not write to Apple Health.

The output includes the LLM extraction, an identity validation report, and a deterministic observation validation report. The observation report says whether each observation is accepted or rejected, which Apple Health key it maps to, and why.

## Configure LLM Provider

The tool supports:

- `openrouter`
- `openai`
- `gemini`

The default is OpenRouter using Gemini 2.5 Flash Lite:

Create a local `.env` from `.env.example`:

```bash
cp .env.example .env
```

Then set:

```bash
LLM_PROVIDER=openrouter
LLM_MODEL=google/gemini-2.5-flash-lite
OPENROUTER_API_KEY=sk-or-v1-your-key-here
```

For direct OpenAI:

```bash
LLM_PROVIDER=openai
LLM_MODEL=gpt-4o-mini
OPENAI_API_KEY=sk-your-openai-key
```

For direct Gemini:

```bash
LLM_PROVIDER=gemini
LLM_MODEL=gemini-2.5-flash-lite
GEMINI_API_KEY=your-gemini-key
```

You can also use provider-specific model variables: `OPENROUTER_MODEL`, `OPENAI_MODEL`, or `GEMINI_MODEL`. `LLM_MODEL` wins when present.

`.env` files are ignored by Git.

## Supported inputs

The importer reads PDF, HTML, DOC, DOCX, RTF, ODT, XLSX, and PPTX. PDFs are supported when the PDF has selectable text; scanned PDFs need OCR before import.

The app sends up to 90,000 extracted characters to the model and adds a truncation note when the source is larger.

## Apple Health scope

The extraction prompt asks for:

- Patient details: name, age, date of birth, sex, and identifiers.
- Clinician and organization details: doctor name, role, specialty, facility, address, and phone when present.
- Encounter metadata: visit/report/specimen date, encounter type, and reason.
- Apple Health categories: vitals, body measurements, activity, workouts, sleep, mindfulness, labs, nutrition, symptoms, and clinical context.

When a document contains several dates, the model chooses the primary clinical date from the document itself and includes ambiguity in `warnings`.

## Validation

HealthKit mapping rules live in `Sources/HealthDataImporter/Resources/healthkit-metrics.json`. That file contains aliases, HealthKit quantity identifiers, supported units, conversion factors, and plausible min/max ranges.

The LLM does not decide the HealthKit key. Swift code validates the LLM output against this mapping file before printing the final report.

## Identity validation

The tool checks whether the extracted patient appears to match the active user before any future HealthKit write step.

- Name is compared against Contacts My Card when permission is granted. On macOS only, the local account full name is also used as a fallback signal.
- Name matching allows common nicknames and small variants using `Sources/HealthDataImporter/Resources/name-aliases.json`.
- Date of birth is compared against HealthKit date of birth when HealthKit is available and authorization succeeds.

This is read-only. The tool still does not write to Apple Health.
