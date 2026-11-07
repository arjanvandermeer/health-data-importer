import Foundation
import Testing
@testable import HealthDataImporterCore

#if canImport(FoundationModels)
import FoundationModels

struct AppleFoundationRequestBudgetTests {
    enum CountCancellation: CaseIterable, Sendable {
        case beforePreparation, instructions, schema, prompt

        var expectedCalls: [Self] {
            switch self {
            case .beforePreparation: []
            case .instructions: [.instructions]
            case .schema: [.instructions, .schema]
            case .prompt: [.instructions, .schema, .prompt]
            }
        }
    }

    @Test(arguments: CountCancellation.allCases)
    func countedBudgetStopsAfterCancellation(_ point: CountCancellation) async {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let document = requestBudgetDocument(text: "Height 178 cm")
        let counter = CancellingAppleFoundationTokenCounter(at: point)
        let preparation = Task {
            if point == .beforePreparation {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try await AppleFoundationRequestBudget.prepareTokenCounted(
                document: document, instructions: "Extract.", counter: counter
            )
        }

        await #expect(throws: CancellationError.self) { try await preparation.value }
        #expect(await counter.calls == point.expectedCalls)
    }

    @Test func cancelledMeasuredBudgetDoesNotBuildACountedRequest() async {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let document = requestBudgetDocument(text: "Height 178 cm")
        let preparation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AppleFoundationRequestBudget.prepareMeasured(
                document: document, contextSize: 4_096, fixedTokens: 700
            ) { _ in
                Issue.record("Cancelled preparation must not count the document prompt.")
                return 10
            }
        }
        await #expect(throws: CancellationError.self) { try await preparation.value }
    }

    @Test func cancelledFallbackBudgetDoesNotReturnAPreparedRequest() async {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let document = requestBudgetDocument(text: "Height 178 cm")
        let preparation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AppleFoundationRequestBudget.prepareFallback(
                document: document, instructions: "Extract."
            )
        }
        await #expect(throws: CancellationError.self) { try await preparation.value }
    }

    @Test func productionBudgetSelectorUsesInjectedTokensOrTheLegacyFallback() async throws {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let model = SystemLanguageModel.default
        let document = requestBudgetDocument(text: "Height 178 cm")
#if compiler(>=6.3)
        if #available(iOS 26.4, macOS 26.4, visionOS 26.4, *) {
            let prepared = try await AppleFoundationRequestBudget.prepare(
                document: document,
                instructions: "Extract.",
                model: model,
                tokenCounter: StubAppleFoundationTokenCounter(
                    contextSize: 4_096,
                    instructionTokens: 100,
                    schemaTokens: 500,
                    promptTokens: 400
                )
            )
            #expect(prepared.measuredInputTokens != nil)
            return
        }
#endif

        let prepared = try await AppleFoundationRequestBudget.prepare(
            document: document,
            instructions: "Extract.",
            model: model
        )
        #expect(prepared.measuredInputTokens == nil)
    }

    @Test func tokenCounterMeasuresTheCompleteRequestWithoutRequiringAppleIntelligence() async throws {
#if compiler(>=6.3)
        guard #available(iOS 26.4, macOS 26.4, visionOS 26.4, *) else { return }
        let counter = StubAppleFoundationTokenCounter(
            contextSize: 4_096,
            instructionTokens: 120,
            schemaTokens: 640,
            promptTokens: 500
        )

        let prepared = try await AppleFoundationRequestBudget.prepareTokenCounted(
            document: requestBudgetDocument(text: "Height 178 cm"),
            instructions: "Extract only source-backed health metadata.",
            counter: counter
        )

        #expect(
            prepared.measuredInputTokens
                == 120
                    + 640
                    + AppleFoundationInputBudget.reservedResponseTokens
                    + AppleFoundationInputBudget.safetyMarginTokens
                    + 500
        )
        #expect(prepared.measuredInputTokens.orZero <= counter.contextSize)
        #expect(prepared.document.text == "Height 178 cm")
#endif
    }

    @Test func tokenCounterRejectsFixedContentThatConsumesTheContext() async {
#if compiler(>=6.3)
        guard #available(iOS 26.4, macOS 26.4, visionOS 26.4, *) else { return }
        let counter = StubAppleFoundationTokenCounter(
            contextSize: 4_096,
            instructionTokens: 2_000,
            schemaTokens: 1_000,
            promptTokens: 1
        )

        await #expect(throws: AppleFoundationRequestBudgetError.self) {
            try await AppleFoundationRequestBudget.prepareTokenCounted(
                document: requestBudgetDocument(text: "Height 178 cm"),
                instructions: "Extract.",
                counter: counter
            )
        }
