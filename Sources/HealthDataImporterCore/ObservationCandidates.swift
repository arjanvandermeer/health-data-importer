import Foundation

struct ObservationCandidate: Equatable, Sendable {
    let id: String
    let rawLabel: String
    let value: String
    let unit: String?
    let sourceText: String
    let deterministicName: String
    let deterministicCategory: String
}

struct ObservationClassification: Equatable, Sendable {
    let candidateID: String
    let name: String
    let appleHealthCategory: String
}

struct ExtractionDiagnostics: Equatable, Sendable {
    let modelCallCount: Int
    let candidateCount: Int
    let modelClassifiedCount: Int
    let deterministicFallbackCount: Int
}

struct ObservationReconciliation: Sendable {
    let observations: [ExtractedObservation]
    let diagnostics: ExtractionDiagnostics
}

enum ObservationCandidateExtractor {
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

    static func extract(from documentText: String) throws -> [ObservationCandidate] {
        let catalog = try HealthKitMetricCatalog.load()
        let registry = try DigitBearingTermRegistry.loadBundled()
        let tables = StructuredTableText.analyze(documentText)
        let tableMeasurements = Dictionary(grouping: tables.measurements, by: \.lineIndex)
        var sectionScope = SectionScope.unscoped
        var drafts: [Draft] = []

        for (lineIndex, rawLine) in documentText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if tables.tableLineIndices.contains(lineIndex) {
                for measurement in tableMeasurements[lineIndex] ?? [] {
                    guard isMeasurementName(measurement.label) else { continue }
                    let classification = deterministicClassification(
                        for: measurement.label, sectionCategory: sectionScope.category,
                        catalog: catalog, registry: registry
                    )
                    guard acceptsCandidate(
                        rawLabel: measurement.label, unit: measurement.unit,
                        classificationIsKnown: classification.isKnown, sectionScope: sectionScope
                    ) else { continue }
                    drafts.append(Draft(
                        rawLabel: measurement.label, value: measurement.value, unit: measurement.unit,
                        sourceText: measurement.sourceText, deterministicName: classification.name,
                        deterministicCategory: classification.category
                    ))
                }
                continue
            }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else {
                continue
            }

            if let transition = sectionTransition(for: line) {
                sectionScope = transition
                continue
            }

            let measurementText = DocumentDateInferrer.leadingDateLength(in: line).map {
                (line as NSString).substring(from: $0).trimmingCharacters(in: .whitespaces)
            } ?? line
            let parsed = draftsInLine(
                measurementText, sourceText: line,
                sectionScope: sectionScope,
                catalog: catalog,
                registry: registry
            )
            drafts.append(contentsOf: parsed)
        }

        let uniqueDrafts = drafts
        guard uniqueDrafts.count <= maximumCandidateCount else {
            throw ObservationCandidateError.tooManyCandidates(maximumCandidateCount)
        }

