import Foundation
@testable import HealthDataImporterCore

enum HostedWorkbookRegression {
    enum ConfigurationError: Error { case missingCredentials }

    static func requireCredentials(_ configuration: LLMConfiguration) throws {
        let hasKey = !configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasProxyToken = !configuration.proxyAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard configuration.endpoint.host?.lowercased() == "openrouter.ai" ? hasKey : (hasKey || hasProxyToken) else {
            throw ConfigurationError.missingCredentials
        }
    }

    static let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Samples/dummy_health_measurements.xlsx")

    private struct Measurement: Hashable {
        let name: String
        let value: Double
        let unit: String
        let date: String
        let time: String
    }

    static func findings(in rows: [[String: Any]]) -> [String] {
        var findings: [String] = []
        if rows.count != 60 { findings.append("measurement_count") }
        let expected = Set((0..<30).flatMap { index in
            [
                Measurement(name: "HKQuantityTypeIdentifier.bodyMass", value: Double(700 + index) / 10,
                            unit: "kg", date: date(index), time: time(index)),
                Measurement(name: "HKQuantityTypeIdentifier.bloodGlucose", value: Double(45 + index % 10) / 10,
                            unit: "mmol/L", date: date(index), time: time(index))
            ]
        })
        var actual: Set<Measurement> = []
        var evidenceIDs: Set<String> = []
        for row in rows {
            guard row["decision"] as? String == "accept",
                  let name = row["appleHealthKey"] as? String,
                  let rawValue = row["value"] as? String, let value = Double(rawValue), value.isFinite,
                  let unit = row["unit"] as? String,
                  let date = row["date"] as? String, let time = row["time"] as? String,
                  let evidence = row["sourceEvidence"] as? [String: Any],
                  let id = evidence["occurrenceID"] as? String, !id.isEmpty else {
                findings.append("invalid_or_unverified_measurement")
                continue
            }
            actual.insert(Measurement(name: name, value: value, unit: unit, date: date, time: time))
            evidenceIDs.insert(id)
        }
        if actual != expected { findings.append("measurement_associations") }
        if evidenceIDs.count != 60 { findings.append("source_occurrence_count") }
        return findings
    }

    private static func date(_ index: Int) -> String { String(format: "2026-07-%02d", 1 + index / 2) }
    private static func time(_ index: Int) -> String { index.isMultiple(of: 2) ? "08:00:00Z" : "20:00:00Z" }

    static func evaluate(configuration: LLMConfiguration) async throws -> [String] {
        let pipeline = HealthDataImportPipeline(
            readDocument: { try DocumentReader.importDocument(from: $0) },
            inferDocumentDate: { DocumentDateInferrer.inferPrimaryDate(from: $0)?.date },
            validateInput: { try PromptInjectionValidator.validate(document: $0) },
            extractModelResult: {
                try await LLMClient().extractValidatedAppleHealthDataResult(from: $0, configuration: $1, progress: $2)
            },
            validateIdentity: { PatientIdentityValidator.validate(extracted: $0.patient, activeUser: .init(
                localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
                contactsStatus: "Not accessed for synthetic evaluation", healthKitDateOfBirth: nil,
                healthKitStatus: "Not accessed for synthetic evaluation")) },
            validateResult: { try HealthKitValidator(catalog: HealthKitMetricCatalog.load()).validate(response: $0, identityValidation: $1) },
            formatResult: { try OutputFormatter.prettyPrinted($0) }
        )
        let result = try await pipeline.processImport(at: sample, configuration: configuration)
        guard let root = try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any],
              let validation = root["validation"] as? [String: Any],
              let rows = validation["observations"] as? [[String: Any]] else { return ["invalid_validation_output"] }
        return findings(in: rows)
    }
}
