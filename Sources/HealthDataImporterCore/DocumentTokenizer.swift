import Foundation

enum DocumentRedactionKind: String, CaseIterable, Hashable, Sendable {
    case filename
    case email
    case url
    case phone
    case numeric
    case numberWord
    case name
    case identifier
    case address
}

struct DocumentRedactionAuditEntry: Hashable, Sendable {
    let kind: DocumentRedactionKind
    let token: String
    let utf16Location: Int
    let utf16Length: Int
}

struct DocumentRedactionAuditReport: Sendable {
    let entries: [DocumentRedactionAuditEntry]
    let countsByKind: [DocumentRedactionKind: Int]

    init(entries: [DocumentRedactionAuditEntry]) {
        self.entries = entries
        self.countsByKind = entries.reduce(into: [:]) { counts, entry in
            counts[entry.kind, default: 0] += 1
        }
    }
}

struct TokenizedTextResult: Sendable {
    let redactedText: String
    let audit: DocumentRedactionAuditReport
}

struct TokenizedDocumentResult: Sendable {
    let tokenizedFileName: String
    let tokenizedText: String
    let audit: DocumentRedactionAuditReport
}

final class DocumentTokenizer: DocumentDetokenizing {
    private static let defaultMaxTokenCount = 26 * 26 * 26 * 26

    private let maxTokenCount: Int
    private let digitBearingTermRegistry: DigitBearingTermRegistry
    private var replacements: [String: String] = [:]
    private var nextIndex = 0
    private var reservedTokenCounts: [String: Int] = [:]
    private var auditEntries: [DocumentRedactionAuditEntry] = []

    init(maxTokenCount: Int = DocumentTokenizer.defaultMaxTokenCount) throws {
        self.maxTokenCount = min(maxTokenCount, Self.defaultMaxTokenCount)
        self.digitBearingTermRegistry = try .loadBundled()
    }

    init(
        maxTokenCount: Int = DocumentTokenizer.defaultMaxTokenCount,
        digitBearingTermRegistry: DigitBearingTermRegistry
    ) {
        self.maxTokenCount = min(maxTokenCount, Self.defaultMaxTokenCount)
        self.digitBearingTermRegistry = digitBearingTermRegistry
    }

    func tokenize(_ text: String) throws -> String {
        try tokenizeWithAudit(text).redactedText
    }

    func tokenizeWithAudit(_ text: String) throws -> TokenizedTextResult {
        reset()
        do {
            try validateNoExistingTokens(in: text)
            let redactedText = try tokenizeValidatedText(text)
            return TokenizedTextResult(redactedText: redactedText, audit: auditReport)
        } catch {
            reset()
            throw error
        }
    }

    func tokenizeDocument(fileName: String, text: String) throws -> TokenizedDocumentResult {
        reset()
        do {
            try validateNoExistingTokens(in: fileName)
            try validateNoExistingTokens(in: text)

            let tokenizedFileName = reservedToken(for: fileName, prefix: "TOKEN_FILENAME")
            appendAuditEntry(
                kind: .filename,
                token: tokenizedFileName,
                utf16Location: 0,
                utf16Length: fileName.utf16.count
            )
            let tokenizedText = try tokenizeValidatedText(text)
            return TokenizedDocumentResult(
                tokenizedFileName: tokenizedFileName,
                tokenizedText: tokenizedText,
                audit: auditReport
            )
        } catch {
            reset()
            throw error
        }
    }

    private func reset() {
        replacements.removeAll(keepingCapacity: true)
        reservedTokenCounts.removeAll(keepingCapacity: true)
        auditEntries.removeAll(keepingCapacity: true)
        nextIndex = 0
    }

    func tokenizeFileName(_ value: String) throws -> String {
        try validateNoExistingTokens(in: value)
        let token = reservedToken(for: value, prefix: "TOKEN_FILENAME")
        appendAuditEntry(kind: .filename, token: token, utf16Location: 0, utf16Length: value.utf16.count)
        return token
    }

    func tokenizeAdditionalText(_ text: String) throws -> String {
        try validateNoExistingTokens(in: text)
        return try tokenizeValidatedText(text)
    }

