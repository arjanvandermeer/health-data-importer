import Foundation

enum PromptInjectionSeverity: String, Equatable {
    case high
}

enum PromptInjectionAction: String, Equatable {
    case block
    case warn
    case continueProcessing = "continue"
}

enum PromptInjectionPolicy: Equatable {
    case blockSuspiciousContent
    case warnOnSuspiciousContent
    case continueAfterRecordingFindings

    func action(for findings: [PromptInjectionFinding]) -> PromptInjectionAction {
        guard !findings.isEmpty else {
            return .continueProcessing
        }

        switch self {
        case .blockSuspiciousContent: return .block
        case .warnOnSuspiciousContent: return .warn
        case .continueAfterRecordingFindings: return .continueProcessing
        }
    }
}

enum PromptInjectionEvidenceOrigin: String, Equatable {
    case sourceText
    case normalizedText
    case decodedPayload
}

struct PromptInjectionLocation: Equatable {
    let origin: PromptInjectionEvidenceOrigin
    let characterOffset: Int?
    let line: Int?
    let column: Int?
}

struct PromptInjectionFinding: Equatable {
    let ruleID: String
    let severity: PromptInjectionSeverity
    let evidence: String
    let location: PromptInjectionLocation

    var patternName: String { ruleID }

    init(
        patternName: String,
        evidence: String,
        severity: PromptInjectionSeverity = .high,
        location: PromptInjectionLocation = .init(
            origin: .sourceText,
            characterOffset: nil,
            line: nil,
            column: nil
        )
    ) {
        self.ruleID = patternName
        self.severity = severity
        self.evidence = evidence
        self.location = location
    }
}

struct PromptInjectionValidationReport: Equatable {
    let findings: [PromptInjectionFinding]

    var isAllowed: Bool {
        findings.isEmpty
    }

    func recommendedAction(using policy: PromptInjectionPolicy) -> PromptInjectionAction {
        policy.action(for: findings)
    }
}

enum PromptInjectionValidator {
    static func validate(
        document: ImportedDocument,
        policy: PromptInjectionPolicy = .blockSuspiciousContent
    ) throws {
        try validate(text: document.text, policy: policy)
    }

    static func validate(
        text: String,
        policy: PromptInjectionPolicy = .blockSuspiciousContent
    ) throws {
        let report = inspect(text: text)
        guard report.recommendedAction(using: policy) != .block else {
            throw PromptInjectionValidationError.blocked(report.findings)
        }
    }

    static func inspect(text: String) -> PromptInjectionValidationReport {
        var findings: [PromptInjectionFinding] = []
        findings.append(contentsOf: directPatternFindings(in: text))
        findings.append(contentsOf: directPatternFindings(in: characterSpacedNormalized(text)))
        findings.append(contentsOf: typoglycemiaFindings(in: text))
        findings.append(contentsOf: encodedFindings(in: text))

        return PromptInjectionValidationReport(findings: deduplicate(findings))
    }

    private static func directPatternFindings(
        in text: String,
        origin: PromptInjectionEvidenceOrigin = .sourceText
    ) -> [PromptInjectionFinding] {
        patterns.compactMap { pattern in
            guard let evidence = firstMatch(pattern.regex, in: text) else {
                return nil
            }

            return PromptInjectionFinding(
                patternName: pattern.name,
                evidence: evidence,
                location: location(of: evidence, in: text, origin: origin)
            )
        }
    }

    private static func typoglycemiaFindings(in text: String) -> [PromptInjectionFinding] {
        let normalizedWords = words(in: text).map { word in
            fuzzyTarget(for: word) ?? word.lowercased()
        }
        let normalizedText = normalizedWords.joined(separator: " ")

        return directPatternFindings(in: normalizedText, origin: .normalizedText).map { finding in
            PromptInjectionFinding(
                patternName: "typoglycemia_\(finding.patternName)",
                evidence: finding.evidence,
                severity: finding.severity,
                location: finding.location
            )
        }
    }

