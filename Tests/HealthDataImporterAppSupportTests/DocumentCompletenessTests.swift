import Foundation
import CoreGraphics
import CoreText
import Testing
@testable import HealthDataImporterCore
@testable import HealthDataImporterAppSupport

@Test func partialDocumentActionPriorityUsesReadablePagesAndConservativeBoundary() {
    for (readable, total, expected) in [
        (0, 4, false), (1, 5, false), (1, 4, false), (2, 8, false),
        (3, 10, true), (1, 2, true), (3, 4, true), (4, 4, true)
    ] {
        let coverage = DocumentCompleteness(pages: (1...total).map {
            .init(number: $0, status: $0 <= readable ? .readable : .noExtractableText)
        })
        #expect(preparationWithCoverage(coverage).prefersAnalysisAction == expected)
    }
    #expect(preparationWithCoverage(.init()).prefersAnalysisAction)
    let omission = DocumentCompleteness.Omission(sectionID: "section", pageNumber: nil,
        characterOffset: 0, characterLength: 1, reason: "documentCharacterLimit")
    #expect(!preparationWithCoverage(.init(omissions: [omission])).prefersAnalysisAction)
    #expect(!preparationWithCoverage(.init(pages: [.init(number: 1, status: .readable)],
        omissions: [omission])).prefersAnalysisAction)
}

private func preparationWithCoverage(_ coverage: DocumentCompleteness) -> ImportPreparationContext {
    ImportPreparationContext(fileName: "synthetic.pdf", documentType: "pdf",
        providerCapability: ImportProviderCapability(configuration: appSupportTestConfiguration),
        originalOCRData: "Synthetic text", modelInput: "Synthetic text", completeness: coverage)
}

@Test(arguments: [ImportWorkflowFailure.Recovery.smallerFile, .readableCopy])
func documentRecoverySurvivesSafeAnalysisFailureIntegration(_ recovery: ImportWorkflowFailure.Recovery) {
    let failure = ImportWorkflowFailure(title: "Document cannot be analyzed", message: "Choose another document.", documentRecovery: recovery)
    #expect(failure.documentRecovery == recovery)
    #expect(failure.message == "Choose another document.")
    #expect(failure.technicalDetails == nil)
    #expect(!failure.isPreImportFailure)

    let analysis = ImportWorkflowFailure(analysisError: LLMClientError.proxyAuthenticationFailed)
    #expect(analysis.documentRecovery == nil)
    #expect(analysis.isPreImportFailure)
    #expect(analysis.technicalDetails == "Hosted service authentication failed.")
}

@Test func mixedPDFRequiresConsentAndPersistsExactMissingPages() async throws {
    let url = try coveragePDF(pages: ["Report date 2026-07-01\nWeight 78 kg", nil, "Report date 2026-07-02\nHeight 178 cm"])
    defer { try? FileManager.default.removeItem(at: url) }
    let calls = CoverageCalls()
    let pipeline = HealthDataImportPipeline.live(identityProvider: CoverageIdentity(), providerOverride: CoverageProvider(calls: calls))
    let config = LLMConfiguration(apiKey: "test", model: "test", apiKeySource: "test")
    let prepared = try await pipeline.prepareImport(at: url, configuration: config)
    #expect(prepared.completeness.pages.map(\.number) == [1, 2, 3])
    #expect(prepared.completeness.unreadablePages == [2])
    #expect(prepared.originalOCRData.contains("Height 178 cm"))
    await #expect(throws: DocumentCompletenessError.self) {
        try await pipeline.processPreparedImport(prepared, configuration: config)
    }
    #expect(await calls.count == 0)
    let result = try await pipeline.processPreparedImport(prepared, configuration: config, acceptingPartialInput: true)
    #expect(await calls.count == 1)
    let presentation = try ImportResultPresentation(processedImport: result)
    #expect(presentation.completeness == prepared.completeness)
    #expect(presentation.warnings.contains { $0.contains("Pages 2") })
    #expect(presentation.readyObservations.count == 2)
    let restored = try ImportResultPresentation(processedImport: ProcessedImport(output: result.output, documentDate: result.documentDate))
    #expect(restored.completeness == presentation.completeness)
    #expect(restored.warnings == presentation.warnings)
}

@Test func imageOnlyPDFBlocksBeforePreparingAModelRequest() async throws {
    let url = try coveragePDF(pages: [nil, nil])
    defer { try? FileManager.default.removeItem(at: url) }
    let extraction = try PDFDocumentExtractor().extractDocument(from: url)
    #expect(extraction.text.isEmpty)
    #expect(extraction.completeness.unreadablePages == [1, 2])
    #expect(throws: DocumentCompletenessError.self) { try DocumentReader.importDocument(from: url) }
}

@Test func completenessDoesNotTreatWhitespaceNormalizationAsMissingContent() throws {
    let source = String(repeating: " \n", count: 1000)
    let compressed = DocumentEvidenceCompressor(maxCharacters: 512).compress(source)
    let coverage = DocumentCompleteness().addingOmissions(from: compressed.metadata, source: source)
    #expect(!coverage.isPartial)
}

private actor CoverageCalls {
    var count = 0
    func record() { count += 1 }
}
private struct CoverageProvider: HealthDataModelProvider {
    let calls: CoverageCalls
    func extractAppleHealthData(from document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> String {
        await calls.record()
        return #"{"observationClassifications":[]}"#
    }
}
private struct CoverageIdentity: ActiveUserIdentityProviding {
    func activeUserIdentity() async -> ActiveUserIdentity {
        ActiveUserIdentity(localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil, contactsStatus: "test", healthKitDateOfBirth: nil, healthKitStatus: "test")
    }
}
private func coveragePDF(pages: [String?]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    let consumer = try #require(CGDataConsumer(url: url as CFURL))
    var bounds = CGRect(x: 0, y: 0, width: 400, height: 500)
    let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
    for text in pages {
        context.beginPDFPage(nil)
        if let text {
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                context.textPosition = CGPoint(x: 20, y: 450 - index * 20)
                let attributed = NSAttributedString(string: line, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
                ])
                CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            }
        } else {
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: 20, y: 20, width: 200, height: 200))
        }
        context.endPDFPage()
    }
    context.closePDF()
    return url
}