    private func tokenizeValidatedText(_ text: String) throws -> String {
        let sensitiveRanges = collectSensitiveRanges(in: text)
        let numericCompoundRanges = collectMatchRanges(in: text, pattern: Self.numericCompoundPattern)
        let digitBearingTermRanges = collectDigitBearingTermRanges(in: text)
        let nameRanges = collectCaptureGroupRanges(in: text, pattern: Self.labeledNamePattern, group: 2)
            + collectMatchRanges(in: text, pattern: Self.honorificNamePattern)
        let selectedSensitiveRanges = nonOverlappingRanges(from: sensitiveRanges.map(\.range))
        let selectedNumericCompoundRanges = nonOverlappingRanges(from: numericCompoundRanges)
            .filter { compoundRange in
                !selectedSensitiveRanges.contains { $0.overlaps(compoundRange) }
            }
        let selectedDigitBearingTermRanges = nonOverlappingRanges(from: digitBearingTermRanges)
            .filter { termRange in
                !selectedSensitiveRanges.contains { $0.overlaps(termRange) }
                    && !selectedNumericCompoundRanges.contains { $0.overlaps(termRange) }
            }
        let selectedNameRanges = nonOverlappingRanges(from: nameRanges)
            .filter { nameRange in
                !selectedSensitiveRanges.contains { $0.overlaps(nameRange) }
                    && !selectedNumericCompoundRanges.contains { $0.overlaps(nameRange) }
                    && !selectedDigitBearingTermRanges.contains { $0.overlaps(nameRange) }
            }
        let numberRanges = (
            collectMatchRanges(in: text, pattern: Self.numberPattern)
                + collectMatchRanges(in: text, pattern: Self.superscriptNumberPattern)
        )
            .filter { numberRange in
                !selectedSensitiveRanges.contains { $0.overlaps(numberRange) }
                    && !selectedNumericCompoundRanges.contains { $0.overlaps(numberRange) }
                    && !selectedDigitBearingTermRanges.contains { $0.overlaps(numberRange) }
                    && !selectedNameRanges.contains { $0.overlaps(numberRange) }
            }
        let numberWordRanges = collectNumberWordRanges(in: text)
            .filter { numberWordRange in
                !selectedSensitiveRanges.contains { $0.overlaps(numberWordRange) }
                    && !selectedNumericCompoundRanges.contains { $0.overlaps(numberWordRange) }
                    && !selectedDigitBearingTermRanges.contains { $0.overlaps(numberWordRange) }
                    && !selectedNameRanges.contains { $0.overlaps(numberWordRange) }
                    && !numberRanges.contains { $0.overlaps(numberWordRange) }
            }
        let phoneRanges = collectMatchRanges(in: text, pattern: Self.phonePattern)
        let tokenRanges = nonOverlappingRanges(
            from: selectedSensitiveRanges
                + selectedNumericCompoundRanges
                + selectedDigitBearingTermRanges
                + selectedNameRanges
                + numberRanges
                + numberWordRanges
        )
            .sorted { $0.lowerBound < $1.lowerBound }

        let plannedRedactions = tokenRanges.map { range -> PlannedRedaction in
            if let sensitiveRange = sensitiveRanges.first(where: { $0.range == range }) {
                return PlannedRedaction(
                    range: range,
                    kind: sensitiveRange.kind,
                    reservedTokenPrefix: sensitiveRange.tokenPrefix
                )
            }
            if selectedDigitBearingTermRanges.contains(range) {
                let entry = digitBearingTermRegistry.entry(matching: String(text[range]))
                return PlannedRedaction(
                    range: range,
                    kind: .identifier,
                    reservedTokenPrefix: entry?.token
                )
            }
            if selectedNumericCompoundRanges.contains(range) || numberRanges.contains(range) {
                let kind: DocumentRedactionKind = phoneRanges.contains { $0.contains(range) } ? .phone : .numeric
                return PlannedRedaction(range: range, kind: kind, reservedTokenPrefix: nil)
            }
            if selectedNameRanges.contains(range) {
                return PlannedRedaction(range: range, kind: .name, reservedTokenPrefix: nil)
            }
            return PlannedRedaction(range: range, kind: .numberWord, reservedTokenPrefix: nil)
        }

        var replacementsToApply: [(Range<String.Index>, String)] = []
        replacementsToApply.reserveCapacity(plannedRedactions.count)

        for redaction in plannedRedactions {
            let sourceValue = String(text[redaction.range])
            let tokenValue = if let prefix = redaction.reservedTokenPrefix {
                reservedToken(for: sourceValue, prefix: prefix)
            } else {
                try token(for: sourceValue)
            }

            let sourceRange = NSRange(redaction.range, in: text)
            appendAuditEntry(
                kind: redaction.kind,
                token: tokenValue,
                utf16Location: sourceRange.location,
                utf16Length: sourceRange.length
            )
            replacementsToApply.append((redaction.range, tokenValue))
        }

        var output = text
        for (range, replacement) in replacementsToApply.reversed() {
            guard let outputRange = Range(NSRange(range, in: text), in: output) else {
                continue
            }

            output.replaceSubrange(outputRange, with: replacement)
        }

        return output
    }

