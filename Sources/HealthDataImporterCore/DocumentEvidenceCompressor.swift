import Foundation

enum DocumentCompressionReason: String, Sendable {
    case withinCharacterLimit
    case characterLimitExceeded
}

enum DocumentEvidenceKind: String, CaseIterable, Hashable, Sendable {
    case patientIdentity
    case clinician
    case date
    case observation
    case table
    case heading
    case pageMarker
    case context
}

struct DocumentSourceSpan: Equatable, Sendable {
    let sectionID: String
    let pageNumber: Int?
    let pageLabel: String?
    let characterOffset: Int
    let characterLength: Int
    let kinds: [DocumentEvidenceKind]
}

struct DocumentCompressionMetadata: Equatable, Sendable {
    let originalCharacterCount: Int
    let retainedSections: [DocumentSourceSpan]
    let omittedSections: [DocumentSourceSpan]
    let retainedPages: [Int]
    let omittedPages: [Int]
    let reason: DocumentCompressionReason

    var wasCompressed: Bool {
        reason == .characterLimitExceeded
    }

    var promptSummary: String {
        guard wasCompressed else {
            return """
            strategy: none
            reason: \(reason.rawValue)
            evidenceStructure: originalDocument
            omittedSections: none
            omittedPages: none
            """
        }

        let retainedPageLabels = pageLabels(for: retainedPages)
        let omittedPageLabels = pageLabels(for: omittedPages)
        return """
        strategy: deterministicEvidenceAwareCompression
        reason: \(reason.rawValue)
        evidenceStructure: EVIDENCE_SECTION records containing exact source spans
        retainedSections: listed in DOCUMENT TEXT
        retainedPages: \(retainedPageLabels.isEmpty ? "unpaged" : retainedPageLabels.joined(separator: ", "))
        omittedSections: \(omittedSections.isEmpty ? "none" : "present")
        omittedPages: \(omittedPageLabels.isEmpty ? "none" : omittedPageLabels.joined(separator: ", "))
        sourceSpanPolicy: SOURCE labels map to exact in-memory source offsets
        """
    }

    static func uncompressed(originalCharacterCount: Int, visibleCharacterCount: Int) -> Self {
        let section = DocumentSourceSpan(
            sectionID: "EVIDENCE_AAAA",
            pageNumber: nil,
            pageLabel: nil,
            characterOffset: 0,
            characterLength: visibleCharacterCount,
            kinds: [.context]
        )
        return Self(
            originalCharacterCount: originalCharacterCount,
            retainedSections: visibleCharacterCount == 0 ? [] : [section],
            omittedSections: [],
            retainedPages: [],
            omittedPages: [],
            reason: .withinCharacterLimit
        )
    }

    private func pageLabels(for pages: [Int]) -> [String] {
        var labelsByPage: [Int: String] = [:]
        for span in retainedSections + omittedSections {
            if let page = span.pageNumber, let label = span.pageLabel {
                labelsByPage[page] = label
            }
        }
        return pages.compactMap { labelsByPage[$0] }
    }
}

struct CompressedDocumentEvidence: Sendable {
    let text: String
    let metadata: DocumentCompressionMetadata
}

struct DocumentEvidenceCompressor: Sendable {
    static let defaultCharacterLimit = 90_000

    private static let header = "[COMPRESSED_DOCUMENT_EVIDENCE reason=characterLimitExceeded]"
    private static let footer = "[END_COMPRESSED_DOCUMENT_EVIDENCE]"

    let maxCharacters: Int

    init(maxCharacters: Int = defaultCharacterLimit) {
        precondition(maxCharacters >= 512, "Document evidence limit must leave room for structured evidence.")
        self.maxCharacters = maxCharacters
    }

    func compress(_ sourceText: String) -> CompressedDocumentEvidence {
        let sections = makeSections(from: sourceText)
        guard sourceText.count > maxCharacters else {
            return CompressedDocumentEvidence(
                text: sourceText,
                metadata: makeMetadata(
                    allSections: sections,
                    retainedSectionIndexes: Set(sections.indices),
                    originalCharacterCount: sourceText.count,
                    reason: .withinCharacterLimit
                )
            )
        }

        let retainedIndexes = selectSections(from: sections)
        let retained = retainedIndexes.sorted().map { sections[$0] }
        let rendered = render(retained)
        precondition(rendered.count <= maxCharacters)

        return CompressedDocumentEvidence(
            text: rendered,
            metadata: makeMetadata(
                allSections: sections,
                retainedSectionIndexes: retainedIndexes,
                originalCharacterCount: sourceText.count,
                reason: .characterLimitExceeded
            )
        )
    }

