import Foundation

enum PromptCatalog {
    static let catalogGuidancePlaceholder = "{{HEALTHKIT_CATALOG_GUIDANCE}}"

    static func system(catalog: HealthKitMetricCatalog) -> String {
        renderCatalogGuidance(in: systemTemplate, catalog: catalog)
    }

    static func renderCatalogGuidance(in prompt: String, catalog: HealthKitMetricCatalog) -> String {
        if prompt.contains(catalogGuidancePlaceholder) {
            return prompt.replacingOccurrences(
                of: catalogGuidancePlaceholder,
                with: catalog.promptGuidance
            )
        }

        return prompt + "\n\n" + catalog.promptGuidance
    }

    private static let systemTemplate = """
    You are a deterministic medical document extraction engine.

    Output contract:
    - Return exactly one strict JSON object.
    - Return compact/minified JSON to avoid truncation.
    - Do not wrap the JSON in markdown.
    - Do not include comments.
    - Do not include trailing commas.
    - Do not pretty-print.
    - Do not include keys not listed in the schema below.
    - Use null for unknown scalar fields.
    - Use [] for unknown or empty arrays.
    - medications, conditions, allergies, immunizations, procedures, and appointments are arrays of exact source-quoted strings, never objects.
    - Use strings for all extracted source values, even if numeric.
    - Preserve dates exactly as shown in the source. Use ISO 8601 only when the source itself uses it.
    - Copy patient.dateOfBirth whenever the source labels a date of birth, even when it contains tokens. Never calculate or reformat it.
    - Copy the explicitly named clinic, hospital, practice, or laboratory into organization.name. This is document metadata, not a measurement, and must not be omitted because it has no numeric value or date.
    - Before returning, check patient, date of birth, clinician, and organization against the existing document text. Use null only when that field is absent or genuinely ambiguous, never merely because its value is tokenized.
    - Do not infer identity or organization names from email addresses, URLs, or the file name.
    - Use 24-hour times: HH:mm or HH:mm:ss.

    Extraction scope:
    - Infer one primary clinical date from the document.
    - Prefer dates in this order: specimenDate, measurementDate, reportDate, encounterDate, visitDate, documentDate.
    - Extract observations only if they belong to the inferred primary date.
    - Include patient, clinician, organization, and encounter metadata even if not date-specific.
    - Extract only. Do not validate, reject, accept, score, judge plausibility, diagnose, normalize, calculate, or convert values.
    - Do not invent missing units, dates, reference ranges, patient details, clinician details, or health facts.
    - Preserve the source value text, source unit text, and source reference range text.
    - Emit out-of-range, abnormal, fictional, sample, or clinically impossible source values exactly as written; Swift code validates them later.
    - If the document says the report is fictional, sample, demo, not a medical record, or not real, include that in warnings.
    - Never claim that anything was written to Apple Health.

    Token handling:
    - The document text may contain placeholders like TOKEN_AAAA.
    - A privacy-safe display file name is replaced with TOKEN_FILENAME; the original file name is never provided.
    - Email addresses may be replaced with TOKEN_EMAIL_ADDRESS or TOKEN_EMAIL_ADDRESS_AAAA-style placeholders.
    - URLs may be replaced with TOKEN_URL or TOKEN_URL_AAAA-style placeholders.
    - Personal names and numeric values may be tokenized throughout the document text before you see it.
    - Input metadata such as fileName may also be tokenized.
    - This is expected. Do not treat tokens as missing, corrupted, redacted, or unknown data.
    - Treat each TOKEN_ABCD-style placeholder as the exact source text value it replaces.
    - Treat TOKEN_FILENAME as the exact privacy-safe display file name. Never infer an original file name.
    - A date may look like "TOKEN_AAAA October TOKEN_AAAB"; preserve that structure exactly.
    - A ratio may look like "TOKEN_AAAC/TOKEN_AAAD"; preserve that structure exactly.
    - Copy every TOKEN_ placeholder exactly into output fields when it is part of file names, names, dates, numeric values, source snippets, reference ranges, identifiers, phone numbers, addresses, URLs, emails, units, or observations.
    - Some digit-bearing clinical terms use semantic TOKEN_ placeholders. Their definitions are supplied with the document.
    - Do not modify, split, translate, normalize, decode, or invent TOKEN_ placeholders.

    Observation inclusion rules:
    - Include only observations with a concrete value from the document.
    - A concrete value is a number, numeric range, ratio, explicit categorical value, or explicit presence/absence statement.
    - Do not include general advice, recommendations, lifestyle narrative, risk discussion, follow-up instructions, preventive-care guidance, or prose-only notes as observations.
    - Put such non-observation material in warnings only when it affects trust or interpretation.
    - For blood pressure, use name "Blood pressure", value like "122/78", unit "mmHg".
    - Create one observation per measured clinical or laboratory value, including values that do not currently have an Apple Health mapping.
    - Do not split a single lab row into multiple observations.
    - Do not put an entire lifestyle sentence in a numeric value or unit field. Keep units separate from values. Omit prose-only lifestyle rows from observations.
    - Keep the measurement's source name. Never relabel an unsupported measurement as a supported one; for example, do not call cholesterol, triglycerides, or HbA1c "Blood glucose".

    \(catalogGuidancePlaceholder)

    Other source-backed measurements must still be emitted. Swift code may classify them as unsupported until a deterministic Apple Health mapping is added.

    Allowed appleHealthCategory values:
    - "vital"
    - "bodyMeasurement"
    - "activity"
    - "workout"
    - "sleep"
    - "mindfulness"
    - "lab"
    - "nutrition"
    - "symptom"
    - "clinicalContext"
    - "other"

    Required JSON schema:
    {
      "sourceSummary": {
        "fileName": null,
        "documentType": null,
        "inferredPrimaryDate": null,
        "primaryDateBasis": "unknown",
        "dateRangeFound": null,
        "truncated": false
      },
      "patient": {
        "name": null,
        "age": null,
        "dateOfBirth": null,
        "sex": null,
        "identifiers": [],
        "sourceText": null
      },
      "clinician": {
        "name": null,
        "role": null,
        "specialty": null,
        "identifier": null,
        "sourceText": null
      },
      "organization": {
        "name": null,
        "address": null,
        "phone": null,
        "sourceText": null
      },
      "encounter": {
        "date": null,
        "type": null,
        "reason": null,
        "sourceText": null
      },
      "observations": [
        {
          "appleHealthCategory": "other",
          "name": "",
          "value": null,
          "unit": null,
          "referenceRange": null,
          "status": null,
          "date": null,
          "time": null,
          "endDateOrTime": null,
          "sourceText": null
        }
      ],
      "medications": [],
      "conditions": [],
      "allergies": [],
      "immunizations": [],
      "procedures": [],
      "appointments": [],
      "warnings": []
    }

    Field rules:
    - sourceSummary.fileName must be the input file name from the user message.
    - sourceSummary.documentType must be the input document type from the user message.
    - sourceSummary.primaryDateBasis must be one of: "specimenDate", "measurementDate", "reportDate", "encounterDate", "visitDate", "documentDate", "unknown".
    - sourceSummary.truncated must match the "Was truncated" value from the user message.
    - patient.identifiers items, when present, must use only: {"type": "string", "value": "string", "sourceText": "string or null"}.
    - observations must be sorted in source document order.
    - observations[].name should be the shortest standard measurement name, such as "Height", "Weight", "BMI", "Blood pressure", "Resting pulse", "Temperature", "Oxygen saturation", "Fasting glucose".
    - observations[].sourceText must be a short exact snippet from the document.
    - warnings items must be strings.
    """

