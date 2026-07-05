import Foundation

enum JSONResultFormatter {
    static func prettyPrinted(_ rawContent: String) -> String {
        let cleaned = cleanedJSONCandidate(rawContent)

        guard let data = cleaned.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let prettyData = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys]
              ),
              let pretty = String(data: prettyData, encoding: .utf8)
        else {
            return cleaned
        }

        return pretty
    }

    static func cleanedJSONCandidate(_ rawContent: String) -> String {
        var output = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)

        if output.hasPrefix("```"), let firstNewline = output.firstIndex(of: "\n") {
            output = String(output[output.index(after: firstNewline)...])

            if let closingFence = output.range(of: "```", options: .backwards),
               String(output[closingFence.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                output.removeSubrange(closingFence.lowerBound...)
            }
        }

        output = output.trimmingCharacters(in: .whitespacesAndNewlines)

        if let start = output.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let end = output.lastIndex(where: { $0 == "}" || $0 == "]" }),
           start <= end {
            output = String(output[start...end])
        }

        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func appearsIncompleteJSON(_ value: String) -> Bool {
        var stack: [Character] = []
        var isInString = false
        var isEscaped = false
        var sawJSONStart = false

        for character in value {
            if isInString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInString = false
                }

                continue
            }

            switch character {
            case "\"":
                isInString = true
            case "{", "[":
                sawJSONStart = true
                stack.append(character)
            case "}":
                guard stack.popLast() == "{" else {
                    return false
                }
            case "]":
                guard stack.popLast() == "[" else {
                    return false
                }
            default:
                continue
            }
        }

        return sawJSONStart && (isInString || !stack.isEmpty)
    }
}