    private func makeSections(from text: String) -> [EvidenceSection] {
        let targetSectionCharacters = max(96, min(4_000, maxCharacters / 8))
        let lines = text.components(separatedBy: "\n")
        var sections: [EvidenceSection] = []
        var currentLines: [SourceLine] = []
        var currentCharacters = 0
        var sourceOffset = 0
        var pageNumber: Int?
        var pageLabels: [Int: String] = [:]

        func pageLabel(for page: Int?) -> String? {
            guard let page else { return nil }
            if let existing = pageLabels[page] { return existing }
            let label = symbolicID(prefix: "PAGE", index: pageLabels.count)
            pageLabels[page] = label
            return label
        }

        func appendCurrentSection() {
            guard let first = currentLines.first, let last = currentLines.last else { return }
            let endOffset = last.characterOffset + last.text.count
            let contentStart = text.index(text.startIndex, offsetBy: first.characterOffset)
            let contentEnd = text.index(text.startIndex, offsetBy: endOffset)
            appendChunks(
                String(text[contentStart..<contentEnd]),
                sourceOffset: first.characterOffset,
                pageNumber: first.pageNumber,
                pageLabel: first.pageLabel,
                targetCharacters: targetSectionCharacters,
                to: &sections
            )
            currentLines.removeAll(keepingCapacity: true)
            currentCharacters = 0
        }

        for line in lines {
            if let detectedPage = Self.detectedPageNumber(in: line) {
                appendCurrentSection()
                pageNumber = detectedPage
                let marker = SourceLine(
                    text: line,
                    characterOffset: sourceOffset,
                    pageNumber: detectedPage,
                    pageLabel: pageLabel(for: detectedPage)
                )
                currentLines = [marker]
                currentCharacters = line.count
                appendCurrentSection()
            } else if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appendCurrentSection()
            } else {
                let lineKinds = Self.evidenceKinds(in: line)
                let isEvidenceBoundary = !lineKinds.isDisjoint(with: Self.boundaryKinds)
                if !currentLines.isEmpty,
                   isEvidenceBoundary || currentCharacters + line.count + 1 > targetSectionCharacters {
                    appendCurrentSection()
                }

                currentLines.append(SourceLine(
                    text: line,
                    characterOffset: sourceOffset,
                    pageNumber: pageNumber,
                    pageLabel: pageLabel(for: pageNumber)
                ))
                currentCharacters += line.count + (currentLines.count > 1 ? 1 : 0)

                if isEvidenceBoundary {
                    appendCurrentSection()
                }
            }
            sourceOffset += line.count + 1
        }
        appendCurrentSection()

