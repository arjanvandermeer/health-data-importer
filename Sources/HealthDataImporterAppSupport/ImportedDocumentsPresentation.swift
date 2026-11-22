import Foundation
import HealthDataImporterCore

public enum ImportedDocumentsSortOrder: String, CaseIterable, Hashable, Identifiable, Sendable {
    case newestFirst
    case oldestFirst

    public var id: Self { self }

    public var label: String {
        switch self {
        case .newestFirst: "Newest first"
        case .oldestFirst: "Oldest first"
        }
    }
}

public enum ImportedDocumentsPresentation {
    public static func sorted(
        _ files: [StoredImportedFile],
        by order: ImportedDocumentsSortOrder
    ) -> [StoredImportedFile] {
        files.sorted { lhs, rhs in
            if lhs.uploadedAt == rhs.uploadedAt {
                return order == .newestFirst
                    ? lhs.id.uuidString > rhs.id.uuidString
                    : lhs.id.uuidString < rhs.id.uuidString
            }
            return order == .newestFirst
                ? lhs.uploadedAt > rhs.uploadedAt
                : lhs.uploadedAt < rhs.uploadedAt
        }
    }

    public static func displayFileName(for file: StoredImportedFile) -> String {
        let value = file.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "Health document" : value
    }

    public static func displayDocumentDate(
        for file: StoredImportedFile,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        if let value = file.documentDate,
           let date = parseDocumentDate(value, timeZone: timeZone) {
            return displayDate(date, locale: locale, timeZone: timeZone)
        }
        let dates = verifiedMeasurementDates(in: file.processedOutput, timeZone: timeZone).sorted()
        guard let first = dates.first, let last = dates.last else { return "Not available" }
        let start = displayDate(first, locale: locale, timeZone: timeZone)
        return first == last ? start : "\(start) - \(displayDate(last, locale: locale, timeZone: timeZone))"
    }

    public static func displayImportedDate(
        for file: StoredImportedFile,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: file.uploadedAt)
    }

    public static func importModel(for file: StoredImportedFile) -> String {
        guard let provenance = file.importProvenance else { return "Analysis details not recorded" }
        if provenance.onDevice {
            return provenance.provider == LLMProvider.appleVision.rawValue ? "Apple Vision" : "Apple Foundation Models"
        }
        return provenance.model ?? "Hosted model"
    }

    public static func importProcessing(for file: StoredImportedFile) -> String? {
        guard let provenance = file.importProvenance else { return nil }
        let location = provenance.onDevice ? "On-device" : "Hosted"
        let privacy = provenance.tokenized ? "Tokenized" : "Not tokenized"
        return "\(location) · \(privacy)"
    }

    private static func parseDocumentDate(_ value: String, timeZone: TimeZone) -> Date? {
        for format in ["yyyy-MM-dd", "dd MMM yyyy", "d MMM yyyy", "dd MMMM yyyy", "d MMMM yyyy"] {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            formatter.isLenient = false
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }

    // Only source-verified dates from validation may supply missing archive metadata.
    private static func verifiedMeasurementDates(in output: String?, timeZone: TimeZone) -> [Date] {
        struct Output: Decodable {
            struct Validation: Decodable {
                struct Observation: Decodable {
                    struct Evidence: Decodable {
                        struct DateEvidence: Decodable { let date: String }
                        let dateEvidence: DateEvidence?
                    }
                    let date: String?
                    let sourceEvidence: Evidence?
                }
                let observations: [Observation]
            }
            let validation: Validation
        }
        guard let data = output?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Output.self, from: data) else { return [] }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return decoded.validation.observations.compactMap { observation in
            guard let value = observation.date,
                  observation.sourceEvidence?.dateEvidence?.date == value,
                  let date = formatter.date(from: value),
                  formatter.string(from: date) == value else { return nil }
            return date
        }
    }

    private static func displayDate(
        _ date: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}
