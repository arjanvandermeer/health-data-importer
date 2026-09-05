import Foundation
import Testing

@Test func appleFoundationProviderContainsOnlyCallOrchestration() throws {
    let sources = repositoryRoot()
        .appendingPathComponent("Sources/HealthDataImporterCore", isDirectory: true)
    let provider = try source(named: "AppleFoundationModelProvider.swift", in: sources)

    #expect(provider.components(separatedBy: .newlines).count < 100)

    let responsibilitiesOwnedElsewhere = [
        "enum AppleFoundationAvailability",
        "enum ExtractionPromptBuilder",
        "struct AppleFoundationMetadataExtraction",
        "var jsonObject: [String: Any]"
    ]

    for declaration in responsibilitiesOwnedElsewhere {
        #expect(!provider.contains(declaration))
    }
}

@Test func appleFoundationComponentsRemainSeparatedByResponsibility() throws {
    let sources = repositoryRoot()
        .appendingPathComponent("Sources/HealthDataImporterCore", isDirectory: true)
    let componentDeclarations = [
        ("AppleFoundationAvailability.swift", "enum AppleFoundationAvailability"),
        ("ExtractionPromptBuilder.swift", "enum ExtractionPromptBuilder"),
        ("AppleFoundationRequestBudget.swift", "enum AppleFoundationRequestBudget"),
        ("AppleFoundationModels.swift", "struct AppleFoundationMetadataExtraction"),
        ("ExtractionResponsePostprocessor.swift", "enum ExtractionResponsePostprocessor"),
        ("SourceEvidenceVerifier.swift", "struct SourceEvidenceVerifier"),
        ("ObservationCandidates.swift", "enum ObservationCandidateExtractor"),
    ]

    for (fileName, declaration) in componentDeclarations {
        let contents = try source(named: fileName, in: sources)
        #expect(contents.contains(declaration))
    }
}

private func repositoryRoot(filePath: StaticString = #filePath) -> URL {
    URL(fileURLWithPath: "\(filePath)")
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func source(named fileName: String, in directory: URL) throws -> String {
    try String(
        contentsOf: directory.appendingPathComponent(fileName),
        encoding: .utf8
    )
}
