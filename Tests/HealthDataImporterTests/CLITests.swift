import Foundation
import Testing
@testable import HealthDataImporter
@testable import HealthDataImporterCore

@Test func cliRunnerPrintsExtractionAndArchiveFailureWithoutLosingOutput() async throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }
    let input = fixture.url("report with spaces.pdf")
    try Data("fixture".utf8).write(to: input)
    let processed = ProcessedImport(output: "{\"validated\":true}", documentDate: "2026-07-05")
    let dependencies = CLICommandDependencies(
        loadConfiguration: { testCLIConfiguration(provider: .appleFoundation) },
        processImport: { url, configuration in
            #expect(url == input)
            #expect(configuration.provider == .appleFoundation)
            return processed
        },
        archiveImport: { archived, url in
            #expect(archived.output == processed.output)
            #expect(url == input)
            return ArchivedImportResult(
                processedImport: archived,
                storedFile: nil,
                archiveWarning: "The health data was extracted, but the original file could not be archived: disk full"
            )
        },
        scanFiles: { throw CLITestError.unexpectedCall },
        retrieveFile: { _, _ in throw CLITestError.unexpectedCall },
        deleteFile: { _ in throw CLITestError.unexpectedCall }
    )

    let result = await CLICommandRunner(dependencies: dependencies).run(
        arguments: ["health-data-importer", "--provider", "apple-foundation", input.path]
    )

    #expect(result.exitCode == 0)
    #expect(result.stdout == "{\"validated\":true}\n")
    #expect(result.stderr == "Warning: The health data was extracted, but the original file could not be archived: disk full\n")
}

@Test func cliRunnerReportsSuccessfulArchive() async throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }
    let input = fixture.url("report.pdf")
    try Data("fixture".utf8).write(to: input)
    let processed = ProcessedImport(output: "result", documentDate: nil)
    let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let stored = StoredImportedFile(
        id: id,
        fileName: input.lastPathComponent,
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 1_700_000_000),
        storedFileName: "\(id.uuidString)-report.pdf"
    )
    let dependencies = CLICommandDependencies(
        loadConfiguration: { testCLIConfiguration(provider: .appleFoundation) },
        processImport: { _, _ in processed },
        archiveImport: { archived, _ in
            ArchivedImportResult(processedImport: archived, storedFile: stored, archiveWarning: nil)
        },
        scanFiles: { throw CLITestError.unexpectedCall },
        retrieveFile: { _, _ in throw CLITestError.unexpectedCall },
        deleteFile: { _ in throw CLITestError.unexpectedCall }
    )

    let result = await CLICommandRunner(dependencies: dependencies).run(
        arguments: ["health-data-importer", "--provider", "apple-foundation", input.path]
    )

    #expect(result.exitCode == 0)
    #expect(result.stdout == "result\n")
    #expect(result.stderr == "Stored original in iCloud with ID \(id.uuidString).\n")
}

@Test func cliSubprocessHelpUsesStdoutAndSuccessExit() throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }

    let result = try runCLI(["--help"], fixture: fixture)

    #expect(result.exitCode == 0)
    #expect(result.stdout == CLICommand.usage + "\n")
    #expect(result.stderr.isEmpty)
}

@Test(arguments: [
    [],
    ["--unknown"],
    ["--provider"],
    ["--provider", "invalid", "report.pdf"],
    ["files"],
    ["files", "unknown"],
    ["files", "list", "extra"],
    ["files", "retrieve"],
    ["files", "retrieve", "not-a-uuid"],
    ["files", "delete"],
    ["files", "delete", "not-a-uuid"]
])
func cliSubprocessRejectsInvalidAndMissingArguments(_ arguments: [String]) throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }

    let result = try runCLI(arguments, fixture: fixture)

    #expect(result.exitCode == 1)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.contains("Usage:"))
}

@Test func cliSubprocessReportsMissingFileAndCredentials() throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }

    let missing = try runCLI([fixture.url("missing report.pdf").path], fixture: fixture)
    #expect(missing.exitCode == 1)
    #expect(missing.stderr.contains("File not found:"))

    let existing = fixture.url("existing report.pdf")
    try Data("not opened because credentials fail first".utf8).write(to: existing)
    let credentials = try runCLI([existing.path], fixture: fixture)
    #expect(credentials.exitCode == 1)
    #expect(credentials.stderr.contains("Missing OPENROUTER_API_KEY"))
    #expect(credentials.stderr.contains("Usage:"))

    let proxyCredentials = try runCLI(
        [existing.path],
        fixture: fixture,
        extraEnvironment: ["OPENROUTER_ENDPOINT": "https://proxy.example.test/v1/chat/completions"]
    )
    #expect(proxyCredentials.exitCode == 1)
    #expect(proxyCredentials.stderr.contains("Missing OPENROUTER_PROXY_AUTH_TOKEN"))
}

