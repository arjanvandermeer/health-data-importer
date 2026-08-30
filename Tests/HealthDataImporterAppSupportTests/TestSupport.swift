import Foundation
import HealthDataImporterAppSupport
import HealthDataImporterCore

let appSupportTestConfiguration = LLMConfiguration(
    provider: .openRouter,
    apiKey: "",
    proxyAuthToken: "test-proxy-token",
    model: "test/model",
    apiKeySource: "test",
    endpoint: URL(string: "https://proxy.example/v1/chat/completions")!
)

func makeValidatedImport(documentDate: String? = "2026-07-05") -> ProcessedImport {
    ProcessedImport(
        output: """
        {
          "extraction": {
            "sourceSummary": {
              "fileName": "report.pdf",
              "documentType": "pdf",
              "inferredPrimaryDate": "2026-07-05",
              "primaryDateBasis": "reportDate",
              "truncated": true
            },
            "patient": {
              "name": "Alex Sample",
              "dateOfBirth": "1985-01-01",
              "age": 41,
              "sex": "Not specified",
              "identifiers": [
                {"type": "Report ID", "value": "DHR-2026-0001"}
              ]
            },
            "clinician": {
              "name": "Dr. Demo Clinician",
              "role": "Physician",
              "specialty": "General medicine"
            },
            "organization": {
              "name": "Example Wellness Clinic",
              "address": "1 Example Street",
              "phone": "+44 20 0000 0000"
            },
            "encounter": {
              "date": "2026-07-05",
              "type": "Annual review"
            },
            "observations": [
              {
                "name": "Height",
                "value": "178",
                "unit": "cm",
                "sourceText": "Height 178 cm Self-reported"
              },
              {
                "name": "Temperature",
                "value": "51",
                "unit": "C",
                "sourceText": "Temperature 51 C"
              },
              {
                "name": "Novel score",
                "value": "7",
                "unit": "count",
                "sourceText": "Novel score 7 count"
              }
            ]
          },
          "identityValidation": {
            "decision": "unableToVerify",
            "reasons": ["No active-user date of birth source is available."]
          },
          "validation": {
            "summary": {
              "totalObservations": 3,
              "accepted": 1,
              "rejected": 1,
              "unsupported": 1
            },
            "observations": [
              {
                "index": 0,
                "name": "Height",
                "value": "178",
                "unit": "cm",
                "date": "2026-07-05",
                "appleHealthCategory": "bodyMeasurement",
                "decision": "accept",
                "appleHealthKey": "HKQuantityTypeIdentifier.height",
                "canonicalValue": 1.78,
                "canonicalUnit": "m",
                "reasons": ["Mapped and passed checks."]
              },
              {
                "index": 1,
                "name": "Temperature",
                "value": "51",
                "unit": "C",
                "date": "2026-07-05",
                "appleHealthCategory": "vital",
                "decision": "reject",
                "appleHealthKey": "HKQuantityTypeIdentifier.bodyTemperature",
                "canonicalValue": 51,
                "canonicalUnit": "degC",
                "reasons": ["Temperature is outside the plausible range."]
              },
              {
                "index": 2,
                "name": "Novel score",
                "value": "7",
                "unit": "count",
                "date": "2026-07-05",
                "appleHealthCategory": "other",
                "decision": "unsupported",
                "appleHealthKey": null,
                "canonicalValue": null,
                "canonicalUnit": null,
                "reasons": ["No deterministic Apple Health mapping."]
              }
            ]
          }
        }
        """,
        documentDate: documentDate
    )
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.withLock { storage }
    }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

final class LockedTelemetryEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ImportTelemetryEvent] = []

    var values: [ImportTelemetryEvent] {
        lock.withLock { storage }
    }

    func append(_ event: ImportTelemetryEvent) {
        lock.withLock { storage.append(event) }
    }
}

final class LockedUptimeSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TimeInterval]

    init(_ values: [TimeInterval]) {
        self.values = values
    }

    func next() -> TimeInterval {
        lock.withLock {
            guard values.count > 1 else {
                return values.first ?? 0
            }
            return values.removeFirst()
        }
    }
}

actor AsyncSignal {
    private var isSignaled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !isSignaled else {
            return
        }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func signal() {
        guard !isSignaled else {
            return
        }
        isSignaled = true
        continuation?.resume()
        continuation = nil
    }
}

enum AppSupportTestError: LocalizedError {
    case processingFailed

    var errorDescription: String? {
        "The test processor failed."
    }
}
