import Foundation

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationPromptBuilder {
    static func userPrompt(for document: ImportedDocument) -> String {
        let candidates = (try? AppleFoundationObservationCandidateExtractor.extract(
            from: document.text
        )) ?? []
        return userPrompt(for: document, candidates: candidates)
    }

    static func userPrompt(
        for document: ImportedDocument,
        candidates: [AppleFoundationObservationCandidate]
    ) -> String {
        let unresolvedCandidates = candidates.filter { $0.deterministicCategory == "other" }
        let candidateList = unresolvedCandidates.isEmpty
            ? "None. Return an empty observationClassifications list."
            : unresolvedCandidates.map { "\($0.id) | \($0.rawLabel)" }.joined(separator: "\n")

        return """
        INPUT METADATA
        fileName: \(document.fileName)
        documentType: \(document.documentType)
        originalCharacters: \(document.originalCharacterCount)
        sentCharacters: \(document.visibleCharacterCount)
        wasTruncated: \(document.wasTruncated)

        COMPRESSION METADATA
        \(document.compressionMetadata.promptSummary)

        TASK
        Generate structured document metadata and clinical-list fields for this document.
        When evidenceStructure is EVIDENCE_SECTION records, scan every retained section. Treat the
        wrappers as app-generated provenance, preserve source order, and do not infer omitted text.
        Scan the entire document line by line.
        Extract source summary, patient, clinician, organization, encounter, medications,
        conditions, allergies, immunizations, procedures, appointments, and warnings.
        Swift code has already extracted every numeric observation candidate. Do not extract,
        validate, correct, or reproduce any observation value, unit, or source text.
        For each listed candidate, either return one observationClassifications item or omit it.
        Copy candidateID and name exactly from the list. Set appleHealthCategory to exactly one of:
        bodyMeasurement, vital, activity, nutrition, lab, or other.
        Never invent a candidate ID and never return the same candidate ID more than once.
        Use only facts present in DOCUMENT TEXT and INPUT METADATA.
        Preserve token placeholders exactly in all extracted fields.
        Leave unknown scalar fields nil and unknown list fields empty.

        OBSERVATION CANDIDATES REQUIRING CLASSIFICATION
        \(candidateList)

        DOCUMENT TEXT
        ---

        \(document.text)
        ---
        """
    }
}
#endif
