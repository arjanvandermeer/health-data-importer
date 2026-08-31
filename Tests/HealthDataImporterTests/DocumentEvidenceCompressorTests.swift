import Foundation
import Testing
@testable import HealthDataImporterCore

struct DocumentEvidenceCompressorTests {
    @Test func leavesDocumentsWithinTheLimitUnchangedWithCompleteMetadata() throws {
        let source = """
        Page 1
        Report date 5 July 2026
        Height 178 cm
        """

        let result = DocumentEvidenceCompressor(maxCharacters: 512).compress(source)

        #expect(result.text == source)
        #expect(result.metadata.reason == .withinCharacterLimit)
        #expect(!result.metadata.wasCompressed)
        #expect(result.metadata.originalCharacterCount == source.count)
        #expect(result.metadata.retainedPages == [1])
        #expect(result.metadata.omittedPages.isEmpty)
        #expect(result.metadata.omittedSections.isEmpty)
        try assertExactSourceSpans(result.metadata.retainedSections, in: source, renderedText: result.text)
    }

    @Test func preservesLateDatedObservationsAndProvenanceInsteadOfTakingAPrefix() throws {
        let source = longClinicalDocument()
        let lateObservationOffset = try #require(source.range(of: "Weight 72.5 kg"))
        let lateObservationCharacterOffset = source.distance(from: source.startIndex, to: lateObservationOffset.lowerBound)
        #expect(lateObservationCharacterOffset > 1_400)

        let result = DocumentEvidenceCompressor(maxCharacters: 1_400).compress(source)

        #expect(result.metadata.reason == .characterLimitExceeded)
        #expect(result.metadata.wasCompressed)
        #expect(result.metadata.originalCharacterCount == source.count)
        #expect(result.text.count <= 1_400)
        #expect(result.text.hasPrefix("[COMPRESSED_DOCUMENT_EVIDENCE"))
        #expect(result.text.contains("Patient name Alex Sample"))
        #expect(result.text.contains("Clinician Dr Demo Clinician"))
        #expect(result.text.contains("Report date 5 July 2026"))
        #expect(result.text.contains("Row 1: Weight 72.5 kg"))
        #expect(result.text.contains("Page 3"))
        #expect(!result.text.contains("[Input truncated before sending to the model.]"))
        #expect(result.metadata.retainedPages == [1, 3])
        #expect(result.metadata.omittedPages == [2])
        #expect(result.metadata.omittedSections.contains { $0.pageNumber == 2 })
        #expect(result.metadata.retainedSections.contains {
            $0.characterOffset <= lateObservationCharacterOffset
                && $0.characterOffset + $0.characterLength > lateObservationCharacterOffset
                && $0.kinds.contains(.observation)
        })
        try assertExactSourceSpans(result.metadata.retainedSections, in: source, renderedText: result.text)
    }

    @Test func producesDeterministicStructuredEvidenceAndPromptMetadata() {
        let source = longClinicalDocument()
        let compressor = DocumentEvidenceCompressor(maxCharacters: 1_400)

        let first = compressor.compress(source)
        let second = compressor.compress(source)

        #expect(first.text == second.text)
        #expect(first.metadata == second.metadata)
        #expect(first.text.contains("id=EVIDENCE_"))
        #expect(first.text.contains("sourceSpan=SOURCE_"))
        #expect(first.metadata.promptSummary.contains("strategy: deterministicEvidenceAwareCompression"))
        #expect(first.metadata.promptSummary.contains("retainedPages: PAGE_AAAA, PAGE_AAAC"))
        #expect(first.metadata.promptSummary.contains("omittedPages: PAGE_AAAB"))
    }

    @Test func recognizesGenericLabUnitsMonthFirstDatesAndRepeatedPageLabels() {
        let filler = String(repeating: "Narrative without clinical values. ", count: 80)
        let source = """
        Page 1
        \(filler)
        Page 1
        July 5, 2026
        Ferritin 55 ng/mL
        """

        let result = DocumentEvidenceCompressor(maxCharacters: 900).compress(source)

        #expect(result.text.contains("July 5, 2026"))
        #expect(result.text.contains("Ferritin 55 ng/mL"))
        #expect(result.metadata.retainedPages == [1])
        #expect(result.metadata.retainedSections.contains { $0.kinds.contains(.date) })
        #expect(result.metadata.retainedSections.contains { $0.kinds.contains(.observation) })
    }

    @Test func openRouterPromptReceivesStructuredCompressedEvidence() {
        let source = longClinicalDocument()
        let compressed = DocumentEvidenceCompressor(maxCharacters: 1_400).compress(source)
        let document = importedDocument(source: source, compressed: compressed)

        let prompt = Prompt.userMessage(for: document)

        #expect(prompt.contains("COMPRESSION METADATA"))
        #expect(prompt.contains("reason: characterLimitExceeded"))
        #expect(prompt.contains("evidenceStructure: EVIDENCE_SECTION records"))
        #expect(prompt.contains("[EVIDENCE_SECTION id=EVIDENCE_"))
        #expect(prompt.contains("do not infer omitted text"))
    }

