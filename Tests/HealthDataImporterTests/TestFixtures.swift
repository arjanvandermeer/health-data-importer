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
}
