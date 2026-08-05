import Foundation

struct HealthKitObservationValidator {
    let catalog: HealthKitMetricCatalog
    private let quantityRule: HealthKitQuantityValidationRule
    private let bloodPressureRule: HealthKitBloodPressureValidationRule

    init(
        catalog: HealthKitMetricCatalog,
        quantityRule: HealthKitQuantityValidationRule = HealthKitQuantityValidationRule(),
        bloodPressureRule: HealthKitBloodPressureValidationRule = HealthKitBloodPressureValidationRule()
    ) {
        self.catalog = catalog
        self.quantityRule = quantityRule
        self.bloodPressureRule = bloodPressureRule
    }

    func validate(
        index: Int,
        observation: [String: Any],
        fallbackDate: String?
    ) -> ObservationValidation {
        let input = HealthKitObservationInput(observation: observation, fallbackDate: fallbackDate)
        guard let name = input.name else {
            return ObservationValidation.rejected(
                index: index,
                observation: observation,
                reason: "Missing observation name."
            )
        }

        guard let mapping = catalog.mapping(for: name) else {
            return ObservationValidation.unsupported(
                index: index,
                observation: observation,
                reason: "No deterministic Apple Health mapping for '\(name)'."
            )
        }

        switch mapping.valueDefinition {
        case .scalar:
            return quantityRule.validate(index: index, input: input, mapping: mapping)
        case .bloodPressure(let systolic, let diastolic):
            return bloodPressureRule.validate(
                index: index,
                input: input,
                mapping: mapping,
                systolic: systolic,
                diastolic: diastolic
            )
        }
    }
}

struct HealthKitQuantityValidationRule {
    func validate(
        index: Int,
        input: HealthKitObservationInput,
        mapping: HealthKitMetricMapping
    ) -> ObservationValidation {
        guard let value = input.value,
              let numericValue = HealthKitValidationValueParser.numericPrefix(from: value) else {
            return .rejected(
                index: index,
                observation: input.observation,
                reason: "Missing or non-numeric value for \(mapping.displayName)."
            )
        }

        guard let unit = input.unit else {
            return .rejected(
                index: index,
                observation: input.observation,
                reason: "Missing unit for \(mapping.displayName)."
            )
        }

        guard let canonicalValue = mapping.convert(numericValue, from: unit) else {
            return .rejected(
                index: index,
                observation: input.observation,
                reason: "Unsupported unit '\(unit)' for \(mapping.displayName). Expected one of: \(mapping.supportedUnits.joined(separator: ", "))."
            )
        }

        var reasons: [String] = []
        if canonicalValue < mapping.minimum || canonicalValue > mapping.maximum {
            reasons.append(
                "\(mapping.displayName) value \(HealthKitValidationValueParser.format(canonicalValue)) \(mapping.canonicalUnit) is outside plausible range \(HealthKitValidationValueParser.format(mapping.minimum))...\(HealthKitValidationValueParser.format(mapping.maximum)) \(mapping.canonicalUnit)."
            )
        }
        if input.date == nil {
            reasons.append("Missing observation date.")
        }

        let decision: ValidationDecision = reasons.isEmpty ? .accept : .reject
        if decision == .accept {
            reasons.append("Mapped to \(mapping.healthKitIdentifier) and passed unit/range checks.")
        }

        return ObservationValidation(
            index: index,
            name: input.name,
            value: value,
            unit: unit,
            date: input.date,
            appleHealthCategory: mapping.appleHealthCategory,
            decision: decision,
            appleHealthKey: mapping.healthKitIdentifier,
            canonicalValue: canonicalValue,
            canonicalUnit: mapping.canonicalUnit,
            reasons: reasons
        )
    }
}

