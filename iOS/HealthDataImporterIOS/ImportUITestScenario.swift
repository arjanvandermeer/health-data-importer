#if DEBUG
import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI

enum ImportUITestScenario: String {
    case upload
    case processing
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
                    cancel: {}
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

    private static let sampleOutput = #"""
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
}
#endif
