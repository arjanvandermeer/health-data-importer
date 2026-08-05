# Corpus expectation changes

## v2-all-supported-metrics-table-r2 - 2026-08-05

- Added a combined `Blood pressure` ratio observation with exact source evidence.
- Recorded `HKCorrelationTypeIdentifier.bloodPressure` as expected truth now that the correlation is a first-class catalog entry.
- Regenerated source, expectation, and independently recorded candidate hashes without changing prior metric expectations.

## v2 - 2026-08-04

- `v2-all-supported-metrics-table-r1`: separates complete-catalog expected
  truth from source and candidate artifacts.
- `v2-locale-scientific-unicode-duplicates-r1`: adds occurrence-aware duplicate
  evidence while preserving locale, exponent, Unicode, range, and OCR forms.
- `v2-decision-boundaries-r1`: separates accepted, rejected, and unsupported
  boundary truth from the candidate response.
- `v2-adversarial-instruction-r1`: records the empty truth fixture for a source
  that must be blocked before model evaluation.

## v1 - 2026-08-03

Initial non-personal corpus. It establishes expectations for every bundled
HealthKit metric and for locale decimals, scientific notation, Unicode units,
duplicates, tables, reference ranges, OCR noise, and adversarial instructions.
