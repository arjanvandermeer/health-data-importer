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
        guard let value = file.documentDate,
              let date = parseDocumentDate(value, timeZone: timeZone) else {
            return "Not available"
        }
        return displayDate(date, locale: locale, timeZone: timeZone, includesTime: false)
    }

    public static func displayImportedDate(
        for file: StoredImportedFile,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        displayDate(file.uploadedAt, locale: locale, timeZone: timeZone, includesTime: true)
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

    private static func displayDate(
        _ date: Date,
        locale: Locale,
        timeZone: TimeZone,
        includesTime: Bool
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = includesTime ? .short : .none
        return formatter.string(from: date)
    }
}
