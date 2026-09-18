import Foundation
import HealthDataImporterCore

public struct ImportMetadataField: Hashable, Identifiable, Sendable {
    public var id: String { label }
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct ImportMetadataSection: Hashable, Identifiable, Sendable {
    public var id: String { title }
    public let title: String
    public let fields: [ImportMetadataField]

    public init(title: String, fields: [ImportMetadataField]) {
        self.title = title
        self.fields = fields
    }
}

public struct ImportValidationSummary: Hashable, Sendable {
    public let total: Int
    public let accepted: Int
    public let rejected: Int
    public let unsupported: Int

    public init(total: Int, accepted: Int, rejected: Int, unsupported: Int) {
        self.total = total
        self.accepted = accepted
        self.rejected = rejected
        self.unsupported = unsupported
    }
}

public enum ImportObservationDecision: String, Codable, CaseIterable, Hashable, Sendable {
    case accepted = "accept"
    case rejected = "reject"
    case unsupported

    public var title: String {
        switch self {
        case .accepted: "Accepted"
        case .rejected: "Rejected"
        case .unsupported: "Unsupported"
        }
    }
}

public enum ImportReviewFilter: String, CaseIterable, Hashable, Identifiable, Sendable {
    case ready
    case rejected
    case unsupported

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ready: "Ready"
        case .rejected: "Rejected"
        case .unsupported: "Unsupported"
        }
    }

    public var decision: ImportObservationDecision {
        switch self {
        case .ready: .accepted
        case .rejected: .rejected
        case .unsupported: .unsupported
        }
    }

    public var emptyTitle: String {
        "No \(title) Metrics"
    }

    public var emptyDescription: String {
        switch self {
        case .ready:
            "No extracted metrics are eligible to write to Apple Health."
        case .rejected:
            "No extracted metrics were rejected by validation."
        case .unsupported:
            "Every extracted metric maps to a supported Apple Health type."
        }
    }

    public func observations(in result: ImportResultPresentation) -> [ImportObservationPresentation] {
        result.observations(for: decision)
    }
}

public struct ImportObservationPresentation: Codable, Hashable, Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let value: String?
    public let unit: String?
    public let date: String?
    public let time: String?
    public let category: String?
    public let appleHealthKey: String?
    public let canonicalValue: String?
    public let canonicalUnit: String?
    public let sourceText: String?
    public let sourceOccurrenceID: String?
    public let decision: ImportObservationDecision
    public let reasons: [String]

    public var displayValue: String? {
        [value, unit]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .nonEmpty
    }

    public var measurementDateDescription: String {
        MeasurementDatePresentation.description(for: date, time: time)
    }

    public init(
        index: Int,
        name: String,
        value: String?,
        unit: String?,
        date: String?,
        category: String?,
        appleHealthKey: String?,
        canonicalValue: String?,
        canonicalUnit: String?,
        sourceText: String?,
        decision: ImportObservationDecision,
        reasons: [String],
        sourceOccurrenceID: String? = nil,
        time: String? = nil
    ) {
        self.index = index
        self.name = name
        self.value = value
        self.unit = unit
        self.date = date
        self.time = time
        self.category = category
        self.appleHealthKey = appleHealthKey
        self.canonicalValue = canonicalValue
        self.canonicalUnit = canonicalUnit
        self.sourceText = sourceText
        self.sourceOccurrenceID = sourceOccurrenceID
        self.decision = decision
        self.reasons = reasons
    }
}

public struct ImportResultPresentation: Hashable, Sendable {
    public var alreadySavedIndices: Set<Int> = []
    public var isReanalysis: Bool = false
    public let completeness: DocumentCompleteness
    public let documentDate: String?
    public let metadataSections: [ImportMetadataSection]
    public let identityDecision: String
    public let summary: ImportValidationSummary
    public internal(set) var observations: [ImportObservationPresentation]
    public let warnings: [String]
    public let rawJSON: String
    public let processingData: ProcessingDataRepresentations?
    private let archivedFileName: String?

    public var documentTitle: String {
        let fileName = archivedFileName
            ?? metadataSections.first { $0.title == "Source" }?
                .fields.first { $0.label == "File" }?.value
        guard let fileName else {
            return "Health Document"
        }
        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        return stem
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: " - ", with: " — ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \Character.isWhitespace)
            .map { $0.localizedCapitalized }
            .joined(separator: " ")
    }

