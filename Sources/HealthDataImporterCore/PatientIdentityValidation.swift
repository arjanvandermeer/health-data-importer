import Foundation

struct IdentityValidationReport: Encodable, Sendable {
    let decision: IdentityDecision
    let extractedPatient: ExtractedPatientIdentity
    let activeUser: ActiveUserIdentity
    let checks: [IdentityCheck]
    let reasons: [String]
}

struct ExtractedPatientIdentity: Encodable, Sendable {
    let name: String?
    let dateOfBirth: String?
}

public struct ActiveUserIdentity: Encodable, Sendable {
    public let localAccountFullName: String?
    public let contactsMeCardName: String?
    public let contactsMeCardDateOfBirth: String?
    public let contactsStatus: String
    public let healthKitDateOfBirth: String?
    public let healthKitStatus: String

    public init(
        localAccountFullName: String?,
        contactsMeCardName: String?,
        contactsMeCardDateOfBirth: String?,
        contactsStatus: String,
        healthKitDateOfBirth: String?,
        healthKitStatus: String
    ) {
        self.localAccountFullName = localAccountFullName
        self.contactsMeCardName = contactsMeCardName
        self.contactsMeCardDateOfBirth = contactsMeCardDateOfBirth
        self.contactsStatus = contactsStatus
        self.healthKitDateOfBirth = healthKitDateOfBirth
        self.healthKitStatus = healthKitStatus
    }
}

struct IdentityCheck: Encodable, Sendable {
    let field: String
    let decision: IdentityDecision
    let reason: String
}

enum IdentityDecision: String, Encodable, Sendable {
    case accept
    case reject
    case unableToVerify
}

struct PatientIdentityValidator: Sendable {
    private let identityProvider: any ActiveUserIdentityProviding

    init(identityProvider: any ActiveUserIdentityProviding) {
        self.identityProvider = identityProvider
    }

    func validate(rawLLMResponse: String) async -> IdentityValidationReport {
        let active = await identityProvider.activeUserIdentity()
        return Self.validate(rawLLMResponse: rawLLMResponse, activeUser: active)
    }

    static func validate(
        rawLLMResponse: String,
        activeUser: ActiveUserIdentity
    ) -> IdentityValidationReport {
        let extracted = extractedPatient(from: rawLLMResponse)
        return validate(extracted: extracted, activeUser: activeUser)
    }

    func validate(response: ParsedHealthKitResponse) async -> IdentityValidationReport {
        Self.validate(extracted: response.patient, activeUser: await identityProvider.activeUserIdentity())
    }

    static func validate(
        extracted: ExtractedPatientIdentity,
        activeUser: ActiveUserIdentity
    ) -> IdentityValidationReport {
        var checks: [IdentityCheck] = []
        var reasons: [String] = []

        checks.append(validateName(extractedName: extracted.name, active: activeUser))
        checks.append(validateDateOfBirth(extractedDateOfBirth: extracted.dateOfBirth, active: activeUser))

        let rejected = checks.filter { $0.decision == .reject }
        let unverifiable = checks.filter { $0.decision == .unableToVerify }
        let accepted = checks.filter { $0.decision == .accept }

        let decision: IdentityDecision
        if !rejected.isEmpty {
            decision = .reject
            reasons = rejected.map(\.reason)
        } else if accepted.count == checks.count {
            decision = .accept
            reasons = ["Extracted patient identity matches the active user signals available to this tool."]
        } else {
            decision = .unableToVerify
            reasons = unverifiable.map(\.reason)
        }

        return IdentityValidationReport(
            decision: decision,
            extractedPatient: extracted,
            activeUser: activeUser,
            checks: checks,
            reasons: reasons
        )
    }

    private static func extractedPatient(from rawLLMResponse: String) -> ExtractedPatientIdentity {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(rawLLMResponse)
        guard let data = cleaned.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let patient = root["patient"] as? [String: Any]
        else {
            return ExtractedPatientIdentity(name: nil, dateOfBirth: nil)
        }

        return ExtractedPatientIdentity(
            name: stringValue(patient["name"]),
            dateOfBirth: stringValue(patient["dateOfBirth"])
        )
    }

    private static func validateName(extractedName: String?, active: ActiveUserIdentity) -> IdentityCheck {
        guard let extractedName, !extractedName.isEmpty else {
            return IdentityCheck(field: "name", decision: .unableToVerify, reason: "The document did not contain a patient name.")
        }

        let candidates = [
            ("local account", active.localAccountFullName),
            ("Contacts My Card", active.contactsMeCardName)
        ].compactMap { source, name -> (String, String)? in
            guard let name, !name.isEmpty else {
                return nil
            }

            return (source, name)
        }

        guard !candidates.isEmpty else {
            return IdentityCheck(field: "name", decision: .unableToVerify, reason: "No local active-user name source is available. Contacts status: \(active.contactsStatus)")
        }

        let matcher = NameMatcher()
        if let match = candidates.first(where: { matcher.matches(extractedName, $0.1) }) {
            return IdentityCheck(field: "name", decision: .accept, reason: "Patient name '\(extractedName)' plausibly matches \(match.0) name '\(match.1)'.")
        }

        let candidateText = candidates.map { "\($0.0)='\($0.1)'" }.joined(separator: ", ")
        return IdentityCheck(field: "name", decision: .reject, reason: "Patient name '\(extractedName)' does not plausibly match active-user names: \(candidateText).")
    }

