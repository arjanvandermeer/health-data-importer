#if DEBUG
import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI

enum ImportUITestScenario: String {
    case upload
    case uploadHosted
    case beforeAnalysis
    case partialBefore, partialBeforeLow, partialBeforeQuarter, partialProcessing, partialReview, tooLong, noReadableText
    case beforeAnalysisHosted
    case beforeAnalysisDebug
    case processing
    case processingReading
    case processingComplete
    case processingDebug
    case processingHosted
    case processingHostedAlternative
    case processingAutomatic
    case processingFailed
    case processingFailedDebug
    case review
    case reviewHosted
    case reviewDebug
    case reviewPushed
    case reviewDebugOff
    case reviewReadyOnly
    case documents
    case documentsEmpty
    case documentsSingle
    case documentsPartialDates
    case settings
    case settingsError
    case settingsFaceIDEnabled
    case settingsFaceIDFailure
    case settingsFaceIDUnavailable
    case faceIDLocked
    case startupStorageFailure
    case workbookPicker
    case summary
    case summaryPartial
    case summaryWithoutOriginal
    case reanalysisReview

    static var current: Self? {
        ProcessInfo.processInfo.environment["UI_TEST_SCENARIO"].flatMap(Self.init(rawValue:))
    }
}

struct ImportUITestScenarioView: View {
    let scenario: ImportUITestScenario
    @State private var uploadRequested = false
    @State private var mobileVitals = "waiting"
    @State private var partialAction: String?
    @State private var workbookFixtureStatus = "installing"
    @State private var workbookPreviewStarts = 0
    @State private var workbookPreviewStops = 0