    public var clinicianName: String? {
        metadataSections.first { $0.title == "Clinician" }?
            .fields.first { $0.label == "Name" }?.value
    }

    public var observationsForHealthSummary: [ImportObservationPresentation] {
        observations.filter { $0.decision == .accepted && $0.appleHealthKey != nil }
    }

    public var readyObservations: [ImportObservationPresentation] {
        observations.filter { $0.decision == .accepted && !alreadySavedIndices.contains($0.index) }
    }

    public init(
        processedImport: ProcessedImport,
        archiveWarning: String? = nil,
        sourceFileName: String? = nil
    ) throws {
        try self.init(
            processedImport: processedImport,
            archiveWarning: archiveWarning,
            archivedFileName: sourceFileName
        )
    }

    public init?(storedFile: StoredImportedFile) {
        guard let output = storedFile.processedOutput else {
            return nil
        }
        try? self.init(
            processedImport: ProcessedImport(output: output, documentDate: storedFile.documentDate),
            archiveWarning: nil,
            archivedFileName: storedFile.fileName
        )
    }

    private init(
        processedImport: ProcessedImport,
        archiveWarning: String?,
        archivedFileName: String?
    ) throws {
        guard let data = processedImport.output.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let extraction = root["extraction"] as? [String: Any],
              let validation = root["validation"] as? [String: Any],
              let validationSummary = validation["summary"] as? [String: Any],
              let validatedObservations = validation["observations"] as? [[String: Any]] else {
            throw ImportResultPresentationError.invalidValidatedOutput
        }

        let extractionObservations = extraction["observations"] as? [[String: Any]] ?? []
        let observations = try validatedObservations.map { observation in
            guard let index = Self.intValue(observation["index"]),
                  extractionObservations.indices.contains(index) else {
                throw ImportResultPresentationError.invalidObservationIndex
            }
            guard let decisionValue = Self.stringValue(observation["decision"]),
                  let decision = ImportObservationDecision(rawValue: decisionValue) else {
                throw ImportResultPresentationError.invalidObservationDecision
            }
            let extractionObservation = extractionObservations[index]

            return ImportObservationPresentation(
                index: index,
                name: Self.stringValue(observation["name"]) ?? "Unnamed observation",
                value: Self.stringValue(observation["value"]),
                unit: Self.stringValue(observation["unit"]),
                date: Self.stringValue(observation["date"]),
                category: Self.stringValue(observation["appleHealthCategory"]),
                appleHealthKey: Self.stringValue(observation["appleHealthKey"]),
                canonicalValue: Self.stringValue(observation["canonicalValue"]),
                canonicalUnit: Self.stringValue(observation["canonicalUnit"]),
                sourceText: Self.stringValue(extractionObservation["sourceText"]),
                decision: decision,
                reasons: Self.stringArray(observation["reasons"]),
                sourceOccurrenceID: Self.stringValue((observation["sourceEvidence"] as? [String: Any])?["occurrenceID"]),
                time: Self.stringValue(observation["time"])
            )
        }

        let identity = root["identityValidation"] as? [String: Any] ?? [:]
        let identityDecision = Self.stringValue(identity["decision"]) ?? "unableToVerify"
        var warnings: [String] = []
        if let storedCoverage = root["documentCompleteness"] {
            completeness = try JSONDecoder().decode(DocumentCompleteness.self, from: JSONSerialization.data(withJSONObject: storedCoverage))
        } else {
            completeness = DocumentCompleteness()
        }
        if let warning = completeness.warning { warnings.append(warning) }
        if identityDecision != "accept" {
            warnings.append(contentsOf: Self.stringArray(identity["reasons"]))
        }
        if let sourceSummary = extraction["sourceSummary"] as? [String: Any],
           Self.boolValue(sourceSummary["truncated"]) == true {
            warnings.append("The source document was truncated before extraction.")
        }
        if let archiveWarning = archiveWarning?.trimmingCharacters(in: .whitespacesAndNewlines),
           !archiveWarning.isEmpty {
            warnings.append(archiveWarning)
        }
        if let inputWarning = processedImport.inputValidation.warningMessage {
            warnings.append(inputWarning)
        }

        self.documentDate = processedImport.documentDate
        self.metadataSections = Self.metadataSections(from: extraction)
        self.identityDecision = identityDecision
        self.summary = ImportValidationSummary(
            total: Self.intValue(validationSummary["totalObservations"]) ?? observations.count,
            accepted: Self.intValue(validationSummary["accepted"]) ?? observations.filter { $0.decision == .accepted }.count,
            rejected: Self.intValue(validationSummary["rejected"]) ?? observations.filter { $0.decision == .rejected }.count,
            unsupported: Self.intValue(validationSummary["unsupported"]) ?? observations.filter { $0.decision == .unsupported }.count
        )
        self.observations = observations
        var seenWarnings = Set<String>()
        self.warnings = warnings.filter { seenWarnings.insert($0).inserted }
        self.rawJSON = processedImport.output
        self.processingData = processedImport.processingData
        self.archivedFileName = archivedFileName
    }