    private static func validateDateOfBirth(extractedDateOfBirth: String?, active: ActiveUserIdentity) -> IdentityCheck {
        guard let extractedDateOfBirth, !extractedDateOfBirth.isEmpty else {
            return IdentityCheck(field: "dateOfBirth", decision: .unableToVerify, reason: "The document did not contain a patient date of birth.")
        }

        let candidates = [
            ("HealthKit", active.healthKitDateOfBirth),
            ("Contacts My Card", active.contactsMeCardDateOfBirth)
        ].compactMap { source, dateOfBirth -> (String, String)? in
            guard let dateOfBirth, !dateOfBirth.isEmpty else {
                return nil
            }

            return (source, dateOfBirth)
        }

        guard !candidates.isEmpty else {
            return IdentityCheck(
                field: "dateOfBirth",
                decision: .unableToVerify,
                reason: "No active-user date of birth source is available. HealthKit status: \(active.healthKitStatus) Contacts status: \(active.contactsStatus)"
            )
        }

        guard let extractedDate = DateParser.isoDate(from: extractedDateOfBirth) else {
            return IdentityCheck(field: "dateOfBirth", decision: .unableToVerify, reason: "Could not parse document date of birth '\(extractedDateOfBirth)'.")
        }

        let parsedCandidates = candidates.compactMap { source, dateOfBirth -> (String, String)? in
            guard let parsed = DateParser.isoDate(from: dateOfBirth) else {
                return nil
            }

            return (source, parsed)
        }

        guard !parsedCandidates.isEmpty else {
            return IdentityCheck(field: "dateOfBirth", decision: .unableToVerify, reason: "Could not parse any active-user date of birth source.")
        }

        let uniqueCandidateDates = Set(parsedCandidates.map(\.1))
        guard uniqueCandidateDates.count == 1 else {
            let candidateText = parsedCandidates.map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
            return IdentityCheck(
                field: "dateOfBirth",
                decision: .unableToVerify,
                reason: "Active-user date of birth sources conflict: \(candidateText)."
            )
        }

        if let match = parsedCandidates.first(where: { $0.1 == extractedDate }) {
            return IdentityCheck(field: "dateOfBirth", decision: .accept, reason: "Document date of birth \(extractedDate) matches \(match.0) date of birth.")
        }

        let candidateText = parsedCandidates.map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
        return IdentityCheck(field: "dateOfBirth", decision: .reject, reason: "Document date of birth \(extractedDate) does not match active-user date of birth sources: \(candidateText).")
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let value as NSNumber:
            return value.stringValue
        default:
            return nil
        }
    }
}

struct NameMatcher {
    private let aliasGroups: [[String]]

    init() {
        aliasGroups = (try? NameAliasCatalog.load()) ?? []
    }

    func matches(_ lhs: String, _ rhs: String) -> Bool {
        let leftTokens = tokens(lhs)
        let rightTokens = tokens(rhs)

        guard !leftTokens.isEmpty, !rightTokens.isEmpty else {
            return false
        }

        if leftTokens == rightTokens {
            return true
        }

        let leftLast = leftTokens.last
        let rightLast = rightTokens.last
        let lastNamesCompatible = leftLast == rightLast || leftTokens.count == 1 || rightTokens.count == 1

        guard lastNamesCompatible else {
            return false
        }

        let initialsAllowed = leftTokens.count > 1 && rightTokens.count > 1
        return namesEquivalent(leftTokens[0], rightTokens[0], initialsAllowed: initialsAllowed)
    }

    private func namesEquivalent(_ lhs: String, _ rhs: String, initialsAllowed: Bool) -> Bool {
        if lhs == rhs {
            return true
        }

        if initialsAllowed,
           (lhs.count == 1 || rhs.count == 1),
           lhs.first == rhs.first {
            return true
        }

        if lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs) {
            return min(lhs.count, rhs.count) >= 3
        }

        return aliasGroups.contains { group in
            group.contains(lhs) && group.contains(rhs)
        }
    }

    private func tokens(_ value: String) -> [String] {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}

enum NameAliasCatalog {
    static func load() throws -> [[String]] {
        guard let url = ResourceBundle.current.url(forResource: "name-aliases", withExtension: "json") else {
            return []
        }

        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([[String]].self, from: data).map { group in
            group.map {
                $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
            }
        }
    }
}

enum DateParser {
    static func isoDate(from value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let formats = [
            "yyyy-MM-dd",
            "dd MMM yyyy",
            "d MMM yyyy",
            "dd MMMM yyyy",
            "d MMMM yyyy",
            "MM/dd/yyyy",
            "M/d/yyyy",
            "dd/MM/yyyy",
            "d/M/yyyy"
        ]

        for format in formats {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format

            if let date = formatter.date(from: trimmed) {
                let output = DateFormatter()
                output.calendar = formatter.calendar
                output.locale = formatter.locale
                output.timeZone = formatter.timeZone
                output.dateFormat = "yyyy-MM-dd"
                return output.string(from: date)
            }
        }

        return nil
    }
}