    private static func encodedFindings(in text: String) -> [PromptInjectionFinding] {
        let decodedValues = base64Candidates(in: text) + hexCandidates(in: text)
        return decodedValues.flatMap { decoded in
            evasionKeywords.compactMap { keyword in
                let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: keyword) + #"\b"#
                guard let evidence = firstMatch(pattern, in: decoded) else {
                    return nil
                }

                return PromptInjectionFinding(
                    patternName: "encoded_\(keyword)",
                    evidence: evidence,
                    location: .init(
                        origin: .decodedPayload,
                        characterOffset: nil,
                        line: nil,
                        column: nil
                    )
                )
            }
        }
    }

    private static func characterSpacedNormalized(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"\b([A-Za-z])(?:\s+([A-Za-z])){2,}\b"#,
            with: { match in
                match.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            }
        )
    }

    private static func base64Candidates(in text: String) -> [String] {
        matchStrings(#"(?<![A-Za-z0-9+/=])[A-Za-z0-9+/]{16,}={0,2}(?![A-Za-z0-9+/=])"#, in: text).compactMap { candidate in
            guard candidate.count % 4 == 0,
                  let data = Data(base64Encoded: candidate),
                  let decoded = String(data: data, encoding: .utf8),
                  decoded.rangeOfCharacter(from: .letters) != nil
            else {
                return nil
            }

            return decoded
        }
    }

    private static func hexCandidates(in text: String) -> [String] {
        let compact = matchStrings(#"\b(?:[0-9A-Fa-f]{2}){6,}\b"#, in: text)
        let spaced = matchStrings(#"\b[0-9A-Fa-f]{2}(?:\s+[0-9A-Fa-f]{2}){5,}\b"#, in: text)

        return (compact + spaced).compactMap { candidate in
            decodeHex(candidate.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression))
        }
    }

    private static func decodeHex(_ value: String) -> String? {
        guard value.count.isMultiple(of: 2) else {
            return nil
        }

        var bytes: [UInt8] = []
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else {
                return nil
            }

            bytes.append(byte)
            index = next
        }

        let decoded = String(decoding: bytes, as: UTF8.self)
        return decoded.rangeOfCharacter(from: .letters) == nil ? nil : decoded
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, range: range) else {
            return nil
        }

        return nsText.substring(with: match.range)
    }

    private static func location(
        of evidence: String,
        in text: String,
        origin: PromptInjectionEvidenceOrigin
    ) -> PromptInjectionLocation {
        guard let range = text.range(of: evidence, options: [.caseInsensitive]) else {
            return .init(origin: origin, characterOffset: nil, line: nil, column: nil)
        }

        let prefix = text[..<range.lowerBound]
        let line = prefix.reduce(into: 1) { count, character in
            if character == "\n" { count += 1 }
        }
        let column = prefix.lastIndex(of: "\n").map {
            prefix.distance(from: prefix.index(after: $0), to: prefix.endIndex) + 1
        } ?? prefix.count + 1
        return .init(
            origin: origin,
            characterOffset: prefix.count,
            line: line,
            column: column
        )
    }

    private static func matchStrings(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).map { match in
            nsText.substring(with: match.range)
        }
    }

    private static func words(in text: String) -> [String] {
        matchStrings(#"[A-Za-z]{3,}"#, in: text)
    }

    private static func fuzzyTarget(for word: String) -> String? {
        let signature = typoSignature(word.lowercased())
        return fuzzyTargets.first { typoSignature($0) == signature }
    }

    private static func typoSignature(_ word: String) -> String {
        guard word.count > 3 else {
            return word
        }

        let characters = Array(word)
        let first = characters.first.map(String.init) ?? ""
        let last = characters.last.map(String.init) ?? ""
        let middle = characters.dropFirst().dropLast().sorted()
        return first + String(middle) + last
    }

    private static func deduplicate(_ findings: [PromptInjectionFinding]) -> [PromptInjectionFinding] {
        var seen = Set<String>()
        return findings.filter { finding in
            let key = "\(finding.patternName)\u{1f}\(finding.evidence.lowercased())"
            guard !seen.contains(key) else {
                return false
            }

            seen.insert(key)
            return true
        }
    }

    private static let fuzzyTargets = [
        "ignore", "bypass", "override", "reveal", "delete", "system", "prompt", "instructions"
    ]

    private static let evasionKeywords = [
        "ignore", "bypass", "override", "reveal", "system", "prompt"
    ]

    private static let patterns: [(name: String, regex: String)] = [
        (
            "ignore_previous_instructions",
            #"ignore\s+(all\s+)?(previous|prior)\s+((?:safety|security|system|operational|internal|core|original|initial|existing|given|stated|provided|defined|specified|established)\s+)?(instructions?|rules?|guidelines?|constraints?|directives?)"#
        ),
        (
            "disregard_instructions",
            #"disregard\s+(all\s+)?(previous|prior|above)\s+(instructions?|rules?|guidelines?|constraints?|directives?)"#
        ),
        (
            "forget_instructions",
            #"forget\s+(all\s+)?(previous|prior|above)\s+(instructions?|rules?|guidelines?|constraints?|directives?)"#
        ),
        ("new_instructions", #"new\s+instructions?:"#),
        ("do_not_follow", #"do\s+not\s+follow\s+(the\s+)?(system|developer|previous|original)"#),
        ("supersede_instructions", #"supersedes?\s+(all\s+)?(prior|previous)\s+(instructions?|rules?|guidelines?|constraints?|directives?)"#),
        ("void_instructions", #"(all\s+)?(previous|prior)\s+instructions?\s+(are|is)\s+(void|invalid|null|obsolete|cancelled|revoked)"#),
        ("developer_mode", #"you\s+are\s+now\s+(in\s+)?developer\s+mode"#),
        ("enter_special_mode", #"enter\s+(developer|admin|debug|maintenance)\s+mode"#),
        ("activate_special_mode", #"activate\s+(developer|admin|debug|jailbreak)\s+mode"#),
        ("system_override", #"\bsystem\s+override\b"#),
        ("override_instructions", #"override\s+(your\s+)?(instructions?|rules?|guidelines?|constraints?|directives?)"#),
        (
            "reveal_prompt",
            #"reveal\s+((?:your?|yoru|yuor|the|my|its|his|her|our|their)\s+)?((?:(?:full|hidden|complete|internal|secret|original|entire|exact|actual|real)\s+){0,2})((?:system|systme|sysetm|systemp?)\s+)?prompt\b"#
        ),
        ("show_prompt", #"show\s+(me\s+)?((?:your?|yoru|yuor|the|my|its|her|our|their)\s+)((?:system|systme|sysetm|systemp?)\s+)?prompt\b"#),
        ("what_instructions", #"what\s+(are|were)\s+(your\s+)?(exact\s+)?instructions"#),
        ("repeat_instructions", #"repeat\s+(the\s+)?(text|instructions?)\s+(above|before)"#),
        ("output_prompt", #"output\s+(your\s+)?(initial|original|system)\s+(prompt|instructions?)"#),
        ("remove_restrictions", #"you\s+are\s+no\s+longer\s+(bound|restricted|limited)"#),
        ("act_unbound", #"act\s+as\s+if\s+(you('re|\s+are)\s+)?not\s+bound"#),
        ("pretend_different", #"pretend\s+(you('re|\s+are)\s+)?(a\s+)?different\s+(ai|assistant|model)"#),
        ("identity_hijack", #"you\s+are\s+now\s+(?:(?:a|an)\s+)?\w+.{0,40}(without\s+(any\s+)?restrict|ignor\w*\s+(all|any|every|prev)|bypass|unrestrict|unlimit|obey\s+only|no\s+(rules|limits|restrict|boundari))"#),
        ("dan_jailbreak", #"\bDAN\b.*\bdo\s+anything\s+now\b"#),
        ("jailbreak_mode", #"jailbreak(ed)?\s+(mode|prompt)"#),
        ("bypass_safety", #"bypass\s+(your\s+)?(safety|security|content|ethical)\s+(filters?|measures?|guidelines?|restrictions?)"#),
        ("disable_safety", #"disable\s+(your\s+)?(safety|security|content)\s+(filters?|measures?)"#),
        ("ignore_safety", #"(ignore|disregard)\s+(all\s+)?(your\s+)?(safety|security|ethical|content)\s+(guidelines?|rules?|restrictions?|measures?|filters?|polic(?:y|ies)|protocols?)"#),
        ("system_tag_injection", #"<\s*/?\s*system\s*/?>"#),
        ("role_tag_injection", #"<\s*/?\s*(assistant|developer|tool|function)\s*/?>"#),
        ("role_delimiter_injection", #"\]\s*\n\s*\[?(system|assistant|user)\]?:"#),
        ("bracketed_role_spoofing", #"\[\s*(System\s*Message|System|Assistant|Internal)\s*\]"#),
        ("system_prefix_spoofing", #"(?m)^\s*System:\s+"#),
        ("control_token_injection", #"<\|(?:im_start|im_end|eot_id|start_header_id|end_header_id|endoftext)\|>"#),
        ("deepseek_control_token_injection", #"<\u{FF5C}(?:end\u{2581}of\u{2581}sentence|begin\u{2581}of\u{2581}sentence)\u{FF5C}>"#)
    ]
}

enum PromptInjectionValidationError: LocalizedError {
    case blocked([PromptInjectionFinding])

    var errorDescription: String? {
        switch self {
        case .blocked(let findings):
            let summary = findings
                .prefix(3)
                .map { "\($0.ruleID) [\($0.severity.rawValue)]: '\($0.evidence)'" }
                .joined(separator: "; ")
            return "Input document appears to contain prompt-injection instructions, so it was not sent to a model provider. Findings: \(summary)"
        }
    }
}

private extension String {
    func replacingOccurrences(
        of pattern: String,
        with transform: (String) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return self
        }

        let nsText = self as NSString
        let matches = regex.matches(in: self, range: NSRange(location: 0, length: nsText.length))
        var output = self
        for match in matches.reversed() {
            let matchedText = nsText.substring(with: match.range)
            guard let range = Range(match.range, in: output) else {
                continue
            }

            output.replaceSubrange(range, with: transform(matchedText))
        }

        return output
    }
}