    public func observations(for decision: ImportObservationDecision) -> [ImportObservationPresentation] {
        observations.filter { $0.decision == decision }
    }

    private static func metadataSections(from extraction: [String: Any]) -> [ImportMetadataSection] {
        var sections: [ImportMetadataSection] = []

        appendSection(
            title: "Patient",
            object: extraction["patient"],
            fields: [
                ("Name", "name"),
                ("Date of birth", "dateOfBirth"),
                ("Age", "age"),
                ("Sex", "sex")
            ],
            includeIdentifiers: true,
            to: &sections
        )
        appendSection(
            title: "Clinician",
            object: extraction["clinician"],
            fields: [
                ("Name", "name"),
                ("Role", "role"),
                ("Specialty", "specialty"),
                ("Identifier", "identifier")
            ],
            to: &sections
        )
        appendSection(
            title: "Organization",
            object: extraction["organization"],
            fields: [
                ("Name", "name"),
                ("Address", "address"),
                ("Phone", "phone")
            ],
            to: &sections
        )
        appendSection(
            title: "Encounter",
            object: extraction["encounter"],
            fields: [
                ("Date", "date"),
                ("Type", "type"),
                ("Reason", "reason")
            ],
            to: &sections
        )
        appendSection(
            title: "Source",
            object: extraction["sourceSummary"],
            fields: [
                ("File", "fileName"),
                ("Document type", "documentType"),
                ("Primary date", "inferredPrimaryDate"),
                ("Date basis", "primaryDateBasis")
            ],
            to: &sections
        )

        return sections
    }

    private static func appendSection(
        title: String,
        object: Any?,
        fields: [(String, String)],
        includeIdentifiers: Bool = false,
        to sections: inout [ImportMetadataSection]
    ) {
        guard let object = object as? [String: Any] else {
            return
        }
        var values = fields.compactMap { label, key -> ImportMetadataField? in
            guard let value = stringValue(object[key]) else {
                return nil
            }
            return ImportMetadataField(label: label, value: value)
        }
        if includeIdentifiers {
            let identifiers = (object["identifiers"] as? [[String: Any]] ?? []).compactMap { identifier -> String? in
                guard let value = stringValue(identifier["value"]) else {
                    return nil
                }
                if let type = stringValue(identifier["type"]) {
                    return "\(type): \(value)"
                }
                return value
            }
            if !identifiers.isEmpty {
                values.append(ImportMetadataField(label: "Identifiers", value: identifiers.joined(separator: ", ")))
            }
        }
        if !values.isEmpty {
            sections.append(ImportMetadataSection(title: title, fields: values))
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    private static func stringArray(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap(stringValue)
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber: number.intValue
        case let string as String: Int(string)
        default: nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool: bool
        case let number as NSNumber: number.boolValue
        case let string as String: Bool(string)
        default: nil
        }
    }
}

public enum ImportResultPresentationError: LocalizedError, Sendable {
    case invalidObservationDecision
    case invalidObservationIndex
    case invalidValidatedOutput

    public var errorDescription: String? {
        switch self {
        case .invalidObservationDecision:
            "The validated result contains an unknown observation decision."
        case .invalidObservationIndex:
            "The validated result could not be matched to its source observation."
        case .invalidValidatedOutput:
            "The validated result could not be prepared for display."
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
