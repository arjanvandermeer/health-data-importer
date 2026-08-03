import Foundation
import Testing

@Test func liveModelCanaryRunsOpenRouterRegressionTests() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let workflowURL = repositoryRoot
        .appendingPathComponent(".github/workflows/live-model-canary.yml")
    let workflow = try String(contentsOf: workflowURL, encoding: .utf8)

    #expect(workflow.contains("LLM_PROVIDER: openrouter"))
    #expect(workflow.contains("swift test --filter liveModel"))
    #expect(!workflow.contains("swift test --filter liveOpenRouter"))
}
