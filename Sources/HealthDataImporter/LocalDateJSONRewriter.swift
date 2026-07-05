import Foundation

enum LocalDateJSONRewriter {
    static func apply(to value: Any, locallyInferredDate: InferredDocumentDate?) -> Any {
        guard let locallyInferredDate,
              var root = value as? [String: Any]
        else {
            return value
        }

        var sourceSummary = root["sourceSummary"] as? [String: Any] ?? [:]
        let previousDate = stringValue(sourceSummary["inferredPrimaryDate"])
        let previousBasis = stringValue(sourceSummary["primaryDateBasis"])
        sourceSummary["inferredPrimaryDate"] = locallyInferredDate.date
        sourceSummary["primaryDateBasis"] = locallyInferredDate.basis

        if sourceSummary["dateRangeFound"] == nil || sourceSummary["dateRangeFound"] is NSNull {
            sourceSummary["dateRangeFound"] = false
        }

        root["sourceSummary"] = sourceSummary

        if let observations = root["observations"] as? [[String: Any]] {
            root["observations"] = observations.map { observation in
                var updated = observation
                updated["date"] = locallyInferredDate.date
                return updated
            }
        }

        if dateConflict(previousDate, locallyInferredDate.date) || basisConflict(previousBasis, locallyInferredDate.basis) {
            var warnings = root["warnings"] as? [String] ?? []
            warnings.append("Document date was set locally from \(locallyInferredDate.basis) because the model date was missing or disagreed with locally extracted document text.")
            root["warnings"] = warnings
        }

        return root
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        default:
            return nil
        }
    }

    private static func dateConflict(_ modelDate: String?, _ localDate: String) -> Bool {
        guard let modelDate else {
            return true
        }

        return modelDate != localDate
    }

    private static func basisConflict(_ modelBasis: String?, _ localBasis: String) -> Bool {
        guard let modelBasis, modelBasis != "unknown" else {
            return true
        }

        return modelBasis != localBasis
    }
}