    var detokenizer: DocumentDetokenizer { DocumentDetokenizer(replacements: replacements) }

    func detokenize(_ text: String) -> String { detokenizer.detokenize(text) }
    func detokenizeJSONValue(_ value: Any) -> Any { detokenizer.detokenizeJSONValue(value) }

    var tokenMap: [String: String] {
        replacements
    }

    var auditReport: DocumentRedactionAuditReport {
        DocumentRedactionAuditReport(entries: auditEntries)
    }

    private func appendAuditEntry(
        kind: DocumentRedactionKind,
        token: String,
        utf16Location: Int,
        utf16Length: Int
    ) {
        auditEntries.append(
            DocumentRedactionAuditEntry(
                kind: kind,
                token: token,
                utf16Location: utf16Location,
                utf16Length: utf16Length
            )
        )
    }

    private func token(for value: String) throws -> String {
        guard nextIndex < maxTokenCount else {
            throw DocumentTokenizerError.tokenLimitExceeded(maximumToken: Self.tokenName(for: maxTokenCount - 1))
        }

        let token = Self.tokenName(for: nextIndex)
        nextIndex += 1
        replacements[token] = value
        return token
    }

    private func reservedToken(for value: String, prefix: String) -> String {
        let count = reservedTokenCounts[prefix, default: 0]
        reservedTokenCounts[prefix] = count + 1
        let token = count == 0 ? prefix : "\(prefix)_\(Self.tokenLetters(for: count - 1))"
        replacements[token] = value
        return token
    }

    private static func tokenName(for index: Int) -> String {
        "TOKEN_" + tokenLetters(for: index)
    }

    private static func tokenLetters(for index: Int) -> String {
        var value = max(0, min(index, defaultMaxTokenCount - 1))
        var letters = Array(repeating: Character("A"), count: 4)

        for offset in stride(from: 3, through: 0, by: -1) {
            let scalar = UnicodeScalar(65 + (value % 26))!
            letters[offset] = Character(scalar)
            value /= 26
        }

        return String(letters)
    }

    private func collectSensitiveRanges(in text: String) -> [SensitiveRange] {
        collectMatchRanges(in: text, pattern: Self.emailPattern).map {
            SensitiveRange(range: $0, kind: .email, tokenPrefix: "TOKEN_EMAIL_ADDRESS")
        } + collectMatchRanges(in: text, pattern: Self.urlPattern).map {
            SensitiveRange(range: $0, kind: .url, tokenPrefix: "TOKEN_URL")
        }
    }

    private func validateNoExistingTokens(in text: String) throws {
        guard let token = existingToken(in: text) else {
            return
        }

        throw DocumentTokenizerError.sourceContainsReservedToken(token)
    }

    private func existingToken(in text: String) -> String? {
        if let token = digitBearingTermRegistry.existingSemanticToken(in: text) {
            return token
        }
        guard let regex = try? NSRegularExpression(pattern: Self.existingTokenPattern) else {
            return nil
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, range: range) else {
            return nil
        }

        return nsText.substring(with: match.range)
    }

