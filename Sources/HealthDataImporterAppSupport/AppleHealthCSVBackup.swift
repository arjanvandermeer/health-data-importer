import Foundation

public struct AppleHealthBackupArtifact: Equatable, Sendable {
    public let url: URL
    public let recordCount: Int
    public let queriedTypeCount: Int
    public let unavailableTypeCount: Int

    public init(url: URL, recordCount: Int, queriedTypeCount: Int, unavailableTypeCount: Int = 0) {
        self.url = url
        self.recordCount = recordCount
        self.queriedTypeCount = queriedTypeCount
        self.unavailableTypeCount = unavailableTypeCount
    }
}

public struct AppleHealthBackupRecord: Equatable, Sendable {
    public var kind: String
    public var sampleUUID: String
    public var typeIdentifier: String
    public var displayName: String
    public var startDate: Date
    public var endDate: Date
    public var value: String
    public var unit: String
    public var sourceName: String
    public var sourceBundleIdentifier: String
    public var sourceVersion: String
    public var deviceName: String
    public var deviceManufacturer: String
    public var deviceModel: String
    public var metadataJSONBase64: String

    public init(
        kind: String,
        sampleUUID: String = "",
        typeIdentifier: String,
        displayName: String,
        startDate: Date,
        endDate: Date,
        value: String = "",
        unit: String = "",
        sourceName: String = "",
        sourceBundleIdentifier: String = "",
        sourceVersion: String = "",
        deviceName: String = "",
        deviceManufacturer: String = "",
        deviceModel: String = "",
        metadataJSONBase64: String = ""
    ) {
        self.kind = kind
        self.sampleUUID = sampleUUID
        self.typeIdentifier = typeIdentifier
        self.displayName = displayName
        self.startDate = startDate
        self.endDate = endDate
        self.value = value
        self.unit = unit
        self.sourceName = sourceName
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.sourceVersion = sourceVersion
        self.deviceName = deviceName
        self.deviceManufacturer = deviceManufacturer
        self.deviceModel = deviceModel
        self.metadataJSONBase64 = metadataJSONBase64
    }
}

public enum AppleHealthBackupCSV {
    public static let header = [
        "record_kind", "sample_uuid", "type_identifier", "display_name", "start_date", "end_date",
        "value", "unit", "source_name", "source_bundle_identifier", "source_version",
        "device_name", "device_manufacturer", "device_model", "metadata_json_base64"
    ].joined(separator: ",") + "\r\n"

    public static func row(for record: AppleHealthBackupRecord) -> String {
        let fields = [
            protectedText(record.kind),
            record.sampleUUID,
            protectedText(record.typeIdentifier),
            protectedText(record.displayName),
            date(record.startDate),
            date(record.endDate),
            record.value,
            protectedText(record.unit),
            protectedText(record.sourceName),
            protectedText(record.sourceBundleIdentifier),
            protectedText(record.sourceVersion),
            protectedText(record.deviceName),
            protectedText(record.deviceManufacturer),
            protectedText(record.deviceModel),
            record.metadataJSONBase64
        ]
        return fields.map(escaped).joined(separator: ",") + "\r\n"
    }

    static func metadataJSONBase64(_ metadata: [String: Any]) -> String {
        guard !metadata.isEmpty,
              JSONSerialization.isValidJSONObject(jsonSafe(metadata)),
              let data = try? JSONSerialization.data(
                withJSONObject: jsonSafe(metadata),
                options: [.sortedKeys, .withoutEscapingSlashes]
              ) else {
            return ""
        }
        return data.base64EncodedString()
    }

    private static func protectedText(_ value: String) -> String {
        guard let first = value.first, "=+-@\t\r".contains(first) else {
            return value
        }
        return "'" + value
    }

    private static func escaped(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\r") || value.contains("\n") else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func date(_ value: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: value)
    }

    private static func jsonSafe(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            return dictionary.mapValues(jsonSafe)
        case let array as [Any]:
            return array.map(jsonSafe)
        case let date as Date:
            return self.date(date)
        case let data as Data:
            return data.base64EncodedString()
        case let url as URL:
            return url.absoluteString
        case let number as NSNumber:
            return number
        case let string as String:
            return string
        case is NSNull:
            return NSNull()
        default:
            return String(describing: value)
        }
    }
}

