import Foundation

#if canImport(Contacts)
import Contacts
#endif

#if canImport(HealthKit)
import HealthKit
#endif

struct IdentityValidationReport: Encodable {
    let decision: IdentityDecision
    let extractedPatient: ExtractedPatientIdentity
    let activeUser: ActiveUserIdentity
    let checks: [IdentityCheck]
    let reasons: [String]
}

struct ExtractedPatientIdentity: Encodable {
    let name: String?
    let dateOfBirth: String?
}

struct ActiveUserIdentity: Encodable {
    let localAccountFullName: String?
    let contactsMeCardName: String?
    let contactsMeCardDateOfBirth: String?
    let contactsStatus: String
    let healthKitDateOfBirth: String?
    let healthKitStatus: String
}

struct IdentityCheck: Encodable {
    let field: String
    let decision: IdentityDecision
    let reason: String
}

enum IdentityDecision: String, Encodable {
    case accept
    case reject
    case unableToVerify
}

enum PatientIdentityValidator {
    static func validate(rawLLMResponse: String) async -> IdentityValidationReport {
        let extracted = extractedPatient(from: rawLLMResponse)
        let active = await ActiveUserIdentityReader.read()
        var checks: [IdentityCheck] = []
        var reasons: [String] = []

        checks.append(validateName(extractedName: extracted.name, active: active))
        checks.append(validateDateOfBirth(extractedDateOfBirth: extracted.dateOfBirth, active: active))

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
            activeUser: active,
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

enum ActiveUserIdentityReader {
    static func read() async -> ActiveUserIdentity {
        let accountName = LocalAccountIdentityReader.fullName()
        let contacts = await ContactsMeCardReader.readName()
        let healthKit = await HealthKitDateOfBirthReader.readDateOfBirth()

        return ActiveUserIdentity(
            localAccountFullName: accountName,
            contactsMeCardName: contacts.name,
            contactsMeCardDateOfBirth: contacts.dateOfBirth,
            contactsStatus: contacts.status,
            healthKitDateOfBirth: healthKit.dateOfBirth,
            healthKitStatus: healthKit.status
        )
    }
}

enum LocalAccountIdentityReader {
    static func fullName() -> String? {
        #if os(macOS)
        let name = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
        #else
        return nil
        #endif
    }
}

enum ContactsMeCardReader {
    static func readName() async -> (name: String?, dateOfBirth: String?, status: String) {
        #if os(macOS) && canImport(Contacts)
        let store = CNContactStore()

        do {
            let granted = try await requestAccess(store: store)
            guard granted else {
                return (nil, nil, "Contacts permission was not granted, so My Card identity was skipped.")
            }

            let keys = [
                CNContactGivenNameKey,
                CNContactMiddleNameKey,
                CNContactFamilyNameKey,
                CNContactNicknameKey,
                CNContactOrganizationNameKey,
                CNContactBirthdayKey
            ] as [CNKeyDescriptor]

            let contact = try store.unifiedMeContactWithKeys(toFetch: keys)
            let birthday = isoDate(from: contact.birthday)
            let name = [
                contact.givenName,
                contact.middleName,
                contact.familyName
            ]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            if !name.isEmpty {
                return (name, birthday, birthday == nil ? "Read Contacts My Card name." : "Read Contacts My Card name and birthday.")
            }

            let nickname = contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nickname.isEmpty {
                return (nickname, birthday, birthday == nil ? "Read Contacts My Card nickname." : "Read Contacts My Card nickname and birthday.")
            }

            let organization = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !organization.isEmpty {
                return (organization, birthday, birthday == nil ? "Contacts My Card had only an organization name." : "Contacts My Card had only an organization name and birthday.")
            }

            return (nil, birthday, birthday == nil ? "Contacts My Card exists but contains no usable person name or birthday." : "Contacts My Card birthday was available.")
        } catch {
            return (nil, nil, friendlyContactsStatus(for: error))
        }
        #elseif canImport(Contacts)
        return (nil, nil, "Contacts My Card lookup is not available on this platform, so Contacts identity was skipped.")
        #else
        return (nil, nil, "Contacts framework is not available for this build target.")
        #endif
    }

    #if canImport(Contacts)
    private static func isoDate(from components: DateComponents?) -> String? {
        guard let components,
              let month = components.month,
              let day = components.day
        else {
            return nil
        }

        guard let year = components.year else {
            return String(format: "--%02d-%02d", month, day)
        }

        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func friendlyContactsStatus(for error: Error) -> String {
        let nsError = error as NSError

        if nsError.domain == CNErrorDomain {
            switch CNError.Code(rawValue: nsError.code) {
            case .authorizationDenied:
                return "Contacts permission is denied, so My Card identity was skipped."
            case .recordDoesNotExist:
                return "Contacts My Card was not found."
            default:
                break
            }
        }

        return "Contacts My Card could not be read, so that identity source was skipped."
    }

    private static func requestAccess(store: CNContactStore) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            store.requestAccess(for: .contacts) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }
    #endif
}

enum HealthKitDateOfBirthReader {
    static func readDateOfBirth() async -> (dateOfBirth: String?, status: String) {
        #if canImport(HealthKit)
        guard HKHealthStore.isHealthDataAvailable() else {
            return (nil, "HealthKit data is not available on this device.")
        }

        guard let dateOfBirthType = HKObjectType.characteristicType(forIdentifier: .dateOfBirth) else {
            return (nil, "HealthKit date of birth characteristic type is unavailable.")
        }

        let healthStore = HKHealthStore()

        do {
            try await healthStore.requestAuthorization(toShare: [], read: [dateOfBirthType])
            let components = try healthStore.dateOfBirthComponents()
            guard let year = components.year, let month = components.month, let day = components.day else {
                return (nil, "HealthKit returned incomplete date of birth components.")
            }

            return (String(format: "%04d-%02d-%02d", year, month, day), "Read HealthKit date of birth.")
        } catch {
            return (nil, "Could not read HealthKit date of birth: \(error.localizedDescription)")
        }
        #else
        return (nil, "HealthKit framework is not available for this build target.")
        #endif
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

        return namesEquivalent(leftTokens[0], rightTokens[0])
    }

    private func namesEquivalent(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs {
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