        return uniqueDrafts.enumerated().map { index, draft in
            ObservationCandidate(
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

    private static func isMeasurementName(_ name: String) -> Bool {
        !["clinician", "doctor", "provider", "patient", "patient name", "sex", "clinic",
          "organization", "page", "report id", "report date", "date of birth", "status"]
            .contains(name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func draftsInLine(
        _ line: String,
        sourceText: String,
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
                  let valueRange = Range(match.range(at: 3), in: line) else {
                return nil
            }

            var rawLabel = String(line[labelRange]).trimmingCharacters(in: labelTrimCharacters)
            let value = String(line[valueRange])
                .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            func capturedUnit(_ index: Int) -> String? {
                Range(match.range(at: index), in: line).map {
                    String(line[$0]).trimmingCharacters(in: .whitespacesAndNewlines)
                }.flatMap { $0.isEmpty ? nil : $0 }
            }
            let labelUnit = capturedUnit(2)
            let valueUnit = capturedUnit(4)
            let unit = valueUnit ?? labelUnit
            // Conflicting explicit units must not silently select a conversion.
            // Retaining the qualifier in the name leaves the candidate unsupported.
            if let labelUnit, let valueUnit,
               comparableUnit(labelUnit) != comparableUnit(valueUnit) {
                rawLabel += " " + labelUnit
            }
            guard isMeasurementName(rawLabel) else {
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
                sourceText: sourceText,
                deterministicName: classification.name,
                deterministicCategory: classification.category
            )
        }
    }

    private static func comparableUnit(_ unit: String) -> String {
        let value = unit.hasPrefix("(") && unit.hasSuffix(")")
            ? String(unit.dropFirst().dropLast()) : unit
        return value.lowercased().filter { !$0.isWhitespace }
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
            return (
                rawLabel,
                mapping.appleHealthCategory,
                true
            )
        }

        // A known metric can appear inside prose or after another measurement on
        // the same line. Only linking words may follow its name before the value.
        let aliases = catalog.mappings.flatMap { mapping in
            mapping.matchingNames.map { ($0, mapping) }
        }.sorted { $0.0.count > $1.0.count }
        for (alias, mapping) in aliases {
            let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: alias)
                + #"(?:[ \t]+(?:was|is|measured|at|of))*$"#
            if let range = rawLabel.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
               ["", "her", "his", "their", "the patient's", "patient's", "and", "measured"]
                .contains(rawLabel[..<range.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()) {
                return (mapping.promptNames[0], mapping.appleHealthCategory, true)
            }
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
    private static let parenthesizedUnitPattern = #"\([ \t]*"# + unitPattern + #"[ \t]*\)"#
    private static let candidatePattern = #"(?<![A-Za-z0-9_])("#
        + semanticLabelPattern + "|" + textLabelPattern
        + #")[ \t]*("# + parenthesizedUnitPattern + #")?[ \t]*[:=]?[ \t]+("#
        + valuePattern + #")[ \t]*("# + parenthesizedUnitPattern + "|" + unitPattern + #")?"#
}

enum ObservationReconciler {
    static func reconcile(
        candidates: [ObservationCandidate],
        classifications: [ObservationClassification]
    ) -> ObservationReconciliation {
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

            return ExtractedObservation(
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

        return ObservationReconciliation(
            observations: observations,
            diagnostics: ExtractionDiagnostics(
                modelCallCount: 1,
                candidateCount: uniqueCandidates.count,
                modelClassifiedCount: modelClassifiedCount,
                deterministicFallbackCount: uniqueCandidates.count - modelClassifiedCount
            )
        )
    }

    private static func acceptedClassification(
        _ classifications: [ObservationClassification]?,
        for candidate: ObservationCandidate
    ) -> ObservationClassification? {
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
        to candidate: ObservationCandidate
    ) -> Bool {
        if candidate.rawLabel.compare(modelName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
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
        _ candidates: [ObservationCandidate]
    ) -> [ObservationCandidate] {
        var seen = Set<String>()
        return candidates.filter { candidate in
            return seen.insert(candidate.id).inserted
        }
    }

    private static let allowedCategories = Set([
        "bodyMeasurement", "vital", "activity", "nutrition", "lab", "other"
    ])
}

struct ObservationCandidatePipelineOutput<Metadata> {
    let metadata: Metadata
    let reconciliation: ObservationReconciliation
}

enum ObservationCandidatePipeline {
    static func run<Metadata>(
        documentText: String,
        request: ([ObservationCandidate]) async throws -> (
            metadata: Metadata,
            classifications: [ObservationClassification]
        )
    ) async throws -> ObservationCandidatePipelineOutput<Metadata> {
        let candidates = try ObservationCandidateExtractor.extract(from: documentText)
        return try await run(candidates: candidates, request: request)
    }

    static func run<Metadata>(
        candidates: [ObservationCandidate],
        request: ([ObservationCandidate]) async throws -> (
            metadata: Metadata,
            classifications: [ObservationClassification]
        )
    ) async throws -> ObservationCandidatePipelineOutput<Metadata> {
        let response = try await request(candidates)
        return ObservationCandidatePipelineOutput(
            metadata: response.metadata,
            reconciliation: ObservationReconciler.reconcile(
                candidates: candidates,
                classifications: response.classifications
            )
        )
    }
}

enum ObservationCandidateError: LocalizedError, Equatable {
    case tooManyCandidates(Int)

    var errorDescription: String? {
        switch self {
        case .tooManyCandidates(let maximum):
            return "The document contains more than \(maximum) observation candidates, so document processing was stopped."
        }
    }
}
