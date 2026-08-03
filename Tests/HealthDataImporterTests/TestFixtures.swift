import Foundation

enum TestFixtures {
    static func sampleURL(_ fileName: String, filePath: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Samples")
            .appendingPathComponent(fileName)
    }

    static func sampleExpectation(
        _ fileName: String,
        filePath: StaticString = #filePath
    ) throws -> SampleExpectation {
        let data = try Data(contentsOf: sampleURL(fileName, filePath: filePath))
        return try JSONDecoder().decode(SampleExpectation.self, from: data)
    }
}

struct SampleExpectation: Decodable {
    let document: String
    let primaryDate: String
    let patient: Patient
    let clinicianName: String
    let organizationName: String
    let requiredAccepted: [Observation]
    let requiredRejected: [Observation]
    let requiredUnsupported: [Observation]

    struct Patient: Decodable {
        let name: String
        let dateOfBirth: String
    }

    struct Observation: Decodable {
        let name: String
        let value: String
        let unit: String
        let appleHealthCategory: String
        let appleHealthKey: String?
        let sourceText: String
        let reasonContains: String?
    }

    var requiredObservations: [Observation] {
        requiredAccepted + requiredRejected + requiredUnsupported
    }
}