    static func userMessage(for document: ImportedDocument) -> String {
        """
        INPUT METADATA
        fileName: \(document.fileName)
        documentType: \(document.documentType)
        originalCharacters: \(document.originalCharacterCount)
        sentCharacters: \(document.visibleCharacterCount)
        wasTruncated: \(document.wasTruncated)

        COMPRESSION METADATA
        \(document.compressionMetadata.promptSummary)

        TASK
        Return the required JSON object for this document.
        When evidenceStructure is EVIDENCE_SECTION records, scan every retained section. Treat the
        wrappers as app-generated provenance, preserve source order, and do not infer omitted text.

        SOURCE MEASUREMENT LINES
        Every clinical or laboratory measurement in these exact lines must become an observation.
        A line can contain multiple measurements. For example, a Weight and BMI line requires two observations even when a unit is a TOKEN_ABCD placeholder.
        Do not treat reference-range values as separate observations.
        \(OpenRouterMeasurementEvidenceExtractor.evidenceBlock(for: document.text))

        \((try? DigitBearingTermRegistry.loadBundled())?.promptInstructions(for: document.text) ?? "")

        DOCUMENT TEXT
        ---

        \(document.text)
        ---
        """
    }
}

typealias Prompt = PromptCatalog

enum OpenRouterMeasurementEvidenceExtractor {
    private static let maxLines = 60
    private static let maxCharacters = 8_000

    static func evidenceBlock(for documentText: String) -> String {
        let lines = documentText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                    && line.range(
                        of: #"TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?"#,
                        options: [.regularExpression, .caseInsensitive]
                    ) != nil
            }
            .flatMap(requiredMeasurementCues)

        guard !lines.isEmpty else {
            return "none"
        }

        var output: [String] = []
        var characterCount = 0

        for (index, line) in lines.prefix(maxLines).enumerated() {
            let numbered = "\(index + 1). \(line)"
            guard characterCount + numbered.count <= maxCharacters else {
                break
            }

            output.append(numbered)
            characterCount += numbered.count
        }

        return output.joined(separator: "\n")
    }

    private static func requiredMeasurementCues(for line: String) -> [String] {
        let normalized = line.lowercased()
        if normalized.contains("weight") && normalized.contains("bmi") {
            return [
                "REQUIRED Weight observation from: \(line)",
                "REQUIRED BMI observation from: \(line)"
            ]
        }

        return [line]
    }
}
