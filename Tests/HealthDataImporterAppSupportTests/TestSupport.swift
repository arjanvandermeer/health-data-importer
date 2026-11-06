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
        documentDate: documentDate,
        processingData: ProcessingDataRepresentations(
            originalOCRData: "Height 178 cm",
            modelInput: "Height TOKEN_AAAA cm",
            modelResponse: #"{"observations":[{"value":"TOKEN_AAAA","unit":"cm"}]}"#,
            untokenizedData: #"{"observations":[{"value":"178","unit":"cm"}]}"#
        )
    )
}

func makeReviewImport(decisions: [ImportObservationDecision]) throws -> ProcessedImport {
    let extractionObservations: [[String: Any]] = decisions.enumerated().map { index, _ in
        [
            "name": "Metric \(index + 1)",
            "value": "\(index + 1)",
            "unit": "count",
            "date": "2026-07-05",
            "sourceText": "Metric \(index + 1): \(index + 1) count"
        ]
    }
    let validatedObservations: [[String: Any]] = decisions.enumerated().map { index, decision in
        var observation: [String: Any] = [
            "index": index,
            "name": "Metric \(index + 1)",
            "value": "\(index + 1)",
            "unit": "count",
            "date": "2026-07-05",
            "appleHealthCategory": decision == .unsupported ? "other" : "lab",
            "decision": decision.rawValue,
            "reasons": decision == .accepted ? [] : ["Validation reason \(index + 1)"]
        ]
        if decision != .unsupported {
            observation["appleHealthKey"] = "HKQuantityTypeIdentifier.metric\(index + 1)"
            observation["canonicalValue"] = index + 1
            observation["canonicalUnit"] = "count"
        }
        return observation
    }
    let root: [String: Any] = [
        "extraction": [
            "sourceSummary": ["fileName": "report.pdf", "truncated": false],
            "observations": extractionObservations
        ],
        "identityValidation": ["decision": "accept", "reasons": []],
        "validation": [
            "summary": [
                "totalObservations": decisions.count,
                "accepted": decisions.filter { $0 == .accepted }.count,
                "rejected": decisions.filter { $0 == .rejected }.count,
                "unsupported": decisions.filter { $0 == .unsupported }.count
            ],
            "observations": validatedObservations
        ]
    ]
    let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    return ProcessedImport(
        output: String(decoding: data, as: UTF8.self),
        documentDate: "2026-07-05",
        processingData: ProcessingDataRepresentations(
            originalOCRData: "original",
            modelInput: "tokenized",
            modelResponse: "raw",
            untokenizedData: "restored"
        )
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

final class LockedPendingHealthImports: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PendingHealthImport] = []

    var values: [PendingHealthImport] {
        lock.withLock { storage }
    }

    func append(_ value: PendingHealthImport) {
        lock.withLock { storage.append(value) }
    }
}

final class LockedHealthKitReceipts: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [HealthKitImportReceipt] = []

    var values: [HealthKitImportReceipt] {
        lock.withLock { storage }
    }

    func append(_ value: HealthKitImportReceipt) {
        lock.withLock { storage.append(value) }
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

    func wait(
        timeout: TimeInterval,
        uptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pause: @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(10)) }
    ) async -> Bool {
        guard timeout.isFinite, timeout >= 0 else { return false }
        let deadline = uptime() + timeout
        while !isSignaled {
            guard !Task.isCancelled, uptime() < deadline else { return false }
            do {
                try await pause()
            } catch {
                return false
            }
        }
        return !Task.isCancelled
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
