import Foundation

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationPatientEvidenceResolver {
    static func repair(_ patient: AppleFoundationPatient, documentText: String) -> AppleFoundationPatient {
        var repaired = patient
        if let name = labeledValue(named: "patient name", in: documentText, stopBefore: ["report id"]) {
            repaired.name = name
        }
        if let dateOfBirth = labeledValue(
            named: "date of birth",
            in: documentText,
            stopBefore: ["report date", "sex", "patient name"]
        ) {
            repaired.dateOfBirth = dateOfBirth
        }
        if let sex = labeledValue(named: "sex", in: documentText, stopBefore: ["report date", "clinician"]) {
            repaired.sex = sex
        }

        return repaired
    }

    private static func labeledValue(
        named label: String,
        in documentText: String,
        stopBefore stopLabels: [String] = []
    ) -> String? {
        for line in documentText.components(separatedBy: .newlines) {
            guard let value = labeledValue(named: label, inLine: line, stopBefore: stopLabels) else {
                continue
            }

            return value
        }

        return nil
    }

    private static func labeledValue(
        named label: String,
        inLine line: String,
        stopBefore stopLabels: [String]
    ) -> String? {
        guard let labelRange = line.range(of: label, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }

        var value = String(line[labelRange.upperBound...])
        for stopLabel in stopLabels {
            if let stopRange = value.range(of: stopLabel, options: [.caseInsensitive, .diacriticInsensitive]) {
                value = String(value[..<stopRange.lowerBound])
            }
        }

        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
#endif
