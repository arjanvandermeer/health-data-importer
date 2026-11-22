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
    public static let headlines = [
        "LESS PAPER. MORE YOU.",
        "YOUR HEALTH. MADE CLEARER.",
        "YOUR REPORTS. ONE CLEAR PICTURE.",
        "FROM DOCUMENTS. TO UNDERSTANDING.",
        "MORE CLARITY. LESS SEARCHING.",
        "YOUR HEALTH STORY. COMING TOGETHER.",
        "REPORTS INTO RECORDS.",
        "BRING YOUR HEALTH INTO FOCUS."
    ]

    public static func headlineForLaunch(defaults: UserDefaults) -> String {
        let key = "health-data-importer.home.next-headline.v1"
        let savedIndex = defaults.integer(forKey: key)
        let index = headlines.indices.contains(savedIndex) ? savedIndex : 0
        defaults.set((index + 1) % headlines.count, forKey: key)
        return headlines[index]
    }
}
