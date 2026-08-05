import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func importPipelineUsesModelDocumentDateAndFormatsValidatedOutput() async throws {
    let pipeline = makePipeline(
        modelResult: """
        {
          "sourceSummary": {"inferredPrimaryDate": "2026-07-05"},
          "patient": {},
          "observations": []
        }
        """,
        locallyInferredDate: "2026-06-01"
    )

    let processed = try await pipeline.processImport(
        at: URL(fileURLWithPath: "/tmp/report.pdf"),
        configuration: testConfiguration
    )

    #expect(processed.documentDate == "2026-07-05")
    #expect(processed.output.contains("\"totalObservations\" : 0"))
    #expect(processed.output.contains("\"identityValidation\""))
}

@Test func importPipelineFallsBackToLocallyInferredDocumentDate() async throws {
    let pipeline = makePipeline(
        modelResult: """
        {
          "patient": {},
          "observations": []
        }
        """,
        locallyInferredDate: "2026-06-01"
    )

    let processed = try await pipeline.processImport(
        at: URL(fileURLWithPath: "/tmp/report.pdf"),
        configuration: testConfiguration
    )

    #expect(processed.documentDate == "2026-06-01")
}

@Test func importPipelineReadsDocumentTextBeforeInferringDate() async throws {
    let expectedText = "Report date 5 July 2026"
    let pipeline = makePipeline(
        documentText: expectedText,
        inferDocumentDate: { text in
            #expect(text == expectedText)
            return "2026-07-05"
        }
    )

    let output = try await HealthDataImporterEngine.processFile(
        at: URL(fileURLWithPath: "/tmp/report.pdf"),
        configuration: testConfiguration,
        pipeline: pipeline
    )
    let directPipelineOutput = try await pipeline.processFile(
        at: URL(fileURLWithPath: "/tmp/report.pdf"),
        configuration: testConfiguration
    )

    #expect(output.contains("\"totalObservations\" : 0"))
    #expect(directPipelineOutput == output)
}

@Test func importPipelineReportsTruthfulProgressInStageOrder() async throws {
    let recorder = ImportStageRecorder()
    let pipeline = makePipeline()

    _ = try await pipeline.processImport(
        at: URL(fileURLWithPath: "/tmp/report.pdf"),
        configuration: testConfiguration,
        progress: { stage in
            await recorder.append(stage)
        }
    )

    let stages = await recorder.stages
    #expect(stages == [
        .reading,
        .validatingInput,
        .extracting,
        .validatingResults
    ])
}

@Test func publicEngineEntryPointsRejectUnsupportedFilesBeforeCallingAProvider() async {
    let unsupportedURL = URL(fileURLWithPath: "/tmp/report.txt")
    let recorder = ImportStageRecorder()

    await #expect(throws: ImportError.self) {
        _ = try await HealthDataImporterEngine.processFile(
            at: unsupportedURL,
            configuration: testConfiguration
        )
    }
    await #expect(throws: ImportError.self) {
        _ = try await HealthDataImporterEngine.processImport(
            at: unsupportedURL,
            configuration: testConfiguration,
            progress: { stage in await recorder.append(stage) }
        )
    }
    await #expect(throws: ImportError.self) {
        _ = try await HealthDataImporterEngine.processImport(
            at: unsupportedURL,
            configuration: testConfiguration,
            identityProvider: UnavailableIdentityProvider()
        )
    }

    #expect(await recorder.stages == [.reading])
}

@Test(arguments: PipelineFailureStage.allCases)
func importPipelinePropagatesEveryStageFailure(_ stage: PipelineFailureStage) async {
    let pipeline = makeFailingPipeline(at: stage)

    do {
        _ = try await pipeline.processImport(
            at: URL(fileURLWithPath: "/tmp/report.pdf"),
            configuration: testConfiguration
        )
        Issue.record("Expected the \(stage.rawValue) stage to fail.")
    } catch let error as PipelineFailure {
        #expect(error.stage == stage)
    } catch {
        Issue.record("Unexpected error from \(stage.rawValue): \(error)")
    }
}

