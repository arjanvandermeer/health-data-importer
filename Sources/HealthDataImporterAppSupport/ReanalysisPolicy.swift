import CryptoKit
import Foundation
import HealthDataImporterCore

public enum ReanalysisError: LocalizedError {
    case missingOriginal
    case incompleteHistory
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .missingOriginal: "The original document is no longer available for re-analysis."
        case .incompleteHistory: "The saved measurement history could not be verified. Re-analysis cannot safely offer new measurements yet."
        case .unavailable: "Re-analysis is not available in this environment."
        }
    }
}

enum ReanalysisPolicy {
    // Compare health values, not model labels, response ordering, or source quote formatting.
    static func key(for observation: ImportObservationPresentation) throws -> String {
        try key(for: observation, includeTime: true)
    }

    private static func key(for observation: ImportObservationPresentation, includeTime: Bool) throws -> String {
        guard observation.decision == .accepted,
              let type = observation.appleHealthKey,
              let value = observation.canonicalValue ?? (observation.appleHealthKey == "HKCorrelationTypeIdentifier.bloodPressure" ? observation.value : nil),
              let unit = observation.canonicalUnit,
              let dateText = observation.date else { throw ReanalysisError.incompleteHistory }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        let numbers = components.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard !numbers.isEmpty, numbers.count == components.count, numbers.allSatisfy(\.isFinite) else {
            throw ReanalysisError.incompleteHistory
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        var date: Date?
        for format in ["yyyy-MM-dd", "dd MMM yyyy", "d MMM yyyy", "dd MMMM yyyy", "d MMMM yyyy", "yyyy/MM/dd"] {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: dateText) { date = parsed; break }
        }
        guard let date else { throw ReanalysisError.incompleteHistory }
        formatter.dateFormat = "yyyy-MM-dd"
        var material = [type, numbers.map { String($0) }.joined(separator: "/"), unit, formatter.string(from: date)]
        if includeTime, let time = observation.time {
            guard let instant = MeasurementDatePresentation.sampleDate(for: dateText, time: time, timeZone: TimeZone(secondsFromGMT: 0)!) else {
                throw ReanalysisError.incompleteHistory
            }
            material.append(String(instant.timeIntervalSince1970))
        }
        let encoded = try JSONEncoder().encode(material)
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }

    static func savedKeys(in file: StoredImportedFile) throws -> Set<String> {
        guard let receipt = file.healthKitImportReceipt else { throw ReanalysisError.incompleteHistory }
        if let keys = receipt.measurementKeys { return Set(keys) }
        if receipt.objects.isEmpty { return [] }
        // Legacy imports saved every ready observation before recording a successful archive.
        guard let presentation = ImportResultPresentation(storedFile: file),
              receipt.objects.count == presentation.readyObservations.count else {
            throw ReanalysisError.incompleteHistory
        }
        return Set(try presentation.readyObservations.map(key))
    }

    static func savedIndices(in result: ImportResultPresentation, keys: Set<String>) throws -> Set<Int> {
        Set(try result.readyObservations.compactMap { observation in
            if try keys.contains(key(for: observation)) { return observation.index }
            // Old receipts have only calendar-day precision. Do not resave those values when a new analysis finds a time.
            if observation.time != nil, try keys.contains(key(for: observation, includeTime: false)) { return observation.index }
            return nil
        })
    }

    static func prepareReview(_ result: ImportResultPresentation, previous file: StoredImportedFile) throws -> ImportResultPresentation {
        let keys = try savedKeys(in: file)
        var review = result
        review.alreadySavedIndices = try savedIndices(in: result, keys: keys)
        review.isReanalysis = true
        var shown = Set(try result.readyObservations.map(key))
        var nextIndex = (result.observations.map(\.index).max() ?? -1) + 1
        // Keep saved values visible even when the new analysis did not rediscover them.
        for old in try savedHistory(in: file) {
            let key = try key(for: old)
            guard keys.contains(key), shown.insert(key).inserted else { continue }
            review.observations.append(ImportObservationPresentation(
                index: nextIndex, name: old.name, value: old.value, unit: old.unit, date: old.date,
                category: old.category, appleHealthKey: old.appleHealthKey, canonicalValue: old.canonicalValue,
                canonicalUnit: old.canonicalUnit, sourceText: old.sourceText, decision: old.decision,
                reasons: old.reasons, sourceOccurrenceID: old.sourceOccurrenceID, time: old.time
            ))
            review.alreadySavedIndices.insert(nextIndex)
            nextIndex += 1
        }
        return review
    }

    static func merging(_ receipt: HealthKitImportReceipt, with file: StoredImportedFile) throws -> HealthKitImportReceipt {
        let keys = try savedKeys(in: file).union(receipt.measurementKeys ?? [])
        let objects = Set(file.healthKitImportReceipt?.objects ?? []).union(receipt.objects)
        var history = try savedHistory(in: file)
        if let data = receipt.measurementHistory {
            history.append(contentsOf: try JSONDecoder().decode([ImportObservationPresentation].self, from: data))
        }
        var seen: Set<String> = []
        history = try history.filter { try seen.insert(key(for: $0)).inserted }
        return HealthKitImportReceipt(objects: objects.sorted {
            ($0.externalUUID.uuidString, $0.typeIdentifier) < ($1.externalUUID.uuidString, $1.typeIdentifier)
        }, measurementKeys: keys.sorted(), measurementHistory: try JSONEncoder().encode(history))
    }

    private static func savedHistory(in file: StoredImportedFile) throws -> [ImportObservationPresentation] {
        let keys = try savedKeys(in: file)
        let history: [ImportObservationPresentation]
        if let data = file.healthKitImportReceipt?.measurementHistory {
            history = try JSONDecoder().decode([ImportObservationPresentation].self, from: data)
        } else {
            history = ImportResultPresentation(storedFile: file)?.readyObservations ?? []
        }
        return try history.filter { try keys.contains(key(for: $0)) }
    }
}
