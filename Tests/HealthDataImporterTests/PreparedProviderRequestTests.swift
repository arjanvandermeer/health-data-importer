import Testing
@testable import HealthDataImporterCore

struct PreparedProviderRequestTests {
    private static let source = "Date TOKEN_AAAA\nHeight TOKEN_AAAB cm"
    private static let prompt = "Extract source-backed observations.\n" + source
    private static let response = #"""
    {"observations":[{"name":"Height","value":"TOKEN_AAAB","unit":"cm","date":"TOKEN_AAAA","sourceText":"Height TOKEN_AAAB cm"}]}
    """#

    @Test func generationIsLazyAndUsesTheExactPreparedEvidence() async throws {
        let calls = GenerationCalls()
        let request = Self.preparedRequest { prompt in
            await calls.record(prompt)
            return Self.response
        }

        #expect(request.modelInput == Self.prompt)
        #expect(await calls.prompts.isEmpty)
        let exchange = try await request.send()
        #expect(await calls.prompts == [Self.prompt])
        #expect(exchange.modelInput == Self.prompt)
        #expect(exchange.modelDocumentText == Self.source)
        #expect(exchange.rawResponse == Self.response)
        #expect(exchange.response.observations.count == 1)
        let observation = try #require(exchange.response.observations.first)
        #expect(observation.value == "TOKEN_AAAB")
        #expect(observation.unit == "cm")
        #expect(observation.date == "TOKEN_AAAA")
        #expect(observation.sourceText == "Height TOKEN_AAAB cm")
    }

    @Test func cancelledGenerationDoesNotInvokeTheGenerator() async {
        let calls = GenerationCalls()
        let request = Self.preparedRequest { prompt in
            await calls.record(prompt)
            return Self.response
        }
        let execution = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await request.send()
        }

        await #expect(throws: CancellationError.self) { _ = try await execution.value }
        #expect(await calls.prompts.isEmpty)
    }

    @Test(arguments: [false, true])
    func cancelledGenerationDiscardsItsLateResponse(malformed: Bool) async {
        let calls = GenerationCalls()
        let request = Self.preparedRequest { prompt in
            await calls.record(prompt)
            // Model a response that returns normally despite cancellation.
            withUnsafeCurrentTask { $0?.cancel() }
            return malformed ? "not a JSON document" : Self.response
        }
        let execution = Task { try await request.send() }

        await #expect(throws: CancellationError.self) { _ = try await execution.value }
        #expect(await calls.prompts == [Self.prompt])
    }

    @Test func generationPropagatesFailureWithoutParsing() async {
        let request = Self.preparedRequest { _ in
            throw GenerationFixtureError.unavailable
        }
        await #expect(throws: GenerationFixtureError.unavailable) { _ = try await request.send() }
    }

    @Test func cancelledGenerationDiscardsAnAlreadyParsedExchange() async throws {
        let exchange = try ModelProviderExchange(
            modelInput: Self.prompt, rawResponse: Self.response, modelDocumentText: Self.source
        )
        let request = PreparedProviderRequest(modelInput: Self.prompt) {
            withUnsafeCurrentTask { $0?.cancel() }
            return exchange
        }
        let execution = Task { try await request.send() }

        await #expect(throws: CancellationError.self) { _ = try await execution.value }
    }

    private static func preparedRequest(
        generate: @escaping @Sendable (String) async throws -> String
    ) -> PreparedProviderRequest {
        PreparedProviderRequest(modelInput: prompt) {
            let rawResponse = try await generate(prompt)
            return try ModelProviderExchange(
                modelInput: prompt, rawResponse: rawResponse, modelDocumentText: source
            )
        }
    }
}

private actor GenerationCalls {
    private(set) var prompts: [String] = []

    func record(_ prompt: String) {
        prompts.append(prompt)
    }
}

private enum GenerationFixtureError: Error, Equatable {
    case unavailable
}