        return sections.enumerated().map { index, section in
            section.withIdentifiers(
                sectionID: symbolicID(prefix: "EVIDENCE", index: index),
                sourceSpanID: symbolicID(prefix: "SOURCE", index: index)
            )
        }
    }

    private func appendChunks(
        _ content: String,
        sourceOffset: Int,
        pageNumber: Int?,
        pageLabel: String?,
        targetCharacters: Int,
        to sections: inout [EvidenceSection]
    ) {
        var remaining = content[...]
        var chunkOffset = sourceOffset

        while !remaining.isEmpty {
            let end = remaining.index(remaining.startIndex, offsetBy: min(targetCharacters, remaining.count))
            let chunk = String(remaining[..<end])
            sections.append(EvidenceSection(
                sectionID: "",
                sourceSpanID: "",
                content: chunk,
                sourceOffset: chunkOffset,
                pageNumber: pageNumber,
                pageLabel: pageLabel,
                kinds: Self.orderedKinds(in: chunk)
            ))
            chunkOffset += chunk.count
            remaining = remaining[end...]
        }
    }

    private func selectSections(from sections: [EvidenceSection]) -> Set<Int> {
        let pageImportance = Dictionary(grouping: sections.indices.compactMap { index -> (Int, Int)? in
            guard let page = sections[index].pageNumber else { return nil }
            return (page, sections[index].baseScore)
        }, by: \.0).mapValues { values in values.map(\.1).max() ?? 0 }

        func score(_ index: Int) -> Int {
            let section = sections[index]
            let pageBonus = section.pageNumber.flatMap { pageImportance[$0] }.map { $0 >= 90 ? 30 : 0 } ?? 0
            return section.baseScore + pageBonus
        }

        let ranked = sections.indices.sorted {
            let lhs = score($0)
            let rhs = score($1)
            return lhs == rhs ? sections[$0].sourceOffset < sections[$1].sourceOffset : lhs > rhs
        }
        var pageMarkers: [Int: Int] = [:]
        for index in sections.indices {
            if sections[index].kinds.contains(.pageMarker),
               let page = sections[index].pageNumber,
               pageMarkers[page] == nil {
                pageMarkers[page] = index
            }
        }

        var selected = Set<Int>()
        var usedCharacters = Self.header.count + 1 + Self.footer.count

        func trySelect(_ index: Int) {
            var additions: [Int] = []
            if let page = sections[index].pageNumber,
               let marker = pageMarkers[page],
               !selected.contains(marker) {
                additions.append(marker)
            }
            if !selected.contains(index) {
                additions.append(index)
            }
            let additionalCharacters = additions.reduce(0) { $0 + sections[$1].rendered.count + 1 }
            guard usedCharacters + additionalCharacters <= maxCharacters else { return }
            selected.formUnion(additions)
            usedCharacters += additionalCharacters
        }

        for kind in [
            DocumentEvidenceKind.patientIdentity,
            .clinician,
            .date,
            .observation,
            .table,
            .heading,
        ] {
            if let index = ranked.first(where: { sections[$0].kinds.contains(kind) }) {
                trySelect(index)
            }
        }
        for index in ranked {
            trySelect(index)
        }
        return selected
    }

    private func render(_ sections: [EvidenceSection]) -> String {
        ([Self.header] + sections.map(\.rendered) + [Self.footer]).joined(separator: "\n")
    }

    private func makeMetadata(
        allSections: [EvidenceSection],
        retainedSectionIndexes: Set<Int>,
        originalCharacterCount: Int,
        reason: DocumentCompressionReason
    ) -> DocumentCompressionMetadata {
        let retained = allSections.indices.filter(retainedSectionIndexes.contains).map { allSections[$0].span }
        let omitted = allSections.indices.filter { !retainedSectionIndexes.contains($0) }.map { allSections[$0].span }
        let retainedPages = Set(retained.compactMap(\.pageNumber)).sorted()
        let allPages = Set(allSections.compactMap(\.pageNumber))
        return DocumentCompressionMetadata(
            originalCharacterCount: originalCharacterCount,
            retainedSections: retained,
            omittedSections: omitted,
            retainedPages: retainedPages,
            omittedPages: allPages.subtracting(retainedPages).sorted(),
            reason: reason
        )
    }

    private static let boundaryKinds: Set<DocumentEvidenceKind> = [
        .patientIdentity, .clinician, .date, .observation, .table, .heading,
    ]

    private static func orderedKinds(in text: String) -> [DocumentEvidenceKind] {
        let kinds = evidenceKinds(in: text)
        let ordered = DocumentEvidenceKind.allCases.filter(kinds.contains)
        return ordered.isEmpty ? [.context] : ordered
    }

    private static func evidenceKinds(in text: String) -> Set<DocumentEvidenceKind> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if detectedPageNumber(in: trimmed) != nil { return [.pageMarker] }

        let lowercased = trimmed.lowercased()
        var kinds = Set<DocumentEvidenceKind>()
        if matches(#"\b(patient\s+(?:name|id|identifier)|date of birth|dob|age|sex|gender|mrn|medical record|member id)\b"#, in: lowercased) {
            kinds.insert(.patientIdentity)
        }
        if matches(#"\b(clinician|doctor|physician|provider|consultant|gp|nurse|clinic|hospital|practice|facility|organization|phone|address)\b|\bdr[.: ]"#, in: lowercased) {
            kinds.insert(.clinician)
        }

        let containsNumber = matches(#"TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?|[⁰¹²³⁴⁵⁶⁷⁸⁹]"#, in: trimmed)
        let containsDate = matches(
            #"\b(?:19|20)\d{2}[-/.]\d{1,2}[-/.]\d{1,2}\b|\b\d{1,2}[-/.]\d{1,2}[-/.](?:19|20)?\d{2}\b|\b\d{1,2}(?:st|nd|rd|th)?[ /.-]+(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)[ /.-]+(?:19|20)?\d{2}\b|\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)[ /.-]+\d{1,2}(?:st|nd|rd|th)?,?[ /.-]+(?:19|20)\d{2}\b|\b(?:report|specimen|collection|measurement|visit|encounter|document|service) date\b"#,
            in: lowercased
        )
        if containsDate { kinds.insert(.date) }

        let hasObservationCue = matches(
            #"\b(height|weight|body mass|bmi|body fat|waist|blood pressure|systolic|diastolic|heart rate|pulse|temperature|oxygen|spo2|glucose|cholesterol|hba1c|respiratory|steps?|sleep|calories|water|laboratory|result)\b"#,
            in: lowercased
        ) || matches(
            #"\b(?:kg|g|lb|lbs|cm|mm|m|bpm|mmhg|degc|degf|kcal|mg/dl|g/dl|ng/ml|pg/ml|mmol/l|mol/l|umol/l|µmol/l|u/l|iu/l|meq/l|x10\^?[369]/l)\b|%"#,
            in: lowercased
        )
        if containsNumber && hasObservationCue { kinds.insert(.observation) }
        if trimmed.contains("|") || trimmed.contains("\t") || matches(#"^(?:row|table|sheet)\s+\d+\b"#, in: lowercased) {
            kinds.insert(.table)
        }
        if isHeading(trimmed) { kinds.insert(.heading) }
        return kinds
    }

    private static func isHeading(_ text: String) -> Bool {
        guard text.count <= 80, text.split(whereSeparator: \.isWhitespace).count <= 10 else { return false }
        if text.split(whereSeparator: \.isWhitespace).count <= 3,
           matches(#"\b(vitals?|measurements?|results?|patient|clinician|doctor|laboratory|assessment|summary|report|history|medications?)\b"#, in: text.lowercased()) {
            return true
        }
        let letters = text.filter(\.isLetter)
        return !letters.isEmpty && letters == letters.uppercased() && !text.hasSuffix(".")
    }

    private static func detectedPageNumber(in line: String) -> Int? {
        let pattern = #"^(?:Page|Slide|Sheet)\s+(\d+)\b"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = expression.firstMatch(in: line, range: range),
              let numberRange = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return Int(line[numberRange])
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func symbolicID(prefix: String, index: Int) -> String {
        var value = index
        var characters: [Character] = []
        repeat {
            let scalar = UnicodeScalar(65 + value % 26)!
            characters.append(Character(scalar))
            value /= 26
        } while value > 0
        while characters.count < 4 { characters.append("A") }
        return "\(prefix)_\(String(characters.reversed()))"
    }
}