    private func collectNumberWordRanges(in text: String) -> [Range<String.Index>] {
        collectMatchRanges(in: text, pattern: Self.numberWordPattern)
            + collectConcatenatedNumberWordRanges(in: text)
    }

    private func collectDigitBearingTermRanges(in text: String) -> [Range<String.Index>] {
        collectMatchRanges(in: text, pattern: Self.digitBearingTermPattern).compactMap { range in
            let value = String(text[range])
            if digitBearingTermRegistry.entry(matching: value) != nil {
                return range
            }

            if let unitAlias = digitBearingTermRegistry.trailingUnitAlias(in: value) {
                let lowerBound = text.index(range.upperBound, offsetBy: -unitAlias.count)
                return lowerBound..<range.upperBound
            }

            guard range.lowerBound > text.startIndex else {
                return range
            }
            let precedingCharacter = text[text.index(before: range.lowerBound)]
            return precedingCharacter == "." || precedingCharacter == "," ? nil : range
        }
    }

    private func collectConcatenatedNumberWordRanges(in text: String) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: Self.letterRunPattern) else {
            return []
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var ranges: [Range<String.Index>] = []

        for match in matches {
            guard let runRange = Range(match.range, in: text) else {
                continue
            }

            let word = String(text[runRange]).lowercased()
            guard let segments = Self.numberWordSegments(in: word), segments.count > 1 else {
                continue
            }

            var cursor = runRange.lowerBound
            for segment in segments {
                let end = text.index(cursor, offsetBy: segment.count)
                ranges.append(cursor..<end)
                cursor = end
            }
        }

        return ranges
    }

    private static func numberWordSegments(in word: String) -> [String]? {
        guard !numberWords.contains(word) else {
            return nil
        }

        var memo: [String: [String]?] = [:]

        func parse(_ remainder: String) -> [String]? {
            if remainder.isEmpty {
                return []
            }

            if let cached = memo[remainder] {
                return cached
            }

            for numberWord in numberWordsByLength {
                guard remainder.hasPrefix(numberWord),
                      let tail = parse(String(remainder.dropFirst(numberWord.count))) else {
                    continue
                }

                let result = [numberWord] + tail
                memo[remainder] = result
                return result
            }

            memo[remainder] = nil
            return nil
        }

        return parse(word)
    }

    private func collectMatchRanges(
        in text: String,
        pattern: String
    ) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let nsText = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        )

        return matches.compactMap { Range($0.range, in: text) }
    }

    private func collectCaptureGroupRanges(
        in text: String,
        pattern: String,
        group: Int
    ) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let nsText = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        )

        return matches.compactMap { match -> Range<String.Index>? in
            let targetRange = match.range(at: group)
            guard targetRange.location != NSNotFound,
                  let range = Range(targetRange, in: text) else {
                return nil
            }

            return range
        }
    }

    private func nonOverlappingRanges(from ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        let sortedRanges = ranges.sorted {
            if $0.lowerBound == $1.lowerBound {
                return $0.upperBound > $1.upperBound
            }

            return $0.lowerBound < $1.lowerBound
        }
        var selected: [Range<String.Index>] = []

        for range in sortedRanges {
            guard !selected.contains(where: { $0.overlaps(range) }) else {
                continue
            }

            selected.append(range)
        }

        return selected
    }

    private static let nameWord = #"\p{Lu}[\p{L}\p{M}'’-]+"#
    private static let horizontalSpace = #"[ \t]+"#
    private static let likelyName = #"(?:(?:Dr|Mr|Mrs|Ms|Miss|Prof)\.?"#
        + horizontalSpace
        + #")?"#
        + nameWord
        + #"(?:"#
        + horizontalSpace
        + nameWord
        + #"){1,3}(?!\p{L})"#
    private static let labeledNamePattern = #"\b(?i:(patient(?:[ \t]+name)?|name|doctor|clinician|provider|physician|consultant|practitioner))[ \t]*:[ \t]*("#
        + likelyName
        + #")"#
    private static let honorificNamePattern = #"(?<!\p{L})(?:Dr|Mr|Mrs|Ms|Miss|Prof)\.?"#
        + horizontalSpace
        + nameWord
        + #"(?:"#
        + horizontalSpace
        + nameWord
        + #"){0,3}(?!\p{L})"#
    private static let emailPattern = #"(?i)(?<![A-Za-z0-9._%+\-])[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}(?![A-Za-z0-9._%+\-])"#
    private static let urlPattern = #"(?i)\bhttps?://[^\s<>"']+"#
    private static let numericCompoundPattern = #"(?i)(?<![A-Z])[A-Zµμ](?=[^\s]*\d)(?=[^\s]*[/^])[A-Z0-9µμ%./^+\-]+(?![A-Z0-9µμ%./^+\-])"#
    private static let digitBearingTermPattern = #"(?i)(?<![\p{L}\p{Nd}])(?=[\p{L}\p{Nd}]*\p{L})(?=[\p{L}\p{Nd}]*\p{Nd})[\p{L}\p{Nd}]+(?![\p{L}\p{Nd}])"#
    private static let numberPattern = #"(?:(?<![A-Za-z0-9])[-+](?:\d+[.,]\d+|[.,]\d+|\d+)|(?:\d+[.,]\d+|[.,]\d+|\d+))"#
    private static let superscriptNumberPattern = #"[⁰¹²³⁴⁵⁶⁷⁸⁹]+"#
    private static let phonePattern = #"(?<![\p{L}\p{Nd}])\+?\p{Nd}(?:[\p{Nd} ()-]{5,}\p{Nd})(?![\p{L}\p{Nd}])"#
    private static let numberWords = Set([
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million"
    ])
    private static let numberWordsByLength = numberWords.sorted { $0.count > $1.count }
    private static let numberWordPattern = #"(?i)(?<![A-Za-z])(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million)(?![A-Za-z])"#
    private static let letterRunPattern = #"(?i)(?<![A-Za-z])[A-Za-z]{6,}(?![A-Za-z])"#
    private static let existingTokenPattern = #"\bTOKEN_(?:[A-Z]{4}|FILENAME|EMAIL_ADDRESS(?:_[A-Z]{4})?|URL(?:_[A-Z]{4})?)(?![A-Za-z0-9_])"#
}