public struct AppleHealthBackupTypeSpec: Equatable, Sendable {
    public let identifier: String
    public let displayName: String
    public let kind: String
    public let unit: String
}

public enum AppleHealthBackupCatalog {
    public static let quantityTypes: [AppleHealthBackupTypeSpec] = [
        q("BodyMass", "Body Mass", "kg"), q("Height", "Height", "m"),
        q("BodyMassIndex", "Body Mass Index", "count"), q("BodyFatPercentage", "Body Fat Percentage", "%"),
        q("LeanBodyMass", "Lean Body Mass", "kg"), q("WaistCircumference", "Waist Circumference", "m"),
        q("HeartRate", "Heart Rate", "count/min"), q("RestingHeartRate", "Resting Heart Rate", "count/min"),
        q("WalkingHeartRateAverage", "Walking Heart Rate Average", "count/min"),
        q("HeartRateVariabilitySDNN", "Heart Rate Variability", "ms"),
        q("HeartRateRecoveryOneMinute", "One-Minute Heart Rate Recovery", "count/min"),
        q("AtrialFibrillationBurden", "Atrial Fibrillation Burden", "%"),
        q("OxygenSaturation", "Oxygen Saturation", "%"), q("RespiratoryRate", "Respiratory Rate", "count/min"),
        q("BloodGlucose", "Blood Glucose", "mg/dL"), q("BloodPressureSystolic", "Blood Pressure Systolic", "mmHg"),
        q("BloodPressureDiastolic", "Blood Pressure Diastolic", "mmHg"), q("BodyTemperature", "Body Temperature", "degC"),
        q("AppleSleepingWristTemperature", "Sleeping Wrist Temperature", "degC"),
        q("PeripheralPerfusionIndex", "Peripheral Perfusion Index", "%"),
        q("BloodAlcoholContent", "Blood Alcohol Content", "%"), q("ElectrodermalActivity", "Electrodermal Activity", "S"),
        q("ForcedExpiratoryVolume1", "Forced Expiratory Volume", "L"), q("ForcedVitalCapacity", "Forced Vital Capacity", "L"),
        q("PeakExpiratoryFlowRate", "Peak Expiratory Flow Rate", "L/min"), q("InhalerUsage", "Inhaler Usage", "count"),
        q("InsulinDelivery", "Insulin Delivery", "IU"), q("NumberOfTimesFallen", "Falls", "count"),
        q("StepCount", "Steps", "count"), q("FlightsClimbed", "Flights Climbed", "count"),
        q("DistanceWalkingRunning", "Walking + Running Distance", "m"), q("DistanceCycling", "Cycling Distance", "m"),
        q("DistanceWheelchair", "Wheelchair Distance", "m"), q("DistanceSwimming", "Swimming Distance", "m"),
        q("SwimmingStrokeCount", "Swimming Strokes", "count"),
        q("DistanceDownhillSnowSports", "Downhill Snow Sports Distance", "m"),
        q("ActiveEnergyBurned", "Active Energy", "kcal"), q("BasalEnergyBurned", "Resting Energy", "kcal"),
        q("AppleExerciseTime", "Exercise Time", "min"), q("AppleMoveTime", "Move Time", "min"),
        q("AppleStandTime", "Stand Time", "min"), q("TimeInDaylight", "Time in Daylight", "min"),
        q("WalkingSpeed", "Walking Speed", "m/s"), q("WalkingStepLength", "Walking Step Length", "m"),
        q("SixMinuteWalkTestDistance", "Six-Minute Walk Distance", "m"),
        q("WalkingDoubleSupportPercentage", "Walking Double Support Percentage", "%"),
        q("WalkingAsymmetryPercentage", "Walking Asymmetry Percentage", "%"),
        q("AppleWalkingSteadiness", "Walking Steadiness", "%"),
        q("StairAscentSpeed", "Stair Ascent Speed", "m/s"), q("StairDescentSpeed", "Stair Descent Speed", "m/s"),
        q("RunningSpeed", "Running Speed", "m/s"), q("RunningPower", "Running Power", "W"),
        q("RunningGroundContactTime", "Running Ground Contact Time", "ms"),
        q("RunningVerticalOscillation", "Running Vertical Oscillation", "cm"), q("RunningStrideLength", "Running Stride Length", "m"),
        q("CyclingSpeed", "Cycling Speed", "m/s"), q("CyclingPower", "Cycling Power", "W"),
        q("CyclingCadence", "Cycling Cadence", "count/min"), q("CyclingFunctionalThresholdPower", "Cycling Functional Threshold Power", "W"),
        q("UnderwaterDepth", "Underwater Depth", "m"), q("WaterTemperature", "Water Temperature", "degC"),
        q("EnvironmentalAudioExposure", "Environmental Audio Exposure", "dBASPL"),
        q("HeadphoneAudioExposure", "Headphone Audio Exposure", "dBASPL"),
        q("DietaryEnergyConsumed", "Dietary Energy", "kcal"), q("DietaryWater", "Dietary Water", "L"),
        q("DietaryCaffeine", "Dietary Caffeine", "mg"), q("DietaryProtein", "Dietary Protein", "g"),
        q("DietaryCarbohydrates", "Dietary Carbohydrates", "g"), q("DietaryFiber", "Dietary Fiber", "g"),
        q("DietarySugar", "Dietary Sugar", "g"), q("DietaryFatTotal", "Dietary Fat", "g"),
        q("DietaryFatSaturated", "Dietary Saturated Fat", "g"), q("DietaryFatMonounsaturated", "Dietary Monounsaturated Fat", "g"),
        q("DietaryFatPolyunsaturated", "Dietary Polyunsaturated Fat", "g"), q("DietaryCholesterol", "Dietary Cholesterol", "mg"),
        q("DietarySodium", "Dietary Sodium", "mg"), q("DietaryCalcium", "Dietary Calcium", "mg"),
        q("DietaryIron", "Dietary Iron", "mg"), q("DietaryPotassium", "Dietary Potassium", "mg"),
        q("DietaryMagnesium", "Dietary Magnesium", "mg"), q("DietaryPhosphorus", "Dietary Phosphorus", "mg"),
        q("DietaryZinc", "Dietary Zinc", "mg"), q("DietaryVitaminA", "Dietary Vitamin A", "mcg"),
        q("DietaryVitaminB6", "Dietary Vitamin B6", "mg"), q("DietaryVitaminB12", "Dietary Vitamin B12", "mcg"),
        q("DietaryVitaminC", "Dietary Vitamin C", "mg"), q("DietaryVitaminD", "Dietary Vitamin D", "mcg"),
        q("DietaryVitaminE", "Dietary Vitamin E", "mg"), q("DietaryVitaminK", "Dietary Vitamin K", "mcg"),
        q("DietaryThiamin", "Dietary Thiamin", "mg"), q("DietaryRiboflavin", "Dietary Riboflavin", "mg"),
        q("DietaryNiacin", "Dietary Niacin", "mg"), q("DietaryFolate", "Dietary Folate", "mcg"),
        q("DietaryBiotin", "Dietary Biotin", "mcg"), q("DietaryPantothenicAcid", "Dietary Pantothenic Acid", "mg"),
        q("DietaryIodine", "Dietary Iodine", "mcg"), q("DietarySelenium", "Dietary Selenium", "mcg"),
        q("DietaryCopper", "Dietary Copper", "mg"), q("DietaryManganese", "Dietary Manganese", "mg"),
        q("DietaryChromium", "Dietary Chromium", "mcg"), q("DietaryMolybdenum", "Dietary Molybdenum", "mcg"),
        q("DietaryChloride", "Dietary Chloride", "mg")
    ]