enum PipelineFailureStage: String, CaseIterable, Sendable {
    case reader
    case model
    case identity
    case validation
    case formatting
}

private struct PipelineFailure: Error, Sendable {
    let stage: PipelineFailureStage
}

private let testConfiguration = LLMConfiguration(
    apiKey: "test-key",
    model: "test-model",
    apiKeySource: "test"
)

private func makePipeline(
    documentText: String = "Report date 1 June 2026",
    modelResult: String = "{\"patient\":{},\"observations\":[]}",
    locallyInferredDate: String? = nil,
    inferDocumentDate: HealthDataImportPipeline.DateInferrer? = nil
) -> HealthDataImportPipeline {
    let identity = testIdentityReport
    return HealthDataImportPipeline(
        readDocument: { url in
            ImportedDocument(
                url: url,
                fileName: url.lastPathComponent,
                documentType: "pdf",
                text: documentText,
                originalCharacterCount: documentText.count,
                visibleCharacterCount: documentText.count,
                wasTruncated: false
            )
        },
        inferDocumentDate: inferDocumentDate ?? { _ in locallyInferredDate },
        extractModelResult: { _, _, progress in
            await progress(.extracting)
            return modelResult
        },
        validateIdentity: { _ in identity },
        validateResult: { result, identity in
            try HealthKitValidator.validate(rawLLMResponse: result, identityValidation: identity)
        },
        formatResult: { try OutputFormatter.prettyPrinted($0) }
    )
}

private func makeFailingPipeline(at failureStage: PipelineFailureStage) -> HealthDataImportPipeline {
    let identity = testIdentityReport
    let modelResult = "{\"patient\":{},\"observations\":[]}"

    return HealthDataImportPipeline(
        readDocument: { url in
            if failureStage == .reader {
                throw PipelineFailure(stage: .reader)
            }
            return ImportedDocument(
                url: url,
                fileName: "report.pdf",
                documentType: "pdf",
                text: "Report date 1 June 2026",
                originalCharacterCount: 27,
                visibleCharacterCount: 27,
                wasTruncated: false
            )
        },
        inferDocumentDate: { _ in "2026-06-01" },
        extractModelResult: { _, _, progress in
            await progress(.extracting)
            if failureStage == .model {
                throw PipelineFailure(stage: .model)
            }
            return modelResult
        },
        validateIdentity: { _ in
            if failureStage == .identity {
                throw PipelineFailure(stage: .identity)
            }
            return identity
        },
        validateResult: { result, identity in
            if failureStage == .validation {
                throw PipelineFailure(stage: .validation)
            }
            return try HealthKitValidator.validate(rawLLMResponse: result, identityValidation: identity)
        },
        formatResult: { result in
            if failureStage == .formatting {
                throw PipelineFailure(stage: .formatting)
            }
            return try OutputFormatter.prettyPrinted(result)
        }
    )
}

private actor ImportStageRecorder {
    private(set) var stages: [ImportProcessingStage] = []

    func append(_ stage: ImportProcessingStage) {
        stages.append(stage)
    }
}

private struct UnavailableIdentityProvider: ActiveUserIdentityProviding {
    func activeUserIdentity() async -> ActiveUserIdentity {
        ActiveUserIdentity(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: "test",
            healthKitDateOfBirth: nil,
            healthKitStatus: "test"
        )
    }
}

private let testIdentityReport = IdentityValidationReport(
    decision: .unableToVerify,
    extractedPatient: .init(name: nil, dateOfBirth: nil),
    activeUser: .init(
        localAccountFullName: nil,
        contactsMeCardName: nil,
        contactsMeCardDateOfBirth: nil,
        contactsStatus: "not tested",
        healthKitDateOfBirth: nil,
        healthKitStatus: "not tested"
    ),
    checks: [],
    reasons: []
)