#if canImport(FoundationModels)
    @Test func appleFoundationPromptReceivesStructuredCompressedEvidence() {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let source = longClinicalDocument()
        let compressed = DocumentEvidenceCompressor(maxCharacters: 1_400).compress(source)
        let document = importedDocument(source: source, compressed: compressed)

        let prompt = AppleFoundationPromptBuilder.userPrompt(for: document, candidates: [])

        #expect(prompt.contains("COMPRESSION METADATA"))
        #expect(prompt.contains("reason: characterLimitExceeded"))
        #expect(prompt.contains("[EVIDENCE_SECTION id=EVIDENCE_"))
        #expect(prompt.contains("do not infer omitted text"))
    }
#endif

    @Test func appleFoundationInputBudgetRetainsClinicalEvidenceAndMarksTruncation() {
        let source = longClinicalDocument()
            + String(repeating: "\nAdministrative text without clinical evidence.", count: 300)
        let document = ImportedDocument(
            url: URL(fileURLWithPath: "/tmp/report.pdf"),
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            text: source,
            originalCharacterCount: source.count,
            visibleCharacterCount: source.count,
            wasTruncated: false,
            securityScanText: source
        )

        let prepared = AppleFoundationInputBudget.prepare(document)

        #expect(prepared.text.count <= AppleFoundationInputBudget.maximumDocumentCharacters)
        #expect(prepared.wasTruncated)
        #expect(prepared.compressionMetadata.wasCompressed)
        #expect(prepared.text.contains("Patient name Alex Sample"))
        #expect(prepared.text.contains("Report date 5 July 2026"))
        #expect(prepared.text.contains("Weight 72.5 kg"))
        #expect(prepared.securityScanText == source)
    }

    @Test func appleFoundationInputBudgetLeavesBoundarySizedEvidenceUntouched() {
        let source = String(
            repeating: "x",
            count: AppleFoundationInputBudget.maximumDocumentCharacters
        )
        let document = ImportedDocument(
            url: URL(fileURLWithPath: "/tmp/report.pdf"),
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            text: source,
            originalCharacterCount: source.count,
            visibleCharacterCount: source.count,
            wasTruncated: false
        )

        let prepared = AppleFoundationInputBudget.prepare(document)

        #expect(prepared.text == source)
        #expect(!prepared.wasTruncated)
    }

    @Test func appleFoundationFallbackBudgetIncludesTheWholeModelRequest() {
        let source = String(
            repeating: "x",
            count: AppleFoundationInputBudget.maximumDocumentCharacters
        )
        let document = ImportedDocument(
            url: URL(fileURLWithPath: "/tmp/report.pdf"),
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            text: source,
            originalCharacterCount: source.count,
            visibleCharacterCount: source.count,
            wasTruncated: false
        )

        let prepared = AppleFoundationInputBudget.prepare(document)
        let completeRequestUpperBound = prepared.text.count
            + AppleFoundationInputBudget.fallbackFixedRequestTokenAllowance
            + AppleFoundationInputBudget.reservedResponseTokens
            + AppleFoundationInputBudget.safetyMarginTokens

        #expect(completeRequestUpperBound <= AppleFoundationInputBudget.contextSize)
    }

    private func longClinicalDocument() -> String {
        let pageOneContext = String(repeating: "Relevant patient context without measurements. ", count: 12)
        let omittedAdministrativeText = String(
            repeating: "Administrative narrative that carries no clinical evidence. ",
            count: 70
        )
        return """
        Page 1
        PATIENT DETAILS
        Patient name Alex Sample
        Clinician Dr Demo Clinician
        \(pageOneContext)

        Page 2
        \(omittedAdministrativeText)

        Page 3
        VITALS
        Report date 5 July 2026
        Row 1: Weight 72.5 kg
        """
    }

    private func importedDocument(
        source: String,
        compressed: CompressedDocumentEvidence
    ) -> ImportedDocument {
        ImportedDocument(
            url: URL(fileURLWithPath: "/tmp/report.pdf"),
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            text: compressed.text,
            originalCharacterCount: source.count,
            visibleCharacterCount: compressed.text.count,
            wasTruncated: compressed.metadata.wasCompressed,
            compressionMetadata: compressed.metadata,
            securityScanText: source
        )
    }

    private func assertExactSourceSpans(
        _ spans: [DocumentSourceSpan],
        in source: String,
        renderedText: String
    ) throws {
        for span in spans {
            let start = source.index(source.startIndex, offsetBy: span.characterOffset)
            let end = source.index(start, offsetBy: span.characterLength)
            let exactSource = String(source[start..<end])
            #expect(renderedText.contains(exactSource), "Retained span \(span.sectionID) was not exact.")
        }
    }
}