#endif
    }

    @Test func measuredBudgetRejectsOversizedEvidenceWithoutDroppingSections() async throws {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let source = "Report date 5 July 2026\nHeight 178 cm\n"
            + String(repeating: "Administrative narrative. ", count: 500)
            + "\nWeight 72.5 kg"
        await #expect(throws: AppleFoundationRequestBudgetError.self) {
            try await AppleFoundationRequestBudget.prepareMeasured(
                document: requestBudgetDocument(text: source), contextSize: 4_096,
                fixedTokens: 1_400, promptTokenCount: { $0.count }
            )
        }
    }

    @Test func measuredBudgetAcceptsARequestExactlyAtTheContextBoundary() async throws {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let document = requestBudgetDocument(text: "Height 178 cm")
        let candidates = try ObservationCandidateExtractor.extract(
            from: document.text
        )
        let userPrompt = ExtractionPromptBuilder.userPrompt(
            for: document,
            candidates: candidates
        )
        let fixedTokens = 700
        let contextSize = fixedTokens + userPrompt.count

        let prepared = try await AppleFoundationRequestBudget.prepareMeasured(
            document: document,
            contextSize: contextSize,
            fixedTokens: fixedTokens,
            promptTokenCount: { $0.count }
        )

        #expect(prepared.document.text == document.text)
        #expect(!prepared.document.wasTruncated)
        #expect(prepared.measuredInputTokens == contextSize)
    }

    @Test func measuredBudgetReportsAnActionableErrorWhenFixedContentCannotFit() async {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }

        await #expect(throws: AppleFoundationRequestBudgetError.self) {
            try await AppleFoundationRequestBudget.prepareMeasured(
                document: requestBudgetDocument(text: "Height 178 cm"),
                contextSize: 4_096,
                fixedTokens: 4_096,
                promptTokenCount: { $0.count }
            )
        }
    }

    @Test func measuredBudgetReportsAnActionableErrorWhenEvenMinimumEvidenceCannotFit() async {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }

        do {
            _ = try await AppleFoundationRequestBudget.prepareMeasured(
                document: requestBudgetDocument(text: "Height 178 cm"),
                contextSize: 4_096,
                fixedTokens: 4_095,
                promptTokenCount: { _ in 2 }
            )
            Issue.record("Expected the request to exceed the context window.")
        } catch let error as AppleFoundationRequestBudgetError {
            #expect(error.errorDescription?.contains("smaller document") == true)
            #expect(error.errorDescription?.contains("OpenRouter") == true)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func fallbackBudgetRejectsOversizedEvidenceWithoutDroppingSections() async throws {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let source = "Height 178 cm\n" + String(repeating: "Administrative narrative. ", count: 300)
        await #expect(throws: AppleFoundationRequestBudgetError.self) {
            try await AppleFoundationRequestBudget.prepareFallback(
                document: requestBudgetDocument(text: source), instructions: "Extract source-backed health metadata."
            )
        }
    }

    @Test func fallbackBudgetAccountsForTheWholeUnchangedRequest() async throws {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let document = requestBudgetDocument(text: "Height 178 cm")
        let prepared = try await AppleFoundationRequestBudget.prepareFallback(document: document, instructions: "Extract.")
        #expect(prepared.document.text == document.text)
        #expect(prepared.measuredInputTokens == nil)
        let total = AppleFoundationRequestBudget.fallbackTokenEstimate(prepared.userPrompt)
            + AppleFoundationInputBudget.fallbackFixedRequestTokenAllowance
            + AppleFoundationInputBudget.reservedResponseTokens
            + AppleFoundationInputBudget.safetyMarginTokens
        #expect(total <= AppleFoundationInputBudget.contextSize)
    }

    @Test func budgetErrorsDescribeBothFixedAndDocumentOverflow() {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }
        let fixed = AppleFoundationRequestBudgetError.fixedRequestExceedsContext(
            contextSize: 4_096,
            requiredTokens: 4_200
        )
        let document = AppleFoundationRequestBudgetError.documentCannotFit(
            contextSize: 4_096,
            requiredTokens: 4_100
        )

        #expect(fixed.errorDescription?.contains("bundled Apple Foundation prompt") == true)
        #expect(document.errorDescription?.contains("smaller document") == true)
    }

    @Test func fallbackEstimatorChargesDenseNonASCIIContentMoreThanLatinText() {
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else { return }

        #expect(AppleFoundationRequestBudget.fallbackTokenEstimate("abcdef") == 2)
        #expect(
            AppleFoundationRequestBudget.fallbackTokenEstimate("検査結果")
                > AppleFoundationRequestBudget.fallbackTokenEstimate("test")
        )
    }

    private func requestBudgetDocument(text: String) -> ImportedDocument {
        ImportedDocument(
            url: URL(fileURLWithPath: "/tmp/report.pdf"),
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            text: text,
            originalCharacterCount: text.count,
            visibleCharacterCount: text.count,
            wasTruncated: false,
            securityScanText: text
        )
    }
}

private extension Optional where Wrapped == Int {
    var orZero: Int { self ?? 0 }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private struct StubAppleFoundationTokenCounter: AppleFoundationTokenCounting {
    let contextSize: Int
    let instructionTokens: Int
    let schemaTokens: Int
    let promptTokens: Int

    func tokenCount(for prompt: FoundationModels.Prompt) async throws -> Int {
        promptTokens
    }

    func tokenCount(for instructions: Instructions) async throws -> Int {
        instructionTokens
    }

    func tokenCount(for schema: GenerationSchema) async throws -> Int {
        schemaTokens
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private actor CancellingAppleFoundationTokenCounter: AppleFoundationTokenCounting {
    typealias Point = AppleFoundationRequestBudgetTests.CountCancellation

    nonisolated let contextSize = 4_096
    private let cancellationPoint: Point
    private(set) var calls: [Point] = []

    init(at cancellationPoint: Point) {
        self.cancellationPoint = cancellationPoint
    }

    func tokenCount(for prompt: FoundationModels.Prompt) async throws -> Int { count(.prompt) }
    func tokenCount(for instructions: Instructions) async throws -> Int { count(.instructions) }
    func tokenCount(for schema: GenerationSchema) async throws -> Int { count(.schema) }

    private func count(_ point: Point) -> Int {
        calls.append(point)
        if point == cancellationPoint {
            // Model a counter that returns a value even though the awaiting task was cancelled.
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return 10
    }
}
#endif
