#if DEBUG
import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI

enum ImportUITestScenario: String {
    case upload
    case beforeAnalysis
    case beforeAnalysisHosted
    case beforeAnalysisDebug
    case processing
    case processingComplete
    case processingDebug
    case processingHosted
    case processingHostedAlternative
    case processingAutomatic
    case processingFailed
    case processingFailedDebug
    case review
    case reviewDebug
    case reviewPushed
    case reviewDebugOff
    case reviewReadyOnly
    case documents
    case documentsEmpty
    case documentsSingle
    case settings
    case settingsError
    case settingsFaceIDEnabled
    case settingsFaceIDFailure
    case settingsFaceIDUnavailable
    case faceIDLocked
    case startupStorageFailure
    case summary

    static var current: Self? {
        ProcessInfo.processInfo.environment["UI_TEST_SCENARIO"].flatMap(Self.init(rawValue:))
    }
}

struct ImportUITestScenarioView: View {
    let scenario: ImportUITestScenario

    private let providerCapability = ImportProviderCapability(
        configuration: LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "apple-foundation",
            apiKeySource: "on-device"
        )
    )

    var body: some View {
        if scenario == .startupStorageFailure {
            ImportHomeView(
                faceIDAuthenticator: UITestFaceIDAuthenticator(
                    availability: .available,
                    authenticationResult: true
                ),
                dependencies: Self.startupStorageFailureDependencies
            )
        } else if scenario == .reviewPushed {
            PushedReviewUITestScenarioView(result: Self.sampleReview)
        } else {
            NavigationStack {
            switch scenario {
            case .upload:
                UploadScreen(
                    providerCapability: providerCapability,
                    portraitAssetName: "DoctorFemaleSoutheastAsian",
                    storageWarning: nil,
                    openSettings: {},
                    selectDocument: {},
                    viewDocuments: {}
                )
            case .beforeAnalysis:
                BeforeAnalysisScreen(
                    context: Self.applePreparation,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    showProcessingDebugButtons: false,
                    openSettings: {},
                    analyze: {},
                    cancel: {}
                )
            case .beforeAnalysisHosted:
                BeforeAnalysisScreen(
                    context: Self.hostedPreparation,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    showProcessingDebugButtons: false,
                    openSettings: {},
                    analyze: {},
                    cancel: {}
                )
            case .beforeAnalysisDebug:
                BeforeAnalysisScreen(
                    context: Self.applePreparation,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    showProcessingDebugButtons: true,
                    openSettings: {},
                    analyze: {},
                    cancel: {}
                )
            case .processing:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    context: Self.applePreparation,
                    usesHostedModel: false,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    requiresImportReview: true,
                    showProcessingDebugButtons: false,
                    processingData: nil,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingComplete:
                ProcessingScreen(
                    state: .reviewing(Self.sampleReview),
                    context: Self.applePreparation,
                    usesHostedModel: false,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    requiresImportReview: true,
                    showProcessingDebugButtons: false,
                    processingData: Self.sampleReview.processingData,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingDebug:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    context: Self.applePreparation,
                    usesHostedModel: false,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    requiresImportReview: true,
                    showProcessingDebugButtons: true,
                    processingData: nil,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingHosted:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    context: Self.hostedPreparation,
                    usesHostedModel: true,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    requiresImportReview: true,
                    showProcessingDebugButtons: false,
                    processingData: nil,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingHostedAlternative:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    context: Self.hostedPreparation,
                    usesHostedModel: true,
                    hostedModelDisplayName: "GPT-4o mini",
                    requiresImportReview: true,
                    showProcessingDebugButtons: false,
                    processingData: nil,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingAutomatic:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    context: Self.applePreparation,
                    usesHostedModel: false,
                    hostedModelDisplayName: HostedImportModel.gemini.displayName,
                    requiresImportReview: false,
                    showProcessingDebugButtons: false,
                    processingData: nil,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingFailed, .processingFailedDebug:
                FailedAnalysisUITestScenarioView(showDebug: scenario == .processingFailedDebug)
                    .frame(maxWidth: ProcessInfo.processInfo.environment["UI_TEST_NARROW_LAYOUT"] == "1" ? 320 : .infinity)
            case .review, .reviewDebug, .reviewDebugOff, .reviewReadyOnly:
                ImportReviewScreen(
                    result: scenario == .reviewReadyOnly ? Self.sampleReadyOnlyReview : Self.sampleReview,
                    isSubmitting: false,
                    failure: nil,
                    showProcessingDebugButtons: scenario == .reviewDebug,
                    accept: {},
                    reject: {}
                )
            case .reviewPushed, .startupStorageFailure:
                EmptyView()
            case .documents:
                DocumentsScreen(
                    files: [Self.sampleFile, Self.sampleFileWithoutOriginal],
                    storageWarning: nil,
                    refresh: {},
                    selectDocument: { _ in },
                    retrieveOriginal: { file, directory in
                        try FileManager.default.createDirectory(
                            at: directory,
                            withIntermediateDirectories: true
                        )
                        let url = directory.appendingPathComponent(file.fileName)
                        try Data("Preview".utf8).write(to: url)
                        return url
                    },
                    deleteDocument: { _ in }
                )
            case .documentsEmpty:
                DocumentsScreen(
                    files: [],
                    storageWarning: nil,
                    refresh: {},
                    selectDocument: { _ in }
                )
            case .documentsSingle:
                DocumentsScreen(
                    files: [Self.sampleFile],
                    storageWarning: nil,
                    refresh: {},
                    selectDocument: { _ in }
                )
            case .settings:
                SettingsTestScenarioView(
                    installSamples: {
                        SampleFileInstallResult(
                            installedFileNames: ["one.pdf", "two.pdf", "three.pdf"],
                            destinationDirectory: FileManager.default.temporaryDirectory
                        )
                    }
                )
            case .settingsError:
                SettingsTestScenarioView(
                    installSamples: {
                        throw SampleFileInstallerError.bundledSamplesUnavailable
                    }
                )
            case .settingsFaceIDEnabled:
                SettingsTestScenarioView(requireFaceID: true)
            case .settingsFaceIDFailure:
                SettingsTestScenarioView(authenticationResult: false)
            case .settingsFaceIDUnavailable:
                SettingsTestScenarioView(
                    availability: .unavailable(
                        reason: "Face ID isn't available on this device."
                    )
                )
            case .faceIDLocked:
                FaceIDLockScreen(
                    isAuthenticating: false,
                    failureMessage: nil,
                    unlock: {}
                )
            case .summary:
                SummaryScreen(file: Self.sampleFile, recordChanged: {}, recordDeleted: {})
            }
            }
            .preferredColorScheme(forcedColorScheme)
            .transformEnvironment(\.dynamicTypeSize) { size in
                if let forcedDynamicTypeSize {
                    size = forcedDynamicTypeSize
                }
            }
        }
    }

    private var forcedColorScheme: ColorScheme? {
        ProcessInfo.processInfo.environment["UI_TEST_COLOR_SCHEME"] == "dark" ? .dark : nil
    }

    private var forcedDynamicTypeSize: DynamicTypeSize? {
        ProcessInfo.processInfo.environment["UI_TEST_DYNAMIC_TYPE_SIZE"] == "accessibility5"
            ? .accessibility5
            : nil
    }

    private static let applePreparation = ImportPreparationContext(
        fileName: "Health_Check_June_2025.pdf",
        documentType: "pdf",
        pageCount: 4,
        fileSizeBytes: 2_400_000,
        providerCapability: ImportProviderCapability(
            configuration: LLMConfiguration(
                provider: .appleFoundation,
                apiKey: "",
                model: "apple-foundation",
                apiKeySource: "on-device"
            )
        ),
        originalOCRData: "Weight 72 kg\nTemperature 51 C",
        modelInput: "Weight TOKEN_AAAA TOKEN_AAAB"
    )

    private static let hostedPreparation = ImportPreparationContext(
        fileName: "Health_Check_June_2025.pdf",
        documentType: "pdf",
        pageCount: 4,
        fileSizeBytes: 2_400_000,
        providerCapability: ImportProviderCapability(configuration: LLMConfiguration(
            provider: .openRouter,
            apiKey: "",
            model: "google/gemini-2.5-flash-lite",
            apiKeySource: "test"
        )),
        originalOCRData: "Weight 72 kg\nTemperature 51 C",
        modelInput: "Weight TOKEN_AAAA TOKEN_AAAB"
    )

    private static let sampleFile = StoredImportedFile(
        id: UUID(uuidString: "8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210")!,
        fileName: "Health Check - June 2025.pdf",
        documentDate: "2025-06-16",
        uploadedAt: Date(timeIntervalSince1970: 1_750_032_000),
        storedFileName: "8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210-document.pdf",
        processedOutput: sampleOutput
    )

    private static let sampleFileWithoutOriginal = StoredImportedFile(
        id: UUID(uuidString: "95B57FF1-78A8-4A53-AEF0-2570718C563D")!,
        fileName: "A very long specialist health report filename for accessibility testing.html",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 1_750_031_000),
        storedFileName: "95B57FF1-78A8-4A53-AEF0-2570718C563D",
        processedOutput: sampleOutput,
        originalRemovedAt: Date(timeIntervalSince1970: 1_750_031_100)
    )

    private static let sampleReview = try! ImportResultPresentation(
        processedImport: ProcessedImport(
            output: sampleOutput,
            documentDate: "2025-06-16",
            processingData: ProcessingDataRepresentations(
                originalOCRData: "Weight 72 kg\nTemperature 51 C\nLDL / HDL ratio 2.4",
                modelInput: "Weight TOKEN_AAAA TOKEN_AAAB\nTemperature TOKEN_AAAC TOKEN_AAAD",
                modelResponse: #"{"observations":[{"value":"TOKEN_AAAA","unit":"TOKEN_AAAB"}]}"#,
                untokenizedData: #"{"observations":[{"value":"72","unit":"kg"}]}"#
            )
        ),
        sourceFileName: "Health Check - June 2025.pdf"
    )

    private static let sampleReadyOnlyReview = try! ImportResultPresentation(
        processedImport: ProcessedImport(
            output: sampleReadyOnlyOutput,
            documentDate: "2025-06-16",
            processingData: ProcessingDataRepresentations(
                originalOCRData: "Weight 72 kg",
                modelInput: "Weight TOKEN_AAAA TOKEN_AAAB",
                modelResponse: #"{"observations":[{"value":"TOKEN_AAAA","unit":"TOKEN_AAAB"}]}"#,
                untokenizedData: #"{"observations":[{"value":"72","unit":"kg"}]}"#
            )
        ),
        sourceFileName: "Health Check - June 2025.pdf"
    )

    private static let sampleOutput = #"""
    {
      "extraction": {
        "sourceSummary": {"fileName":"document.pdf","truncated":false},
        "patient": {"name":"Sample Patient"},
        "clinician": {"name":"Dr. Sample Clinician"},
        "observations": [
          {"name":"Weight","value":"72","unit":"kg","date":"2025-06-16","sourceText":"Weight 72 kg"},
          {"name":"Temperature","value":"51","unit":"C","date":"2025-06-16","sourceText":"Temperature 51 C"},
          {"name":"LDL / HDL ratio","value":"2.4","date":"2025-06-16","sourceText":"LDL / HDL ratio 2.4"}
        ]
      },
      "identityValidation": {"decision":"accept","reasons":[]},
      "validation": {
        "summary": {"totalObservations":3,"accepted":1,"rejected":1,"unsupported":1},
        "observations": [
          {"index":0,"name":"Weight","value":"72","unit":"kg","date":"2025-06-16","appleHealthCategory":"bodyMeasurement","appleHealthKey":"HKQuantityTypeIdentifierBodyMass","canonicalValue":"72","canonicalUnit":"kg","decision":"accept","reasons":[]},
          {"index":1,"name":"Temperature","value":"51","unit":"C","date":"2025-06-16","appleHealthCategory":"vital","appleHealthKey":"HKQuantityTypeIdentifierBodyTemperature","canonicalValue":"51","canonicalUnit":"degC","decision":"reject","reasons":["Outside the supported safety range"]},
          {"index":2,"name":"LDL / HDL ratio","value":"2.4","date":"2025-06-16","appleHealthCategory":"other","decision":"unsupported","reasons":["No matching Apple Health data type"]}
        ]
      }
    }
    """#

    private static let sampleReadyOnlyOutput = #"""
    {
      "extraction": {
        "sourceSummary": {"fileName":"document.pdf","truncated":false},
        "patient": {"name":"Sample Patient"},
        "clinician": {"name":"Dr. Sample Clinician"},
        "observations": [
          {"name":"Weight","value":"72","unit":"kg","date":"2025-06-16","sourceText":"Weight 72 kg"}
        ]
      },
      "identityValidation": {"decision":"accept","reasons":[]},
      "validation": {
        "summary": {"totalObservations":1,"accepted":1,"rejected":0,"unsupported":0},
        "observations": [
          {"index":0,"name":"Weight","value":"72","unit":"kg","date":"2025-06-16","appleHealthCategory":"bodyMeasurement","appleHealthKey":"HKQuantityTypeIdentifierBodyMass","canonicalValue":"72","canonicalUnit":"kg","decision":"accept","reasons":[]}
        ]
      }
    }
    """#

    private static let startupStorageFailureDependencies = ImportViewModelDependencies(
        process: { _, _, _ in throw UITestScenarioError.unexpectedImport },
        archive: { _, _, _ in throw UITestScenarioError.unexpectedImport },
        scanStoredFiles: { throw UITestScenarioError.storageUnavailable },
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in }
    )
}

private struct FailedAnalysisUITestScenarioView: View {
    let showDebug: Bool
    @State private var viewModel = ImportViewModel(
        configuration: LLMConfiguration(provider: .openRouter, apiKey: "", model: "test/model", apiKeySource: "test"),
        dependencies: ImportViewModelDependencies(
            process: { _, _, _ in
                // Leave the in-flight state visible beyond XCTest's idle wait.
                try await Task.sleep(for: .seconds(4))
                throw URLError(.userAuthenticationRequired, userInfo: [
                    NSLocalizedDescriptionKey: String(repeating: "private-provider-detail ", count: 100)
                ])
            },
            archive: { processed, _, _ in
                ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
            },
            scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
            startSecurityScopedAccess: { _ in false },
            stopSecurityScopedAccess: { _ in }
        )
    )

    var body: some View {
        Group {
            if viewModel.state == .idle {
                Text("Upload").accessibilityIdentifier("failure-cancelled")
            } else {
                ProcessingScreen(
                    state: viewModel.state,
                    context: nil,
                    selectedFileName: viewModel.selectedFileName,
                    usesHostedModel: true,
                    hostedModelDisplayName: "Gemini",
                    requiresImportReview: true,
                    showProcessingDebugButtons: showDebug,
                    processingData: nil,
                    canRetry: viewModel.canRetry,
                    retry: { viewModel.retryImport() },
                    cancel: {
                        if viewModel.state.isProcessing { viewModel.cancelImport() }
                        else { viewModel.dismissFailure() }
                    },
                    continueToReview: {}
                )
            }
        }
        .task {
            viewModel.startImport(at: URL(fileURLWithPath: "/tmp/Long health document filename with multiple dates and detailed laboratory results.pdf"))
        }
    }
}

private enum UITestScenarioError: LocalizedError {
    case storageUnavailable
    case unexpectedImport

    var errorDescription: String? {
        switch self {
        case .storageUnavailable:
            "Stored documents are temporarily unavailable."
        case .unexpectedImport:
            "The UI test unexpectedly started an import."
        }
    }
}

@MainActor
private struct SettingsTestScenarioView: View {
    @State private var settings: ImportSettingsStore
    @State private var faceIDLockController: FaceIDLockController
    private let installSamples: () throws -> SampleFileInstallResult

    init(
        requireFaceID: Bool = false,
        availability: FaceIDAvailability = .available,
        authenticationResult: Bool = true,
        installSamples: @escaping () throws -> SampleFileInstallResult = {
            SampleFileInstallResult(
                installedFileNames: [],
                destinationDirectory: FileManager.default.temporaryDirectory
            )
        }
    ) {
        let settings = ImportSettingsStore(
            defaults: UserDefaults(
                suiteName: "HealthDataImporterIOSUITests.\(UUID().uuidString)"
            )!
        )
        settings.requireFaceID = requireFaceID
        _settings = State(initialValue: settings)
        _faceIDLockController = State(
            initialValue: FaceIDLockController(
                settings: settings,
                authenticator: UITestFaceIDAuthenticator(
                    availability: availability,
                    authenticationResult: authenticationResult
                )
            )
        )
        self.installSamples = installSamples
    }

    var body: some View {
        SettingsScreen(
            settings: settings,
            faceIDLockController: faceIDLockController,
            installSamples: installSamples
        )
    }
}

@MainActor
private final class UITestFaceIDAuthenticator: FaceIDAuthenticating {
    let availability: FaceIDAvailability
    private let authenticationResult: Bool

    init(
        availability: FaceIDAvailability,
        authenticationResult: Bool
    ) {
        self.availability = availability
        self.authenticationResult = authenticationResult
    }

    func authenticate(reason: String) async -> Bool {
        authenticationResult
    }
}

private struct PushedReviewUITestScenarioView: View {
    private enum Route: Hashable {
        case review
    }

    @State private var path: [Route] = []

    let result: ImportResultPresentation

    var body: some View {
        NavigationStack(path: $path) {
            ProcessingScreen(
                state: .extracting(fileName: "Health report.pdf"),
                context: nil,
                usesHostedModel: false,
                hostedModelDisplayName: HostedImportModel.gemini.displayName,
                requiresImportReview: true,
                showProcessingDebugButtons: false,
                processingData: nil,
                canRetry: false,
                retry: {},
                cancel: {},
                continueToReview: {}
            )
            .task {
                path.append(.review)
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .review:
                    ImportReviewScreen(
                        result: result,
                        isSubmitting: false,
                        failure: nil,
                        showProcessingDebugButtons: false,
                        accept: {},
                        reject: {}
                    )
                }
            }
        }
    }
}
#endif
