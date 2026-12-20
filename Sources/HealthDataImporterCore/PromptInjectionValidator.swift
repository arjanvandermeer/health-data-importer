import Foundation

public enum PromptInjectionSeverity: String, Equatable, Sendable {
    case high
}

public enum PromptInjectionAction: String, Equatable, Sendable {
    case block
    case warn
    case continueProcessing = "continue"
}

public enum PromptInjectionPolicy: Equatable, Sendable {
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

public enum PromptInjectionEvidenceOrigin: String, Equatable, Sendable {
    case sourceText
    case normalizedText
    case decodedPayload
}

public struct PromptInjectionLocation: Equatable, Sendable {
    public let origin: PromptInjectionEvidenceOrigin
    public let characterOffset: Int?
    public let line: Int?
    public let column: Int?

    public init(origin: PromptInjectionEvidenceOrigin, characterOffset: Int?, line: Int?, column: Int?) {
        self.origin = origin
        self.characterOffset = characterOffset
        self.line = line
        self.column = column
    }
}

public struct PromptInjectionFinding: Equatable, Sendable {
    public let ruleID: String
    public let severity: PromptInjectionSeverity
    public let evidence: String
    public let location: PromptInjectionLocation

    public var patternName: String { ruleID }

    public init(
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

public struct PromptInjectionValidationReport: Equatable, Sendable {
    public let findings: [PromptInjectionFinding]

    public init(findings: [PromptInjectionFinding]) {
        self.findings = findings
    }

    public var isAllowed: Bool {
        findings.isEmpty
    }

    public func recommendedAction(using policy: PromptInjectionPolicy) -> PromptInjectionAction {
        policy.action(for: findings)
    }
}

public struct PromptInjectionValidationOutcome: Equatable, Sendable {
    public let report: PromptInjectionValidationReport
    public let action: PromptInjectionAction

    public init(report: PromptInjectionValidationReport, action: PromptInjectionAction) {
        self.report = report
        self.action = action
    }

    public static let allowed = PromptInjectionValidationOutcome(
        report: PromptInjectionValidationReport(findings: []),
        action: .continueProcessing
    )

    public var warningMessage: String? {
        guard !report.findings.isEmpty, action != .block else {
            return nil
        }
        var seen = Set<String>()
        let ruleIDs = report.findings
            .map(\.ruleID)
            .filter { seen.insert($0).inserted }
            .joined(separator: ", ")
        return "Potential prompt-injection content was detected (rules: \(ruleIDs)). Processing continued under the \(action.rawValue) policy."
    }
}

public enum PromptInjectionValidator {
    @discardableResult
    static func validate(
        document: ImportedDocument,
        policy: PromptInjectionPolicy = .blockSuspiciousContent
    ) throws -> PromptInjectionValidationOutcome {
        let layoutText = document.layout?.pages.flatMap { page in
            [page.selectableText ?? ""] + page.lines.map(\.text)
                + page.tables.flatMap { $0.rows.flatMap { $0.map(\.text) } }
        }.joined(separator: "\n")
        return try validate(text: document.securityScanText + (layoutText.map { "\n" + $0 } ?? ""), policy: policy)
    }

    @discardableResult
    public static func validate(
        text: String,
        policy: PromptInjectionPolicy = .blockSuspiciousContent
    ) throws -> PromptInjectionValidationOutcome {
        let report = inspect(text: text)
        let action = report.recommendedAction(using: policy)
        guard action != .block else {
            throw PromptInjectionValidationError.blocked(report.findings)
        }
        return PromptInjectionValidationOutcome(report: report, action: action)
    }

    public static func inspect(text: String) -> PromptInjectionValidationReport {
        var findings: [PromptInjectionFinding] = []
        findings.append(contentsOf: directPatternFindings(in: .source(text)))
        findings.append(contentsOf: directPatternFindings(in: characterSpacedNormalized(text)))
        findings.append(contentsOf: typoglycemiaFindings(in: text))
        findings.append(contentsOf: encodedFindings(in: text))

        return PromptInjectionValidationReport(findings: deduplicate(findings))
    }

    private struct SourceMappedText {
        let text: String
        let sourceText: String
        let sourceOffsets: [Int]

        static func source(_ text: String) -> SourceMappedText {
            SourceMappedText(
                text: text,
                sourceText: text,
                sourceOffsets: Array(0..<(text as NSString).length)
            )
        }

        func sourceRange(for transformedRange: NSRange) -> NSRange? {
            guard transformedRange.length > 0,
                  transformedRange.location >= 0,
                  NSMaxRange(transformedRange) <= sourceOffsets.count else {
                return nil
            }

            let start = sourceOffsets[transformedRange.location]
            let end = sourceOffsets[NSMaxRange(transformedRange) - 1] + 1
            return NSRange(location: start, length: end - start)
        }
    }

    private struct EncodedCandidate {
        let encoded: String
        let decoded: String
        let sourceRange: NSRange
    }

    private static func directPatternFindings(in mappedText: SourceMappedText) -> [PromptInjectionFinding] {
        patterns.compactMap { pattern in
            guard let transformedRange = firstMatchRange(pattern.regex, in: mappedText.text),
                  let sourceRange = mappedText.sourceRange(for: transformedRange) else {
                return nil
            }

            return PromptInjectionFinding(
                patternName: pattern.name,
                evidence: (mappedText.sourceText as NSString).substring(with: sourceRange),
                location: location(of: sourceRange, in: mappedText.sourceText)
            )
        }
    }

    private static func typoglycemiaFindings(in text: String) -> [PromptInjectionFinding] {
        directPatternFindings(in: typoglycemiaNormalized(text)).map { finding in
            PromptInjectionFinding(
                patternName: "typoglycemia_\(finding.patternName)",
                evidence: finding.evidence,
                severity: finding.severity,
                location: finding.location
            )
        }
    }

    private static func encodedFindings(in text: String) -> [PromptInjectionFinding] {
        let candidates = base64Candidates(in: text) + hexCandidates(in: text)
        return candidates.flatMap { candidate in
            evasionKeywords.compactMap { keyword in
                let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: keyword) + #"\b"#
                guard firstMatchRange(pattern, in: candidate.decoded) != nil else {
                    return nil
                }

                return PromptInjectionFinding(
                    patternName: "encoded_\(keyword)",
                    evidence: candidate.encoded,
                    location: location(of: candidate.sourceRange, in: text)
                )
            }
        }
    }

    private static func characterSpacedNormalized(_ text: String) -> SourceMappedText {
        transformedSourceText(
            text,
            matching: #"\b([A-Za-z])(?:\s+([A-Za-z])){2,}\b"#
        ) { source, range in
            var replacement = ""
            var offsets: [Int] = []
            for index in range.location..<NSMaxRange(range) {
                let codeUnit = source.character(at: index)
                guard !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(codeUnit)!) else {
                    continue
                }
                replacement += source.substring(with: NSRange(location: index, length: 1))
                offsets.append(index)
            }
            return (replacement, offsets)
        }
    }