    public static let categoryTypes: [AppleHealthBackupTypeSpec] = [
        c("SleepAnalysis", "Sleep Analysis"), c("MindfulSession", "Mindful Session"), c("AppleStandHour", "Stand Hour"),
        c("LowCardioFitnessEvent", "Low Cardio Fitness Event"), c("AppleWalkingSteadinessEvent", "Walking Steadiness Event"),
        c("MenstrualFlow", "Menstrual Flow"), c("IntermenstrualBleeding", "Spotting"),
        c("InfrequentMenstrualCycles", "Infrequent Menstrual Cycles"), c("IrregularMenstrualCycles", "Irregular Menstrual Cycles"),
        c("PersistentIntermenstrualBleeding", "Persistent Intermenstrual Bleeding"), c("ProlongedMenstrualPeriods", "Prolonged Menstrual Periods"),
        c("CervicalMucusQuality", "Cervical Mucus Quality"), c("OvulationTestResult", "Ovulation Test Result"),
        c("ProgesteroneTestResult", "Progesterone Test Result"), c("PregnancyTestResult", "Pregnancy Test Result"),
        c("SexualActivity", "Sexual Activity"), c("Contraceptive", "Contraceptive"), c("Pregnancy", "Pregnancy"), c("Lactation", "Lactation"),
        c("HighHeartRateEvent", "High Heart Rate Event"), c("LowHeartRateEvent", "Low Heart Rate Event"),
        c("IrregularHeartRhythmEvent", "Irregular Rhythm Event"),
        c("EnvironmentalAudioExposureEvent", "Environmental Audio Exposure Event"), c("HeadphoneAudioExposureEvent", "Headphone Audio Exposure Event"),
        c("HandwashingEvent", "Handwashing"), c("ToothbrushingEvent", "Toothbrushing"),
        c("AbdominalCramps", "Abdominal Cramps"), c("Acne", "Acne"), c("AppetiteChanges", "Appetite Changes"),
        c("BladderIncontinence", "Bladder Incontinence"), c("Bloating", "Bloating"), c("BreastPain", "Breast Pain"),
        c("ChestTightnessOrPain", "Chest Tightness or Pain"), c("Chills", "Chills"), c("Constipation", "Constipation"),
        c("Coughing", "Coughing"), c("Diarrhea", "Diarrhea"), c("Dizziness", "Dizziness"), c("DrySkin", "Dry Skin"),
        c("Fainting", "Fainting"), c("Fatigue", "Fatigue"), c("Fever", "Fever"), c("GeneralizedBodyAche", "Generalized Body Ache"),
        c("HairLoss", "Hair Loss"), c("Headache", "Headache"), c("Heartburn", "Heartburn"), c("HotFlashes", "Hot Flashes"),
        c("LossOfSmell", "Loss of Smell"), c("LossOfTaste", "Loss of Taste"), c("LowerBackPain", "Lower Back Pain"),
        c("MemoryLapse", "Memory Lapse"), c("MoodChanges", "Mood Changes"), c("Nausea", "Nausea"), c("NightSweats", "Night Sweats"),
        c("PelvicPain", "Pelvic Pain"), c("RapidPoundingOrFlutteringHeartbeat", "Rapid or Pounding Heartbeat"),
        c("RunnyNose", "Runny Nose"), c("ShortnessOfBreath", "Shortness of Breath"), c("SinusCongestion", "Sinus Congestion"),
        c("SkippedHeartbeat", "Skipped Heartbeat"), c("SleepChanges", "Sleep Changes"), c("SoreThroat", "Sore Throat"),
        c("VaginalDryness", "Vaginal Dryness"), c("Vomiting", "Vomiting"), c("Wheezing", "Wheezing")
    ]

