#if DEBUG
import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI

enum ImportUITestScenario: String {
    case upload
    case processing
    case review
    case documents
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
        NavigationStack {
            switch scenario {
            case .upload:
                UploadScreen(
                    providerCapability: providerCapability,
                    portraitAssetName: "DoctorFemaleSoutheastAsian",
                    hasDocuments: true,
                    storageWarning: nil,
                    cancel: {},
                    selectDocument: {},
                    viewDocuments: {}
                )
            case .processing:
                ProcessingScreen(
                    state: .extracting(fileName: "Health report.pdf"),
                    canRetry: false,
                    retry: {},
                    cancel: {},
                    continueToReview: {}
                )
            case .review:
                ImportReviewScreen(
                    result: Self.sampleReview,
                    isSubmitting: false,
                    failure: nil,
                    accept: {},
                    reject: {}
                )
            case .documents:
                DocumentsScreen(
                    files: [Self.sampleFile],
                    storageWarning: nil,
                    refresh: {},
                    selectDocument: { _ in }
                )
            case .summary:
                SummaryScreen(file: Self.sampleFile, recordChanged: {}, recordDeleted: {})
            }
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
}
#endif
