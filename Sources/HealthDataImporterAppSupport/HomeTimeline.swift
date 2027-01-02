import Foundation
import HealthDataImporterCore

public struct HomeRecordSummary: Equatable, Sendable {
    public let count: Int
    public let latestImport: Date?

    public init(files: [StoredImportedFile]) {
        count = files.count
        latestImport = files.lazy.map(\.uploadedAt).max()
    }
}

public enum HomeTimeline {
    public static let headline = "Import a health report"
}