    private static func q(_ suffix: String, _ name: String, _ unit: String) -> AppleHealthBackupTypeSpec {
        AppleHealthBackupTypeSpec(identifier: "HKQuantityTypeIdentifier" + suffix, displayName: name, kind: "quantity", unit: unit)
    }

    private static func c(_ suffix: String, _ name: String) -> AppleHealthBackupTypeSpec {
        AppleHealthBackupTypeSpec(identifier: "HKCategoryTypeIdentifier" + suffix, displayName: name, kind: "category", unit: "")
    }
}

public enum AppleHealthBackupAuthorizationPolicy {
    public static let prohibitedReadTypeIdentifiers: Set<String> = [
        "HKCorrelationTypeIdentifierBloodPressure",
        "HKCorrelationTypeIdentifierFood"
    ]

    public static func shouldRequestReadAuthorization(for typeIdentifier: String) -> Bool {
        !prohibitedReadTypeIdentifiers.contains(typeIdentifier)
    }
}

public enum AppleHealthBackupAccessFailure: Equatable, Sendable {
    case authorizationDenied
    case authorizationNotDetermined
    case healthDataRestricted
    case other
}

public enum AppleHealthBackupAccessPolicy {
    public static func shouldContinueExport(after failure: AppleHealthBackupAccessFailure) -> Bool {
        switch failure {
        case .authorizationDenied, .authorizationNotDetermined, .healthDataRestricted:
            true
        case .other:
            false
        }
    }
}

#if canImport(HealthKit) && os(iOS)
import HealthKit

@MainActor
public final class AppleHealthCSVBackupExporter {
    private let healthStore: HKHealthStore
    private let fileManager: FileManager
    private let pageSize = 5_000