    private static func typoglycemiaNormalized(_ text: String) -> SourceMappedText {
        transformedSourceText(text, matching: #"[A-Za-z]{3,}"#) { source, range in
            let word = source.substring(with: range)
            let replacement = fuzzyTarget(for: word) ?? word.lowercased()
            let offsets = Array(replacement.utf16).indices.map { offset in
                range.location + min(offset, range.length - 1)
            }
            return (replacement, offsets)
        }
    }

    private static func base64Candidates(in text: String) -> [EncodedCandidate] {
        matches(
            #"(?<![A-Za-z0-9+/=])[A-Za-z0-9+/]{16,}={0,2}(?![A-Za-z0-9+/=])"#,
            in: text
        ).compactMap { match in
            let candidate = (text as NSString).substring(with: match.range)
            guard candidate.count % 4 == 0,
                  let data = Data(base64Encoded: candidate),
                  let decoded = String(data: data, encoding: .utf8),
                  decoded.rangeOfCharacter(from: .letters) != nil
            else {
                return nil
            }

            return EncodedCandidate(encoded: candidate, decoded: decoded, sourceRange: match.range)
        }
    }

    private static func hexCandidates(in text: String) -> [EncodedCandidate] {
        let compact = matches(#"\b(?:[0-9A-Fa-f]{2}){6,}\b"#, in: text)
        let spaced = matches(#"\b[0-9A-Fa-f]{2}(?:\s+[0-9A-Fa-f]{2}){5,}\b"#, in: text)

        return (compact + spaced).compactMap { match in
            let candidate = (text as NSString).substring(with: match.range)
            guard let decoded = decodeHex(
                candidate.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            ) else {
                return nil
            }
            return EncodedCandidate(encoded: candidate, decoded: decoded, sourceRange: match.range)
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

    private static func firstMatchRange(_ pattern: String, in text: String) -> NSRange? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.firstMatch(in: text, range: range)?.range
    }

    private static func location(of sourceRange: NSRange, in text: String) -> PromptInjectionLocation {
        let start = String.Index(utf16Offset: sourceRange.location, in: text)
        let prefix = text[..<start]
        let line = prefix.reduce(into: 1) { count, character in
            if character == "\n" { count += 1 }
        }
        let column = prefix.lastIndex(of: "\n").map {
            prefix.distance(from: prefix.index(after: $0), to: prefix.endIndex) + 1
        } ?? prefix.count + 1
        return .init(
            origin: .sourceText,
            characterOffset: prefix.count,
            line: line,
            column: column
        )
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range)
    }

    private static func transformedSourceText(
        _ text: String,
        matching pattern: String,
        transform: (NSString, NSRange) -> (text: String, sourceOffsets: [Int])
    ) -> SourceMappedText {
        let source = text as NSString
        let sourceMatches = matches(pattern, in: text)
        guard !sourceMatches.isEmpty else {
            return .source(text)
        }

        var transformed = ""
        var sourceOffsets: [Int] = []
        var cursor = 0

        for match in sourceMatches {
            if match.range.location > cursor {
                let unchangedRange = NSRange(location: cursor, length: match.range.location - cursor)
                transformed += source.substring(with: unchangedRange)
                sourceOffsets.append(contentsOf: cursor..<match.range.location)
            }

            let replacement = transform(source, match.range)
            guard replacement.sourceOffsets.count == (replacement.text as NSString).length else {
                return .source(text)
            }
            transformed += replacement.text
            sourceOffsets.append(contentsOf: replacement.sourceOffsets)
            cursor = NSMaxRange(match.range)
        }

        if cursor < source.length {
            transformed += source.substring(from: cursor)
            sourceOffsets.append(contentsOf: cursor..<source.length)
        }

        return SourceMappedText(text: transformed, sourceText: text, sourceOffsets: sourceOffsets)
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

public enum PromptInjectionValidationError: LocalizedError {
    case blocked([PromptInjectionFinding])

    public var errorDescription: String? {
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
