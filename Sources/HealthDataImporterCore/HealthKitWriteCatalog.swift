import Foundation

public enum HealthKitWriteValueKind: Hashable, Sendable {
    case quantity
    case bloodPressure
}

public struct HealthKitWriteMapping: Hashable, Sendable {
    public let healthKitIdentifier: String
    public let canonicalUnit: String
    public let valueKind: HealthKitWriteValueKind
    public let componentIdentifiers: [String]

    init(mapping: HealthKitMetricMapping) {
        healthKitIdentifier = mapping.healthKitIdentifier
        canonicalUnit = mapping.canonicalUnit
        switch mapping.valueDefinition {
        case .scalar:
            valueKind = .quantity
            componentIdentifiers = []
        case .bloodPressure(let systolic, let diastolic):
            valueKind = .bloodPressure
            componentIdentifiers = [systolic.healthKitIdentifier, diastolic.healthKitIdentifier]
        }
    }
}

public enum HealthKitWriteCatalog {
    public static func mapping(forHealthKitIdentifier identifier: String) throws -> HealthKitWriteMapping? {
        let catalog = try HealthKitMetricCatalog.load()
        return catalog.mappings
            .first { $0.healthKitIdentifier == identifier }
            .map(HealthKitWriteMapping.init(mapping:))
    }
}