    public init(healthStore: HKHealthStore = HKHealthStore(), fileManager: FileManager = .default) {
        self.healthStore = healthStore
        self.fileManager = fileManager
    }

    public func export() async throws -> AppleHealthBackupArtifact {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw AppleHealthBackupError.healthDataUnavailable
        }
        let definitions = Self.supportedTypes
        let readTypes = Set(definitions.lazy
            .filter { AppleHealthBackupAuthorizationPolicy.shouldRequestReadAuthorization(for: $0.type.identifier) }
            .map(\.type))
        do {
            try await healthStore.requestAuthorization(toShare: [], read: readTypes)
        } catch {
            guard AppleHealthBackupAccessPolicy.shouldContinueExport(after: Self.accessFailure(from: error)) else {
                throw error
            }
        }

        let url = try makeTemporaryURL()
        guard fileManager.createFile(
            atPath: url.path,
            contents: Data(AppleHealthBackupCSV.header.utf8),
            attributes: [.protectionKey: FileProtectionType.complete]
        ) else {
            throw AppleHealthBackupError.couldNotCreateFile
        }

        do {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var protectedURL = url
            try protectedURL.setResourceValues(resourceValues)
            let handle = try FileHandle(forWritingTo: protectedURL)
            defer { try? handle.close() }
            try handle.seekToEnd()

            var count = 0
            var unavailableTypeCount = 0
            for definition in definitions {
                do {
                    var anchor: HKQueryAnchor?
                    while true {
                        try Task.checkCancellation()
                        let page = try await samples(of: definition.type, after: anchor)
                        for sample in page.samples {
                            let record = record(from: sample, definition: definition)
                            try handle.write(contentsOf: Data(AppleHealthBackupCSV.row(for: record).utf8))
                            count += 1
                        }
                        guard page.samples.count == pageSize, page.anchor != nil else { break }
                        anchor = page.anchor
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard AppleHealthBackupAccessPolicy.shouldContinueExport(after: Self.accessFailure(from: error)) else {
                        throw error
                    }
                    unavailableTypeCount += 1
                }
            }
            try handle.synchronize()
            return AppleHealthBackupArtifact(
                url: protectedURL,
                recordCount: count,
                queriedTypeCount: definitions.count,
                unavailableTypeCount: unavailableTypeCount
            )
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
    }

    public func removeTemporaryExport(at url: URL) {
        let temporaryDirectory = fileManager.temporaryDirectory.standardizedFileURL
        let parent = url.standardizedFileURL.deletingLastPathComponent()
        guard parent.deletingLastPathComponent() == temporaryDirectory,
              parent.lastPathComponent.hasPrefix("HealthImporter-AppleHealthBackup-") else {
            return
        }
        try? fileManager.removeItem(at: parent)
    }

    private func makeTemporaryURL() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let directory = fileManager.temporaryDirectory.appendingPathComponent(
            "HealthImporter-AppleHealthBackup-\(UUID().uuidString)", isDirectory: true
        )
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.complete
        ])
        return directory.appendingPathComponent("apple-health-\(formatter.string(from: Date())).csv")
    }

    private func samples(of type: HKSampleType, after anchor: HKQueryAnchor?) async throws -> (samples: [HKSample], anchor: HKQueryAnchor?) {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(
                type: type,
                predicate: nil,
                anchor: anchor,
                limit: pageSize
            ) { _, samples, _, newAnchor, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (samples ?? [], newAnchor))
                }
            }
            healthStore.execute(query)
        }
    }

    private func record(from sample: HKSample, definition: TypeDefinition) -> AppleHealthBackupRecord {
        let valueAndUnit: (String, String)
        if let quantity = sample as? HKQuantitySample, let unit = definition.unit {
            valueAndUnit = (String(format: "%.15g", quantity.quantity.doubleValue(for: unit)), definition.unitLabel)
        } else if let category = sample as? HKCategorySample {
            valueAndUnit = (String(category.value), "category-code")
        } else if let workout = sample as? HKWorkout {
            valueAndUnit = (String(workout.workoutActivityType.rawValue), "workout-activity-code")
        } else if let correlation = sample as? HKCorrelation {
            valueAndUnit = (String(correlation.objects.count), "component-count")
        } else {
            valueAndUnit = ("", "")
        }
        let source = sample.sourceRevision
        let device = sample.device
        return AppleHealthBackupRecord(
            kind: definition.kind,
            sampleUUID: sample.uuid.uuidString,
            typeIdentifier: definition.type.identifier,
            displayName: definition.displayName,
            startDate: sample.startDate,
            endDate: sample.endDate,
            value: valueAndUnit.0,
            unit: valueAndUnit.1,
            sourceName: source.source.name,
            sourceBundleIdentifier: source.source.bundleIdentifier,
            sourceVersion: source.version ?? "",
            deviceName: device?.name ?? "",
            deviceManufacturer: device?.manufacturer ?? "",
            deviceModel: device?.model ?? "",
            metadataJSONBase64: AppleHealthBackupCSV.metadataJSONBase64(augmentedMetadata(for: sample))
        )
    }

    private func augmentedMetadata(for sample: HKSample) -> [String: Any] {
        var metadata = sample.metadata ?? [:]
        if let workout = sample as? HKWorkout {
            metadata["healthImporterBackup.workoutDurationSeconds"] = workout.duration
            metadata["healthImporterBackup.totalEnergyBurned"] = workout.totalEnergyBurned?.description
            metadata["healthImporterBackup.totalDistance"] = workout.totalDistance?.description
            metadata["healthImporterBackup.totalSwimmingStrokeCount"] = workout.totalSwimmingStrokeCount?.description
        }
        if let correlation = sample as? HKCorrelation {
            metadata["healthImporterBackup.correlationObjectUUIDs"] = correlation.objects
                .map(\.uuid.uuidString)
                .sorted()
        }
        return metadata
    }

    private static func accessFailure(from error: Error) -> AppleHealthBackupAccessFailure {
        let nsError = error as NSError
        guard nsError.domain == HKErrorDomain,
              let code = HKError.Code(rawValue: nsError.code) else {
            return .other
        }
        switch code {
        case .errorAuthorizationDenied:
            return .authorizationDenied
        case .errorAuthorizationNotDetermined:
            return .authorizationNotDetermined
        case .errorHealthDataRestricted:
            return .healthDataRestricted
        default:
            return .other
        }
    }

    private struct TypeDefinition {
        let type: HKSampleType
        let displayName: String
        let kind: String
        let unit: HKUnit?
        let unitLabel: String
    }

    private static var supportedTypes: [TypeDefinition] {
        var result: [TypeDefinition] = []
        for spec in AppleHealthBackupCatalog.quantityTypes {
            let id = HKQuantityTypeIdentifier(rawValue: spec.identifier)
            if let type = HKObjectType.quantityType(forIdentifier: id) {
                result.append(TypeDefinition(type: type, displayName: spec.displayName, kind: spec.kind, unit: HKUnit(from: spec.unit), unitLabel: spec.unit))
            }
        }
        for spec in AppleHealthBackupCatalog.categoryTypes {
            let id = HKCategoryTypeIdentifier(rawValue: spec.identifier)
            if let type = HKObjectType.categoryType(forIdentifier: id) {
                result.append(TypeDefinition(type: type, displayName: spec.displayName, kind: spec.kind, unit: nil, unitLabel: ""))
            }
        }
        result.append(TypeDefinition(type: HKObjectType.workoutType(), displayName: "Workout", kind: "workout", unit: nil, unitLabel: ""))
        let correlationID = HKCorrelationTypeIdentifier(rawValue: "HKCorrelationTypeIdentifierBloodPressure")
        if let type = HKObjectType.correlationType(forIdentifier: correlationID) {
            result.append(TypeDefinition(type: type, displayName: "Blood Pressure", kind: "correlation", unit: nil, unitLabel: ""))
        }
        let foodID = HKCorrelationTypeIdentifier(rawValue: "HKCorrelationTypeIdentifierFood")
        if let type = HKObjectType.correlationType(forIdentifier: foodID) {
            result.append(TypeDefinition(type: type, displayName: "Food", kind: "correlation", unit: nil, unitLabel: ""))
        }
        return result
    }
}

public enum AppleHealthBackupError: LocalizedError {
    case healthDataUnavailable
    case couldNotCreateFile

    public var errorDescription: String? {
        switch self {
        case .healthDataUnavailable:
            "Apple Health data is unavailable on this device."
        case .couldNotCreateFile:
            "The protected CSV file could not be created."
        }
    }
}
#endif
