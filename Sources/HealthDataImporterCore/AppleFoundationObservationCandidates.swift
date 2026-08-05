import Foundation

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct AppleFoundationObservationCandidate: Equatable, Sendable {
    let id: String
    let rawLabel: String
    let value: String
    let unit: String?
    let sourceText: String
    let deterministicName: String
    let deterministicCategory: String
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct AppleFoundationObservationClassification: Equatable, Sendable {
    let candidateID: String
    let name: String
    let appleHealthCategory: String
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct AppleFoundationProviderDiagnostics: Equatable, Sendable {
    let modelCallCount: Int
    let candidateCount: Int
    let modelClassifiedCount: Int
    let deterministicFallbackCount: Int
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct AppleFoundationObservationReconciliation: Sendable {
    let observations: [AppleFoundationObservation]
    let diagnostics: AppleFoundationProviderDiagnostics
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationObservationCandidateExtractor {
    private enum SectionScope: Equatable {
        case unscoped
        case categorized(String)
        case excluded

        var category: String? {
            guard case .categorized(let category) = self else {
                return nil
            }
            return category
        }
    }

    private struct Draft: Equatable {
        let rawLabel: String
        let value: String
        let unit: String?
        let sourceText: String
        let deterministicName: String
        let deterministicCategory: String
    }

    static func extract(from documentText: String) throws -> [AppleFoundationObservationCandidate] {
        let catalog = try HealthKitMetricCatalog.load()
        let registry = try DigitBearingTermRegistry.loadBundled()
        var sectionScope = SectionScope.unscoped
        var drafts: [Draft] = []

        for rawLine in documentText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else {
                continue
            }

            if let transition = sectionTransition(for: line) {
                sectionScope = transition
                continue
            }

            let parsed = draftsInLine(
                line,
                sectionScope: sectionScope,
                catalog: catalog,
                registry: registry
            )
            drafts.append(contentsOf: parsed)
        }

        let uniqueDrafts = unique(drafts)
        guard uniqueDrafts.count <= maximumCandidateCount else {
            throw AppleFoundationObservationCandidateError.tooManyCandidates(maximumCandidateCount)
        }

        return uniqueDrafts.enumerated().map { index, draft in
            AppleFoundationObservationCandidate(
                id: candidateID(for: index),
                rawLabel: draft.rawLabel,
                value: draft.value,
                unit: draft.unit,
                sourceText: draft.sourceText,
                deterministicName: draft.deterministicName,
                deterministicCategory: draft.deterministicCategory
            )
        }
    }

    private static func draftsInLine(
        _ line: String,
        sectionScope: SectionScope,
        catalog: HealthKitMetricCatalog,
        registry: DigitBearingTermRegistry
    ) -> [Draft] {
        guard let regex = try? NSRegularExpression(
            pattern: candidatePattern,
            options: [.caseInsensitive]
        ) else {
            return []
        }

        return regex.matches(
            in: line,
            range: NSRange(line.startIndex..., in: line)
        ).compactMap { match in
            guard let labelRange = Range(match.range(at: 1), in: line),
                  let valueRange = Range(match.range(at: 2), in: line) else {
                return nil
            }

            let rawLabel = String(line[labelRange]).trimmingCharacters(in: labelTrimCharacters)
            let value = String(line[valueRange])
                .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            let unit = Range(match.range(at: 3), in: line).map {
                String(line[$0]).trimmingCharacters(in: .whitespacesAndNewlines)
            }.flatMap { $0.isEmpty ? nil : $0 }
            guard AppleFoundationSourceEvidenceResolver.isMeasurementName(rawLabel) else {
                return nil
            }

            let classification = deterministicClassification(
                for: rawLabel,
                sectionCategory: sectionScope.category,
                catalog: catalog,
                registry: registry
            )
            guard acceptsCandidate(
                rawLabel: rawLabel,
                unit: unit,
                classificationIsKnown: classification.isKnown,
                sectionScope: sectionScope
            ) else {
                return nil
            }
            return Draft(
                rawLabel: rawLabel,
                value: value,
                unit: unit,
                sourceText: line,
                deterministicName: classification.name,
                deterministicCategory: classification.category
            )
        }
    }

    private static func deterministicClassification(
        for rawLabel: String,
        sectionCategory: String?,
        catalog: HealthKitMetricCatalog,
        registry: DigitBearingTermRegistry
    ) -> (name: String, category: String, isKnown: Bool) {
        if let semanticMatch = registry.semanticMatches(in: rawLabel)
            .first(where: { $0.entry.observationName != nil }) {
            return (
                semanticMatch.token,
                semanticMatch.entry.category ?? sectionCategory ?? "other",
                true
            )
        }

        if let mapping = catalog.mapping(for: rawLabel) {
            let mappedCategory = category(for: mapping.healthKitIdentifier)
                ?? AppleFoundationObservationCategoryResolver.category(for: rawLabel)
            return (
                rawLabel,
                mappedCategory ?? sectionCategory ?? "other",
                mappedCategory != nil
            )
        }

        if let resolvedCategory = AppleFoundationObservationCategoryResolver.category(for: rawLabel) {
            return (rawLabel, resolvedCategory, true)
        }

        return (
            rawLabel,
            sectionCategory ?? "other",
            sectionCategory != nil
        )
    }

    private static func acceptsCandidate(
        rawLabel: String,
        unit: String?,
        classificationIsKnown: Bool,
        sectionScope: SectionScope
    ) -> Bool {
        let normalizedLabel = normalizedHeading(rawLabel)
        if normalizedLabel == "page" || normalizedLabel.hasSuffix(" page") {
            return false
        }
        if classificationIsKnown {
            return true
        }
        if sectionScope == .excluded {
            return false
        }

        let wordCount = rawLabel.split(whereSeparator: { $0.isWhitespace }).count
        return sectionScope.category != nil || (unit != nil && wordCount <= 5)
    }

    private static func category(for healthKitIdentifier: String) -> String? {
        switch healthKitIdentifier {
        case "HKQuantityTypeIdentifier.height",
             "HKQuantityTypeIdentifier.bodyMass",
             "HKQuantityTypeIdentifier.bodyMassIndex",
             "HKQuantityTypeIdentifier.bodyFatPercentage",
             "HKQuantityTypeIdentifier.waistCircumference":
            return "bodyMeasurement"
        case "HKQuantityTypeIdentifier.heartRate",
             "HKQuantityTypeIdentifier.restingHeartRate",
             "HKQuantityTypeIdentifier.heartRateVariabilitySDNN",
             "HKQuantityTypeIdentifier.bloodPressureSystolic",
             "HKQuantityTypeIdentifier.bloodPressureDiastolic",
             "HKQuantityTypeIdentifier.respiratoryRate",
             "HKQuantityTypeIdentifier.oxygenSaturation",
             "HKQuantityTypeIdentifier.bodyTemperature":
            return "vital"
        case "HKQuantityTypeIdentifier.stepCount":
            return "activity"
        case "HKQuantityTypeIdentifier.dietaryEnergyConsumed",
             "HKQuantityTypeIdentifier.dietaryWater":
            return "nutrition"
        case "HKQuantityTypeIdentifier.bloodGlucose":
            return "lab"
        default:
            return nil
        }
    }

    private static func categoryForSectionHeading(_ value: String) -> String? {
        let normalized = normalizedHeading(value)

        if ["laboratory", "laboratory results", "lab results", "labs"].contains(normalized) {
            return "lab"
        }
        if ["vital signs", "vitals"].contains(normalized) {
            return "vital"
        }
        if ["body measurement", "body measurements", "anthropometric measurements"].contains(normalized) {
            return "bodyMeasurement"
        }
        if ["activity", "activity summary", "exercise", "exercise summary"].contains(normalized) {
            return "activity"
        }
        if ["nutrition", "nutrition summary", "dietary measurements"].contains(normalized) {
            return "nutrition"
        }
        return nil
    }

    private static func sectionTransition(for value: String) -> SectionScope? {
        guard value.range(
            of: #"(?<![A-Z0-9_])TOKEN_[A-Z]{4}(?![A-Z0-9_])|\d"#,
            options: .regularExpression
        ) == nil else {
            return nil
        }
        if let category = categoryForSectionHeading(value) {
            return .categorized(category)
        }

        let normalized = normalizedHeading(value)
        let excludedHeadings: Set<String> = [
            "executive summary", "summary", "patient details", "demographics",
            "lifestyle", "lifestyle snapshot", "assessment", "assessment and plan",
            "plan", "follow up", "follow up plan", "recommendations", "medications",
            "conditions", "allergies", "immunizations", "procedures"
        ]
        guard excludedHeadings.contains(normalized) else {
            return nil
        }
        return .excluded
    }

    private static func normalizedHeading(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unique(_ drafts: [Draft]) -> [Draft] {
        var seen = Set<String>()
        return drafts.filter { draft in
            let key = [draft.deterministicName, draft.value, draft.unit ?? ""]
                .map(normalize)
                .joined(separator: "|")
            return seen.insert(key).inserted
        }
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
    }

    private static func candidateID(for index: Int) -> String {
        var value = index
        var suffix = Array(repeating: Character("A"), count: 4)
        for position in stride(from: suffix.count - 1, through: 0, by: -1) {
            suffix[position] = Character(UnicodeScalar(65 + value % 26)!)
            value /= 26
        }
        return "CANDIDATE_" + String(suffix)
    }

    private static let maximumCandidateCount = 26 * 26 * 26 * 26
    private static let labelTrimCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "-:;,."))
    private static let semanticLabelPattern = #"TOKEN_(?![A-Z]{4}(?![A-Z_]))[A-Z]+(?:_[A-Z]+)*"#
    private static let textLabelPattern = #"[A-Za-z][A-Za-z0-9&().-]*(?:[ \t]+[A-Za-z][A-Za-z0-9&().-]*){0,7}"#
    private static let scalarPattern = #"(?:TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?)"#
    private static let valuePattern = scalarPattern
        + #"(?:[ \t]*(?:/|-|–|—|to)[ \t]*"# + scalarPattern + #")?"#
    private static let unitPattern = #"(?:TOKEN_[A-Z]{4}|%|[A-Za-zµμ°][A-Za-z0-9µμ°²]*(?:[/.^][A-Za-z0-9µμ°²]+)*)"#
    private static let candidatePattern = #"(?<![A-Za-z0-9_])("#
        + semanticLabelPattern + "|" + textLabelPattern
        + #")[ \t]*[:=]?[ \t]+("# + valuePattern + #")[ \t]*("# + unitPattern + #")?"#
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationObservationReconciler {
    static func reconcile(
        candidates: [AppleFoundationObservationCandidate],
        classifications: [AppleFoundationObservationClassification]
    ) -> AppleFoundationObservationReconciliation {
        let uniqueCandidates = unique(candidates)
        let classificationsByID = Dictionary(grouping: classifications, by: \.candidateID)
        var modelClassifiedCount = 0

        let observations = uniqueCandidates.map { candidate in
            let acceptedClassification = acceptedClassification(
                classificationsByID[candidate.id],
                for: candidate
            )
            if acceptedClassification != nil {
                modelClassifiedCount += 1
            }

            return AppleFoundationObservation(
                appleHealthCategory: acceptedClassification?.appleHealthCategory
                    ?? candidate.deterministicCategory,
                name: acceptedClassification?.name ?? candidate.deterministicName,
                value: candidate.value,
                unit: candidate.unit,
                referenceRange: nil,
                status: nil,
                date: nil,
                time: nil,
                endDateOrTime: nil,
                sourceText: candidate.sourceText
            )
        }

        return AppleFoundationObservationReconciliation(
            observations: observations,
            diagnostics: AppleFoundationProviderDiagnostics(
                modelCallCount: 1,
                candidateCount: uniqueCandidates.count,
                modelClassifiedCount: modelClassifiedCount,
                deterministicFallbackCount: uniqueCandidates.count - modelClassifiedCount
            )
        )
    }

    private static func acceptedClassification(
        _ classifications: [AppleFoundationObservationClassification]?,
        for candidate: AppleFoundationObservationCandidate
    ) -> AppleFoundationObservationClassification? {
        guard candidate.deterministicCategory == "other",
              let classifications,
              classifications.count == 1,
              let classification = classifications.first,
              allowedCategories.contains(classification.appleHealthCategory),
              !classification.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              nameIsTraceable(classification.name, to: candidate) else {
            return nil
        }
        return classification
    }

    private static func nameIsTraceable(
        _ modelName: String,
        to candidate: AppleFoundationObservationCandidate
    ) -> Bool {
        if candidate.sourceText.range(
            of: modelName,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) != nil {
            return true
        }

        if let registry = try? DigitBearingTermRegistry.loadBundled(),
           let candidateEntry = registry.semanticMatches(in: candidate.rawLabel).first?.entry,
           registry.entry(matchingModelName: modelName) == candidateEntry {
            return true
        }

        if let catalog = try? HealthKitMetricCatalog.load(),
           let candidateMapping = catalog.mapping(for: candidate.rawLabel),
           let modelMapping = catalog.mapping(for: modelName) {
            return candidateMapping.healthKitIdentifier == modelMapping.healthKitIdentifier
        }

        return false
    }

    private static func unique(
        _ candidates: [AppleFoundationObservationCandidate]
    ) -> [AppleFoundationObservationCandidate] {
        var seen = Set<String>()
        return candidates.filter { candidate in
            let key = [candidate.deterministicName, candidate.value, candidate.unit ?? ""]
                .map { $0.lowercased().replacingOccurrences(of: " ", with: "") }
                .joined(separator: "|")
            return seen.insert(key).inserted
        }
    }

    private static let allowedCategories = Set([
        "bodyMeasurement", "vital", "activity", "nutrition", "lab", "other"
    ])
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct AppleFoundationObservationCandidatePipelineOutput<Metadata> {
    let metadata: Metadata
    let reconciliation: AppleFoundationObservationReconciliation
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationObservationCandidatePipeline {
    static func run<Metadata>(
        documentText: String,
        request: ([AppleFoundationObservationCandidate]) async throws -> (
            metadata: Metadata,
            classifications: [AppleFoundationObservationClassification]
        )
    ) async throws -> AppleFoundationObservationCandidatePipelineOutput<Metadata> {
        let candidates = try AppleFoundationObservationCandidateExtractor.extract(from: documentText)
        let response = try await request(candidates)
        return AppleFoundationObservationCandidatePipelineOutput(
            metadata: response.metadata,
            reconciliation: AppleFoundationObservationReconciler.reconcile(
                candidates: candidates,
                classifications: response.classifications
            )
        )
    }
}

enum AppleFoundationObservationCandidateError: LocalizedError, Equatable {
    case tooManyCandidates(Int)

    var errorDescription: String? {
        switch self {
        case .tooManyCandidates(let maximum):
            return "The document contains more than \(maximum) observation candidates, so Apple Foundation processing was stopped."
        }
    }
}
#endif