struct HealthKitBloodPressureValidationRule {
    func validate(
        index: Int,
        input: HealthKitObservationInput,
        mapping: HealthKitMetricMapping,
        systolic: HealthKitMetricComponent,
        diastolic: HealthKitMetricComponent
    ) -> ObservationValidation {
        guard let value = input.value,
              let components = HealthKitValidationValueParser.bloodPressureComponents(from: value) else {
            return .rejected(
                index: index,
                observation: input.observation,
                reason: "Blood pressure must be expressed as systolic/diastolic, for example 122/78."
            )
        }

        guard let unit = input.unit, mapping.supports(unit: unit) else {
            return .rejected(
                index: index,
                observation: input.observation,
                reason: "Blood pressure requires unit \(mapping.canonicalUnit)."
            )
        }

        var reasons: [String] = []
        if components.systolic < systolic.minimum || components.systolic > systolic.maximum {
            reasons.append(
                "Systolic blood pressure \(HealthKitValidationValueParser.format(components.systolic)) \(mapping.canonicalUnit) is outside plausible range \(HealthKitValidationValueParser.format(systolic.minimum))...\(HealthKitValidationValueParser.format(systolic.maximum)) \(mapping.canonicalUnit)."
            )
        }
        if components.diastolic < diastolic.minimum || components.diastolic > diastolic.maximum {
            reasons.append(
                "Diastolic blood pressure \(HealthKitValidationValueParser.format(components.diastolic)) \(mapping.canonicalUnit) is outside plausible range \(HealthKitValidationValueParser.format(diastolic.minimum))...\(HealthKitValidationValueParser.format(diastolic.maximum)) \(mapping.canonicalUnit)."
            )
        }
        if components.diastolic >= components.systolic {
            reasons.append("Diastolic pressure must be lower than systolic pressure.")
        }
        if input.date == nil {
            reasons.append("Missing observation date.")
        }

        let decision: ValidationDecision = reasons.isEmpty ? .accept : .reject
        if decision == .accept {
            reasons.append(
                "Mapped to \(mapping.healthKitIdentifier) with components \(systolic.healthKitIdentifier)=\(HealthKitValidationValueParser.format(components.systolic)) \(mapping.canonicalUnit) and \(diastolic.healthKitIdentifier)=\(HealthKitValidationValueParser.format(components.diastolic)) \(mapping.canonicalUnit)."
            )
        }

        return ObservationValidation(
            index: index,
            name: input.name,
            value: value,
            unit: unit,
            date: input.date,
            appleHealthCategory: mapping.appleHealthCategory,
            decision: decision,
            appleHealthKey: mapping.healthKitIdentifier,
            canonicalValue: nil,
            canonicalUnit: mapping.canonicalUnit,
            reasons: reasons
        )
    }
}

struct HealthKitObservationInput {
    let observation: [String: Any]
    let name: String?
    let value: String?
    let unit: String?
    let date: String?

    init(observation: [String: Any], fallbackDate: String?) {
        self.observation = observation
        name = HealthKitValidationValueParser.string(observation["name"])
        value = HealthKitValidationValueParser.string(observation["value"])
        unit = HealthKitValidationValueParser.string(observation["unit"])
        date = HealthKitValidationValueParser.firstNonEmptyString([
            HealthKitValidationValueParser.string(observation["date"]),
            fallbackDate
        ])
    }
}

enum HealthKitValidationValueParser {
    static func string(_ value: Any?) -> String? {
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

    static func firstNonEmptyString(_ values: [String?]) -> String? {
        values.first { value in
            guard let value else {
                return false
            }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? nil
    }

    static func numericPrefix(from value: String) -> Double? {
        let pattern = #"[-+]?\d+(?:[.,]\d+)?(?:[eE][-+]?\d+)?"#
        guard let range = value.range(of: pattern, options: .regularExpression) else {
            return nil
        }
        return Double(value[range].replacingOccurrences(of: ",", with: "."))
    }

    static func bloodPressureComponents(from value: String) -> (systolic: Double, diastolic: Double)? {
        let pattern = #"(\d+(?:[.,]\d+)?)\s*/\s*(\d+(?:[.,]\d+)?)"#
        guard let range = value.range(of: pattern, options: .regularExpression) else {
            return nil
        }

        let parts = value[range].split(separator: "/", maxSplits: 1).map {
            Double($0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard parts.count == 2, let systolic = parts[0], let diastolic = parts[1] else {
            return nil
        }
        return (systolic, diastolic)
    }

    static func format(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 3
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

private extension ObservationValidation {
    static func rejected(
        index: Int,
        observation: [String: Any],
        reason: String
    ) -> ObservationValidation {
        decision(
            index: index,
            observation: observation,
            decision: .reject,
            reason: reason
        )
    }

    static func unsupported(
        index: Int,
        observation: [String: Any],
        reason: String
    ) -> ObservationValidation {
        decision(
            index: index,
            observation: observation,
            decision: .unsupported,
            reason: reason
        )
    }

    private static func decision(
        index: Int,
        observation: [String: Any],
        decision: ValidationDecision,
        reason: String
    ) -> ObservationValidation {
        ObservationValidation(
            index: index,
            name: HealthKitValidationValueParser.string(observation["name"]),
            value: HealthKitValidationValueParser.string(observation["value"]),
            unit: HealthKitValidationValueParser.string(observation["unit"]),
            date: HealthKitValidationValueParser.string(observation["date"]),
            appleHealthCategory: HealthKitValidationValueParser.string(observation["appleHealthCategory"]),
            decision: decision,
            appleHealthKey: nil,
            canonicalValue: nil,
            canonicalUnit: nil,
            reasons: [reason]
        )
    }
}
