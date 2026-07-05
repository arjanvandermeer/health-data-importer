import Foundation

final class DocumentTokenizer {
    private static let maxTokenCount = 9_999

    private var replacements: [String: String] = [:]
    private var nextIndex = 1

    func tokenize(_ text: String) throws -> String {
        replacements.removeAll(keepingCapacity: true)
        nextIndex = 1
        return try tokenizeAdditionalText(text)
    }

    func tokenizeFileName(_ value: String) -> String {
        let token = "TOKEN_FILENAME"
        replacements[token] = value
        return token
    }

    func tokenizeAdditionalText(_ text: String) throws -> String {
        let nameRanges = collectCaptureGroupRanges(in: text, pattern: Self.labeledNamePattern, group: 2)
            + collectMatchRanges(in: text, pattern: Self.honorificNamePattern)
        let selectedNameRanges = nonOverlappingRanges(from: nameRanges)
        let numberRanges = collectMatchRanges(in: text, pattern: Self.numberPattern)
            .filter { numberRange in
                !selectedNameRanges.contains { $0.overlaps(numberRange) }
            }
        let tokenRanges = nonOverlappingRanges(from: selectedNameRanges + numberRanges)
            .sorted { $0.lowerBound < $1.lowerBound }

        var replacementsToApply: [(Range<String.Index>, String)] = []
        replacementsToApply.reserveCapacity(tokenRanges.count)

        for range in tokenRanges {
            replacementsToApply.append((range, try token(for: String(text[range]))))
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

    func detokenize(_ text: String) -> String {
        var detokenized = text

        for (token, value) in replacements.sorted(by: { $0.key.count > $1.key.count }) {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: token) + #"(?!\d)"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                continue
            }

            detokenized = regex.stringByReplacingMatches(
                in: detokenized,
                range: NSRange(location: 0, length: (detokenized as NSString).length),
                withTemplate: value
            )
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

    var tokenMap: [String: String] {
        replacements
    }

    private func token(for value: String) throws -> String {
        guard nextIndex <= Self.maxTokenCount else {
            throw DocumentTokenizerError.tokenLimitExceeded(maximum: Self.maxTokenCount)
        }

        let token = String(format: "TOKEN_%04d", nextIndex)
        nextIndex += 1
        replacements[token] = value
        return token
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

    private static let nameWord = #"[A-Z][A-Za-z'’-]+"#
    private static let horizontalSpace = #"[ \t]+"#
    private static let likelyName = #"(?:(?:Dr|Mr|Mrs|Ms|Miss|Prof)\.?"#
        + horizontalSpace
        + #")?"#
        + nameWord
        + #"(?:"#
        + horizontalSpace
        + nameWord
        + #"){1,3}(?![A-Za-z])"#
    private static let labeledNamePattern = #"\b(?i:(patient(?:[ \t]+name)?|name|doctor|clinician|provider|physician|consultant|practitioner))[ \t]*:[ \t]*("#
        + likelyName
        + #")"#
    private static let honorificNamePattern = #"(?<![A-Za-z])(?:Dr|Mr|Mrs|Ms|Miss|Prof)\.?"#
        + horizontalSpace
        + nameWord
        + #"(?:"#
        + horizontalSpace
        + nameWord
        + #"){0,3}(?![A-Za-z])"#
    private static let numberPattern = #"(?<![A-Za-z0-9])[-+]?(?:\d+(?:[.,]\d+)?|[.,]\d+)(?![A-Za-z])"#
}

enum DocumentTokenizerError: LocalizedError {
    case tokenLimitExceeded(maximum: Int)

    var errorDescription: String? {
        switch self {
        case .tokenLimitExceeded(let maximum):
            return "Document tokenization exceeded TOKEN_\(String(format: "%04d", maximum)). The document contains too many names or numeric values to send safely."
        }
    }
}