private struct SourceLine {
    let text: String
    let characterOffset: Int
    let pageNumber: Int?
    let pageLabel: String?
}

private struct EvidenceSection {
    let sectionID: String
    let sourceSpanID: String
    let content: String
    let sourceOffset: Int
    let pageNumber: Int?
    let pageLabel: String?
    let kinds: [DocumentEvidenceKind]

    var baseScore: Int {
        kinds.reduce(0) { score, kind in
            let kindScore = switch kind {
            case .observation: 100
            case .date: 95
            case .patientIdentity: 90
            case .clinician: 80
            case .table: 50
            case .heading: 30
            case .pageMarker: 20
            case .context: 10
            }
            return score + kindScore
        }
    }

    var rendered: String {
        let page = pageLabel ?? "unpaged"
        let kindList = kinds.map(\.rawValue).joined(separator: ",")
        return """
        [EVIDENCE_SECTION id=\(sectionID) page=\(page) kinds=\(kindList) sourceSpan=\(sourceSpanID)]
        \(content)
        [/EVIDENCE_SECTION]
        """
    }

    var span: DocumentSourceSpan {
        DocumentSourceSpan(
            sectionID: sectionID,
            pageNumber: pageNumber,
            pageLabel: pageLabel,
            characterOffset: sourceOffset,
            characterLength: content.count,
            kinds: kinds
        )
    }

    func withIdentifiers(sectionID: String, sourceSpanID: String) -> Self {
        Self(
            sectionID: sectionID,
            sourceSpanID: sourceSpanID,
            content: content,
            sourceOffset: sourceOffset,
            pageNumber: pageNumber,
            pageLabel: pageLabel,
            kinds: kinds
        )
    }
}