    private let providerCapability = ImportProviderCapability(
        configuration: LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "apple-foundation",
            apiKeySource: "on-device"
        )
    )

    var body: some View {
        if scenario == .startupStorageFailure || scenario == .workbookPicker {
            ImportHomeView(
                faceIDAuthenticator: UITestFaceIDAuthenticator(
                    availability: .available,
                    authenticationResult: true
                ),
                dependencies: scenario == .workbookPicker ? Self.workbookPickerDependencies : Self.startupStorageFailureDependencies,
                previewAccess: previewAccess
            )
            .task {
                guard scenario == .workbookPicker else { return }
                do {
                    _ = try SampleFileInstaller.live().install()
                    workbookFixtureStatus = "ready"
                } catch {
                    workbookFixtureStatus = "installation failed"
                }
            }
            .overlay(alignment: .bottom) {
                if scenario == .workbookPicker {
                    VStack {
                        Text(workbookFixtureStatus).accessibilityIdentifier("workbook-fixture-status")
                        if observesWorkbookPreview {
                            Text("\(workbookPreviewStarts):\(workbookPreviewStops)")
                                .accessibilityIdentifier("workbook-preview-scope-counts")
                        }
                    }
                    .allowsHitTesting(false)
                } else if ProcessInfo.processInfo.environment["UI_TEST_MOBILE_VITALS"] == "1" {
                    Text(mobileVitals).accessibilityIdentifier("mobile-vitals-measurements")
                        .task {
                            while !Task.isCancelled {
                                mobileVitals = UserDefaults.standard.string(forKey: "ui-test.mobile-vitals") ?? "waiting"
                                try? await Task.sleep(for: .milliseconds(100))
                            }
                        }
                }
            }
        } else if scenario == .reviewPushed {
            PushedReviewUITestScenarioView(
                result: ProcessInfo.processInfo.environment["UI_TEST_WORKBOOK_REVIEW"] == "1"
                    ? Self.sampleWorkbookReview
                    : ProcessInfo.processInfo.environment["UI_TEST_REVIEW_LONG"] == "1"
                    ? Self.sampleLongReview
                    : (ProcessInfo.processInfo.environment["UI_TEST_REVIEW_READY_ONLY"] == "1"
                        ? Self.sampleReadyOnlyReview : Self.sampleReview)
            )
                .preferredColorScheme(forcedColorScheme)
                .transformEnvironment(\.dynamicTypeSize) { size in
                    if let forcedDynamicTypeSize {
                        size = forcedDynamicTypeSize
                    }
                }
        } else {
            NavigationStack {
            switch scenario {
            case .upload, .uploadHosted:
                UploadScreen(
                    providerCapability: scenario == .uploadHosted ? Self.hostedPreparation.providerCapability : providerCapability,
                    portraitAssetName: "DoctorFemaleSoutheastAsian",
                    storageWarning: nil,
                    openSettings: {},
                    selectDocument: { uploadRequested = true },
                    viewDocuments: {}
                )
                .alert("Document selection requested", isPresented: $uploadRequested) {
                    Button("OK", role: .cancel) {}
                }
            case .beforeAnalysis, .partialBefore, .partialBeforeLow, .partialBeforeQuarter:
                BeforeAnalysisScreen(
                    context: beforeAnalysisContext,
                    showProcessingDebugButtons: false,
                    openSettings: {},
                    analyze: { partialAction = "Analysis requested" },
                    cancel: {},
                    chooseAnother: { partialAction = "Another document requested" }
                )
                .alert(partialAction ?? "", isPresented: Binding(
                    get: { partialAction != nil }, set: { if !$0 { partialAction = nil } }
                )) { Button("OK", role: .cancel) { partialAction = nil } }
            case .beforeAnalysisHosted:
                BeforeAnalysisScreen(
                    context: Self.hostedPreparation,
                    showProcessingDebugButtons: false,
                    openSettings: {},
                    analyze: {},
                    cancel: {}
                )
            case .beforeAnalysisDebug:
                BeforeAnalysisScreen(
                    context: Self.applePreparation,
                    showProcessingDebugButtons: true,
                    openSettings: {},
                    analyze: {},
                    cancel: {}
                )
            case .processing, .partialProcessing, .tooLong, .noReadableText:
                ProcessingScreen(
                    state: recoveryState,
                    context: scenario == .partialProcessing ? Self.partialPreparation : Self.applePreparation,
                    providerCapability: Self.applePreparation.providerCapability,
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
                    providerCapability: Self.applePreparation.providerCapability,
                    requiresImportReview: true,
                    showProcessingDebugButtons: false,
                    processingData: Self.sampleReview.processingData,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingReading:
                let capability = Self.directProcessingCapability
                let fileName = "Fictional report.pdf"
                ProcessingScreen(
                    state: ProcessInfo.processInfo.environment["UI_TEST_VALIDATE_INPUT"] == "1"
                        ? .validatingInput(fileName: fileName) : .reading(fileName: fileName),
                    context: nil,
                    providerCapability: capability,
                    requiresImportReview: true,
                    showProcessingDebugButtons: false,
                    processingData: nil,
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .processingDebug:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    context: Self.applePreparation,
                    providerCapability: Self.applePreparation.providerCapability,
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
                    providerCapability: Self.hostedPreparation.providerCapability,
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
                    providerCapability: ImportProviderCapability(configuration: LLMConfiguration(
                        apiKey: "", model: "openai/gpt-5.4", apiKeySource: "test"
                    )),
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
                    providerCapability: Self.applePreparation.providerCapability,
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
            case .review, .reviewHosted, .reviewDebug, .reviewDebugOff, .reviewReadyOnly, .partialReview:
                ImportReviewScreen(
                    result: ProcessInfo.processInfo.environment["UI_TEST_EMPTY_REVIEW"] == "1" ? Self.emptyReview :
                        (scenario == .partialReview ? Self.partialReview : (scenario == .reviewReadyOnly ? Self.sampleReadyOnlyReview : Self.sampleReview)),
                    isSubmitting: false,
                    failure: nil,
                    providerCapability: scenario == .reviewHosted ? Self.hostedPreparation.providerCapability : Self.applePreparation.providerCapability,
                    showProcessingDebugButtons: scenario == .reviewDebug,
                    viewOriginal: { partialAction = "Original file requested" },
                    accept: {},
                    reject: {}
                )
                .alert(partialAction ?? "", isPresented: Binding(
                    get: { partialAction != nil }, set: { if !$0 { partialAction = nil } }
                )) { Button("OK") { partialAction = nil } }
            case .reviewPushed, .startupStorageFailure, .workbookPicker:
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
            case .documentsPartialDates:
                DocumentsScreen(
                    files: [Self.partialDatedFile], storageWarning: nil,
                    refresh: {}, selectDocument: { _ in }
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
            case .summary, .summaryPartial, .summaryWithoutOriginal:
                SummaryScreen(file: summaryFile, recordChanged: {}, recordDeleted: {}, reanalyse: { _ in partialAction = "Re-analysis requested" })
                    .alert(partialAction ?? "", isPresented: Binding(get: { partialAction != nil }, set: { if !$0 { partialAction = nil } })) {
                        Button("OK") { partialAction = nil }
                    }
            case .reanalysisReview:
                ImportReviewScreen(
                    result: Self.reanalysisReview, isSubmitting: false, failure: nil,
                    providerCapability: providerCapability, showProcessingDebugButtons: false,
                    accept: {}, reject: {}, acceptSelection: { indices in
                        partialAction = "Selected: \(indices.sorted().map(String.init).joined(separator: ","))"
                    }
                )
                .alert(partialAction ?? "", isPresented: Binding(get: { partialAction != nil }, set: { if !$0 { partialAction = nil } })) {
                    Button("OK") { partialAction = nil }
                }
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

    private var recoveryState: ImportWorkflowState {
        if scenario == .tooLong {
            return .failed(.init(title: "This document is too long", message: DocumentCompletenessError.tooLong.localizedDescription, documentRecovery: .smallerFile))
        }
        if scenario == .noReadableText {
            return .failed(.init(title: "We couldn’t read this document", message: DocumentCompletenessError.noReadableText.localizedDescription, documentRecovery: .readableCopy))
        }
        return .extracting(fileName: "Health report.pdf")
    }

    private var beforeAnalysisContext: ImportPreparationContext {
        if scenario == .beforeAnalysis { return Self.applePreparation }
        if scenario == .partialBefore { return Self.partialPreparation }
        let count = scenario == .partialBeforeLow ? 5 : 4
        return ImportPreparationContext(
            fileName: "Health_Check_June_2025.pdf", documentType: "pdf", pageCount: count,
            providerCapability: Self.applePreparation.providerCapability,
            originalOCRData: Self.applePreparation.originalOCRData, modelInput: Self.applePreparation.modelInput,
            completeness: DocumentCompleteness(pages: (1...count).map {
                .init(number: $0, status: $0 == 1 ? .readable : .noExtractableText)
            })
        )
    }

    private static let partialCoverage = DocumentCompleteness(pages: [
        .init(number: 1, status: .readable), .init(number: 2, status: .noExtractableText),
        .init(number: 3, status: .readable), .init(number: 4, status: .noExtractableText)
    ])
    private static let partialPreparation = ImportPreparationContext(
        fileName: "Health_Check_June_2025.pdf", documentType: "pdf", pageCount: 4,
        providerCapability: applePreparation.providerCapability,
        originalOCRData: applePreparation.originalOCRData, modelInput: applePreparation.modelInput,
        completeness: partialCoverage
    )
    private static let partialReview: ImportResultPresentation = {
        var root = try! JSONSerialization.jsonObject(with: Data(sampleOutput.utf8)) as! [String: Any]
        root["documentCompleteness"] = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(partialCoverage))
        let output = String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        return try! ImportResultPresentation(processedImport: ProcessedImport(output: output, documentDate: "2025-06-16"))
    }()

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

    private static let directProcessingCapability = ImportProviderCapability(configuration: LLMConfiguration(
        apiKey: "", model: "vendor/test-model-v1", apiKeySource: "test",
        endpoint: URL(string: "https://provider.example/v1/chat/completions")!,
        tokenizeModelData: false, hostedAuthentication: .directAPIKey
    ))

    private var summaryFile: StoredImportedFile {
        switch scenario {
        case .summaryPartial: Self.partialDatedFile
        case .summaryWithoutOriginal: Self.sampleFileWithoutOriginal
        default: Self.sampleFile
        }
    }

    private static let sampleFile = StoredImportedFile(
        id: UUID(uuidString: "8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210")!,
        fileName: "Health Check - June 2025.pdf",
        documentDate: "2025-06-16",
        uploadedAt: Date(timeIntervalSince1970: 1_750_032_000),
        storedFileName: "8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210-document.pdf",
        processedOutput: sampleOutput
    )

    private static let partialDatedFile: StoredImportedFile = {
        var root = try! JSONSerialization.jsonObject(with: Data(partialReview.rawJSON.utf8)) as! [String: Any]
        var validation = root["validation"] as! [String: Any]
        var observations = validation["observations"] as! [[String: Any]]
        for index in observations.indices {
            let date = index == 0 ? "2025-06-16" : "2025-06-18"
            observations[index]["date"] = date
            observations[index]["sourceEvidence"] = ["dateEvidence": ["date": date]]
        }
        validation["observations"] = observations
        root["validation"] = validation
        root["importProvenance"] = ["version": 1, "provider": "openrouter", "model": "vendor/test-model-v1", "onDevice": false, "tokenized": true]
        return StoredImportedFile(
            id: UUID(), fileName: "Multi-date report.pdf", documentDate: nil,
            uploadedAt: sampleFile.uploadedAt, storedFileName: "fixture",
            processedOutput: String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        )
    }()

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

    private static let emptyReview: ImportResultPresentation = {
        var output = try! JSONSerialization.jsonObject(with: Data(sampleOutput.utf8)) as! [String: Any]
        output["validation"] = ["summary": ["totalObservations": 0, "accepted": 0, "rejected": 0, "unsupported": 0], "observations": []]
        output["extraction"] = ["observations": []]
        return try! ImportResultPresentation(processedImport: .init(
            output: String(decoding: try! JSONSerialization.data(withJSONObject: output), as: UTF8.self), documentDate: nil
        ), sourceFileName: "Health Check - June 2025.pdf")
    }()

    private static let sampleWorkbookReview: ImportResultPresentation = {
        var output = try! JSONSerialization.jsonObject(with: Data(sampleOutput.utf8)) as! [String: Any]
        let rows: [[String: Any]] = (0..<60).map { index in
            let row = index / 2
            let weight = index.isMultiple(of: 2)
            let value = weight ? Double(700 + row) / 10 : Double(45 + row % 10) / 10
            return ["index": index, "name": weight ? "Weight" : "Blood Glucose", "value": String(value),
                    "unit": weight ? "kg" : "mmol/L", "canonicalUnit": weight ? "kg" : "mmol/L",
                    "canonicalValue": value, "date": String(format: "2026-07-%02d", 1 + row / 2),
                    "time": row.isMultiple(of: 2) ? "08:00:00Z" : "20:00:00Z", "decision": "accept",
                    "appleHealthKey": weight ? "HKQuantityTypeIdentifierBodyMass" : "HKQuantityTypeIdentifierBloodGlucose",
                    "appleHealthCategory": weight ? "bodyMeasurement" : "vital", "reasons": []]
        }
        output["validation"] = ["summary": ["totalObservations": 60, "accepted": 60, "rejected": 0, "unsupported": 0], "observations": rows]
        output["extraction"] = ["observations": rows]
        return try! ImportResultPresentation(processedImport: .init(
            output: String(decoding: try! JSONSerialization.data(withJSONObject: output), as: UTF8.self), documentDate: nil
        ), sourceFileName: "dummy_health_measurements.xlsx")
    }()

    // Match the reported long-to-empty transition: 8 ready, 0 rejected, 11 unsupported.
    private static let sampleLongReview: ImportResultPresentation = {
        var output = try! JSONSerialization.jsonObject(with: Data(sampleOutput.utf8)) as! [String: Any]
        var extraction = output["extraction"] as! [String: Any]
        var validation = output["validation"] as! [String: Any]
        let extracted = extraction["observations"] as! [[String: Any]]
        let validated = validation["observations"] as! [[String: Any]]
        extraction["observations"] = (0..<19).map { extracted[$0 < 8 ? 0 : 2] }
        validation["observations"] = (0..<19).map { index in
            var observation = validated[index < 8 ? 0 : 2]
            observation["index"] = index
            return observation
        }
        validation["summary"] = ["totalObservations": 19, "accepted": 8, "rejected": 0, "unsupported": 11]
        output["extraction"] = extraction
        output["validation"] = validation
        return try! ImportResultPresentation(
            processedImport: ProcessedImport(
                output: String(decoding: try! JSONSerialization.data(withJSONObject: output), as: UTF8.self),
                documentDate: "2025-06-16"
            ),
            sourceFileName: "Dummy Health Report.pdf"
        )
    }()

    private static let reanalysisReview: ImportResultPresentation = {
        var output = try! JSONSerialization.jsonObject(with: Data(sampleOutput.utf8)) as! [String: Any]
        var validation = output["validation"] as! [String: Any]
        var observations = validation["observations"] as! [[String: Any]]
        observations[1]["decision"] = "accept"
        observations[1]["canonicalValue"] = 36.7
        observations[1]["value"] = "36.7"
        validation["observations"] = observations
        output["validation"] = validation
        var result = try! ImportResultPresentation(processedImport: .init(
            output: String(decoding: try! JSONSerialization.data(withJSONObject: output), as: UTF8.self), documentDate: "2025-06-16"
        ))
        result.isReanalysis = true
        result.alreadySavedIndices = [0]
        return result
    }()

    private static let sampleOutput = #"""
    {
      "extraction": {
        "sourceSummary": {"fileName":"document.pdf","truncated":false},
        "patient": {"name":"Sample Patient"},
        "clinician": {"name":"Dr. Sample Clinician"},
        "observations": [
          {"name":"Weight","value":"72","unit":"kg","date":"2025-06-16","sourceText":"Weight 72 kg"},
          {"name":"Temperature","value":"51","unit":"C","date":"2025-06-15","sourceText":"2025-06-15 Temperature 51 C"},
          {"name":"LDL / HDL ratio","value":"2.4","date":null,"sourceText":"LDL / HDL ratio 2.4"}
        ]
      },
      "identityValidation": {"decision":"accept","reasons":[]},
      "validation": {
        "summary": {"totalObservations":3,"accepted":1,"rejected":1,"unsupported":1},
        "observations": [
          {"index":0,"name":"Weight","value":"72","unit":"kg","date":"2025-06-16","appleHealthCategory":"bodyMeasurement","appleHealthKey":"HKQuantityTypeIdentifierBodyMass","canonicalValue":"72","canonicalUnit":"kg","decision":"accept","reasons":[]},
          {"index":1,"name":"Temperature","value":"51","unit":"C","date":"2025-06-15","appleHealthCategory":"vital","appleHealthKey":"HKQuantityTypeIdentifierBodyTemperature","canonicalValue":"51","canonicalUnit":"degC","decision":"reject","reasons":["Outside the supported safety range"]},
          {"index":2,"name":"LDL / HDL ratio","value":"2.4","date":null,"appleHealthCategory":"other","decision":"unsupported","reasons":["No matching Apple Health data type"]}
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

    private var observesWorkbookPreview: Bool {
        scenario == .workbookPicker
            && ProcessInfo.processInfo.environment["UI_TEST_UNAVAILABLE_ORIGINAL"] == "1"
    }

    @MainActor
    private var previewAccess: DocumentPreviewAccess? {
        guard observesWorkbookPreview else { return nil }
        var attempts = 0
        return DocumentPreviewAccess(
            start: { url in
                guard url.lastPathComponent == "dummy_health_measurements.xlsx" else {
                    return url.startAccessingSecurityScopedResource()
                }
                workbookPreviewStarts += 1
                return true
            },
            stop: { url in
                if url.lastPathComponent == "dummy_health_measurements.xlsx" {
                    workbookPreviewStops += 1
                } else {
                    url.stopAccessingSecurityScopedResource()
                }
            },
            canRead: { url in
                if url.lastPathComponent == "dummy_health_measurements.xlsx" {
                    attempts += 1
                    if attempts == 2 { return false }
                }
                return FileManager.default.isReadableFile(atPath: url.path)
            }
        )
    }

    private static var workbookPickerDependencies: ImportViewModelDependencies {
        let output = sampleWorkbookReview.rawJSON
        return ImportViewModelDependencies(
            process: { url, _, progress in
                // Read the system-selected file with production code, then use fixed post-model review data.
                let prepared = try await HealthDataImporterEngine.prepareImport(
                    at: url,
                    configuration: LLMConfiguration(apiKey: "synthetic-not-used", model: "google/gemini-2.5-flash-lite", apiKeySource: "UI test"),
                    progress: progress
                )
                guard prepared.documentType == "office-spreadsheet",
                      prepared.originalOCRData.contains("Row 31:"),
                      prepared.originalOCRData.contains("2026-07-01 08:00:00Z") else {
                    throw UITestScenarioError.unexpectedImport
                }
                return ProcessedImport(output: output, documentDate: nil)
            },
            archive: { _, _, _ in throw UITestScenarioError.unexpectedImport },
            scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
            startSecurityScopedAccess: { $0.startAccessingSecurityScopedResource() },
            stopSecurityScopedAccess: { $0.stopAccessingSecurityScopedResource() }
        )
    }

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
        configuration: LLMConfiguration(provider: .openRouter, apiKey: "", model: "google/gemini-2.5-flash-lite", apiKeySource: "test"),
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
                    providerCapability: viewModel.providerCapability,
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
    @State private var ownModel: OwnModelSelectionStore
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
        let defaults = UserDefaults(suiteName: "HealthDataImporterIOSUITests.\(UUID().uuidString)")!
        let settings = ImportSettingsStore(defaults: defaults)
        if ProcessInfo.processInfo.environment["UI_TEST_ACTIVE_OWN_MODEL"] == "1" {
            let selection: [String: Any] = [
                "isEnabled": true,
                "configuration": ["endpoint": "https://example.invalid/v1/chat/completions", "model": "fictional/model"],
            ]
            defaults.set(try! JSONSerialization.data(withJSONObject: selection), forKey: "health-data-importer.own-model.selection.v1")
        }
        _ownModel = State(initialValue: OwnModelSelectionStore(defaults: defaults))
        settings.requireFaceID = requireFaceID
        settings.enableDeveloperTools = true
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
            ownModel: ownModel,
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
    private let providerCapability = ImportProviderCapability(configuration: LLMConfiguration(
        provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "test"
    ))

    var body: some View {
        NavigationStack(path: $path) {
            ProcessingScreen(
                state: .extracting(fileName: "Health report.pdf"),
                context: nil,
                providerCapability: providerCapability,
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
                        providerCapability: providerCapability,
                        showProcessingDebugButtons: ProcessInfo.processInfo.environment["UI_TEST_REVIEW_LONG"] == "1",
                        accept: {},
                        reject: {}
                    )
                }
            }
        }
    }
}
#endif
