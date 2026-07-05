import Foundation

final class DocumentTokenizer {
    private var replacements: [String: String] = [:]
    private var nextIndex = 1

    func tokenize(_ text: String) -> String {
        replacements.removeAll(keepingCapacity: true)
        nextIndex = 1

        let nameTokenized = tokenizeNames(in: text)

        return replaceMatches(
            in: nameTokenized,
            pattern: Self.numberPattern,
            transform: { [weak self] match in
                guard let self else {
                    return match
                }

                return self.token(for: match)
            }
        )
    }

    func detokenize(_ text: String) -> String {
        var detokenized = text

        for (token, value) in replacements.sorted(by: { $0.key.count > $1.key.count }) {
            detokenized = detokenized.replacingOccurrences(of: token, with: value)
        }

        return detokenized
    }

    var tokenMap: [String: String] {
        replacements
    }

    private func tokenizeNames(in text: String) -> String {
        let labeled = replaceCaptureGroup(
            in: text,
            pattern: Self.labeledNamePattern,
            group: 2,
            transform: { [weak self] match in
                guard let self else {
                    return match
                }

                return self.token(for: match)
            }
        )

        return replaceMatches(
            in: labeled,
            pattern: Self.honorificNamePattern,
            transform: { [weak self] match in
                guard let self else {
                    return match
                }

                return self.token(for: match)
            }
        )
    }

    private func token(for value: String) -> String {
        let token = "TOKEN\(nextIndex)"
        nextIndex += 1
        replacements[token] = value
        return token
    }

    private func replaceMatches(
        in text: String,
        pattern: String,
        transform: (String) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }

        let nsText = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        )

        let replacements = matches.compactMap { match -> (Range<String.Index>, String)? in
            guard let range = Range(match.range, in: text) else {
                return nil
            }

            return (range, transform(String(text[range])))
        }

        var output = text
        for (range, replacement) in replacements.reversed() {
            guard let outputRange = Range(NSRange(range, in: text), in: output) else {
                continue
            }

            output.replaceSubrange(outputRange, with: replacement)
        }

        return output
    }

    private func replaceCaptureGroup(
        in text: String,
        pattern: String,
        group: Int,
        transform: (String) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }

        let nsText = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        )

        let replacements = matches.compactMap { match -> (Range<String.Index>, String)? in
            let targetRange = match.range(at: group)
            guard targetRange.location != NSNotFound,
                  let range = Range(targetRange, in: text) else {
                return nil
            }

            return (range, transform(String(text[range])))
        }

        var output = text
        for (range, replacement) in replacements.reversed() {
            guard let outputRange = Range(NSRange(range, in: text), in: output) else {
                continue
            }

            output.replaceSubrange(outputRange, with: replacement)
        }

        return output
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
    private static let numberPattern = #"(?<![A-Za-z])[-+]?(?:\d+(?:[.,]\d+)?|[.,]\d+)(?![A-Za-z])"#
}