private struct SensitiveRange {
    let range: Range<String.Index>
    let kind: DocumentRedactionKind
    let tokenPrefix: String
}

private struct PlannedRedaction {
    let range: Range<String.Index>
    let kind: DocumentRedactionKind
    let reservedTokenPrefix: String?
}

private extension Range where Bound == String.Index {
    func contains(_ other: Range<String.Index>) -> Bool {
        lowerBound <= other.lowerBound && upperBound >= other.upperBound
    }
}

enum DocumentTokenizerError: LocalizedError {
    case tokenLimitExceeded(maximumToken: String)
    case sourceContainsReservedToken(String)

    var errorDescription: String? {
        switch self {
        case .tokenLimitExceeded(let maximumToken):
            return "Document tokenization exceeded \(maximumToken). The document contains too many names or numeric values to send safely."
        case .sourceContainsReservedToken(let token):
            return "Document already contains reserved token text '\(token)'. Rename or edit the source before sending so tokenization cannot collide with document content."
        }
    }
}

protocol DocumentDetokenizing {
    func detokenize(_ text: String) -> String
    func detokenizeJSONValue(_ value: Any) -> Any
}

struct DocumentDetokenizer: DocumentDetokenizing, Sendable {
    let replacements: [String: String]

    func detokenize(_ text: String) -> String {
        var detokenized = text

        for (token, value) in replacements.sorted(by: { $0.key.count > $1.key.count }) {
            detokenized = detokenized.replacingOccurrences(of: token, with: value)
        }

        return detokenized
    }

    func detokenizeJSONValue(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            Dictionary(uniqueKeysWithValues: dictionary.map { key, value in
                (key, detokenizeJSONValue(value))
            })
        case let array as [Any]:
            array.map(detokenizeJSONValue)
        case let string as String:
            detokenize(string)
        default:
            value
        }
    }

}
