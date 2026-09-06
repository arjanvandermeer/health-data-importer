import Foundation

struct ExtractedObservation: Equatable, Sendable {
    var appleHealthCategory: String
    var name: String
    var value: String?
    var unit: String?
    var referenceRange: String?
    var status: String?
    var date: String?
    var time: String?
    var endDateOrTime: String?
    var sourceText: String?
}

extension ExtractedObservation {
    init(fields: [String: Any]) {
        appleHealthCategory = HealthKitValidationValueParser.string(fields["appleHealthCategory"]) ?? "other"
        name = HealthKitValidationValueParser.string(fields["name"]) ?? ""
        value = HealthKitValidationValueParser.string(fields["value"])
        unit = HealthKitValidationValueParser.string(fields["unit"])
        referenceRange = HealthKitValidationValueParser.string(fields["referenceRange"])
        status = HealthKitValidationValueParser.string(fields["status"])
        date = HealthKitValidationValueParser.string(fields["date"])
        time = HealthKitValidationValueParser.string(fields["time"])
        endDateOrTime = HealthKitValidationValueParser.string(fields["endDateOrTime"])
        sourceText = HealthKitValidationValueParser.string(fields["sourceText"])
    }

    var jsonObject: [String: Any] {
        [
            "appleHealthCategory": appleHealthCategory,
            "name": name,
            "value": value ?? NSNull(),
            "unit": unit ?? NSNull(),
            "referenceRange": referenceRange ?? NSNull(),
            "status": status ?? NSNull(),
            "date": date ?? NSNull(),
            "time": time ?? NSNull(),
            "endDateOrTime": endDateOrTime ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}