@Test func cliSubprocessListsRetrievesAndDeletesStoredFilesWithEscapedControlCharacters() throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }
    let archive = fixture.url("archive", isDirectory: true)
    let store = try ImportedFileStore(rootURL: archive)
    let fileName = "Résumé report \tline\n二.pdf"
    let original = fixture.url(fileName)
    let contents = Data("original bytes".utf8)
    try contents.write(to: original)
    let stored = try store.store(
        fileAt: original,
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    let listed = try runCLI(["files", "list"], fixture: fixture, archive: archive)
    #expect(listed.exitCode == 0)
    #expect(listed.stderr.isEmpty)
    #expect(listed.stdout.hasPrefix("ID\tDOCUMENT DATE\tUPLOADED AT\tFILE NAME\n"))
    #expect(listed.stdout.contains(stored.id.uuidString))
    #expect(listed.stdout.contains("Résumé report \\tline\\n二.pdf"))
    #expect(!listed.stdout.contains("Résumé report \tline\n二.pdf"))

    let destination = fixture.url("retrieved", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let retrieved = try runCLI(
        ["files", "retrieve", stored.id.uuidString, destination.path + "/"],
        fixture: fixture,
        archive: archive
    )
    let retrievedURL = destination.appendingPathComponent(fileName)
    #expect(retrieved.exitCode == 0)
    #expect(retrieved.stdout == retrievedURL.path + "\n")
    #expect(try Data(contentsOf: retrievedURL) == contents)

    let deleted = try runCLI(
        ["files", "delete", stored.id.uuidString],
        fixture: fixture,
        archive: archive
    )
    #expect(deleted.exitCode == 0)
    #expect(deleted.stdout == "Deleted \(stored.id.uuidString).\n")

    let empty = try runCLI(["files", "list"], fixture: fixture, archive: archive)
    #expect(empty.exitCode == 0)
    #expect(empty.stdout == "No stored files.\n")
}

@Test func cliSubprocessReportsMissingStoredFiles() throws {
    let fixture = try CLITemporaryFixture()
    defer { fixture.remove() }
    let archive = fixture.url("archive", isDirectory: true)
    let missingID = UUID()

    let retrieve = try runCLI(
        ["files", "retrieve", missingID.uuidString],
        fixture: fixture,
        archive: archive
    )
    #expect(retrieve.exitCode == 1)
    #expect(retrieve.stdout.isEmpty)
    #expect(retrieve.stderr.contains("No stored file has ID \(missingID.uuidString)."))

    let delete = try runCLI(
        ["files", "delete", missingID.uuidString],
        fixture: fixture,
        archive: archive
    )
    #expect(delete.exitCode == 1)
    #expect(delete.stderr.contains("No stored file has ID \(missingID.uuidString)."))
}

private struct CLISubprocessResult {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

private func runCLI(
    _ arguments: [String],
    fixture: CLITemporaryFixture,
    archive: URL? = nil,
    extraEnvironment: [String: String] = [:]
) throws -> CLISubprocessResult {
    let process = Process()
    let stdout = Pipe()
    let stderr = Pipe()
    process.executableURL = try cliExecutableURL()
    process.arguments = arguments
    process.currentDirectoryURL = fixture.root
    process.standardOutput = stdout
    process.standardError = stderr
    var environment = ProcessInfo.processInfo.environment
    for key in [
        "OPENROUTER_API_KEY", "OPENROUTER_PROXY_AUTH_TOKEN", "OPENROUTER_ENDPOINT",
        "OPENROUTER_MODEL", "LLM_PROVIDER", "HEALTH_DATA_IMPORTER_LLM_PROVIDER", "LLM_PROMPT_PATH"
    ] {
        environment.removeValue(forKey: key)
    }
    environment["HEALTH_DATA_IMPORTER_ARCHIVE_DIR"] = (archive ?? fixture.url("archive", isDirectory: true)).path
    environment.merge(extraEnvironment) { _, replacement in replacement }
    process.environment = environment
    try process.run()
    process.waitUntilExit()

    return CLISubprocessResult(
        stdout: String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
        stderr: String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
        exitCode: process.terminationStatus
    )
}

private func cliExecutableURL() throws -> URL {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let packageCandidate = repositoryRoot.appendingPathComponent(".build/debug/health-data-importer")
    if FileManager.default.isExecutableFile(atPath: packageCandidate.path) {
        return packageCandidate
    }

    var directory = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        .deletingLastPathComponent()
    for _ in 0..<8 {
        let candidate = directory.appendingPathComponent("health-data-importer")
        if FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        directory.deleteLastPathComponent()
    }
    throw CLITestError.executableNotFound
}

private func testCLIConfiguration(provider: LLMProvider) -> LLMConfiguration {
    LLMConfiguration(
        provider: provider,
        apiKey: "",
        model: provider == .openRouter ? "test/model" : "apple-foundation",
        apiKeySource: "test"
    )
}

private struct CLITemporaryFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cli-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func url(_ name: String, isDirectory: Bool = false) -> URL {
        root.appendingPathComponent(name, isDirectory: isDirectory)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private enum CLITestError: Error {
    case executableNotFound
    case unexpectedCall
}
