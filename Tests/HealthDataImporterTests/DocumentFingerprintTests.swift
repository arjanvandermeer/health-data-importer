import CryptoKit
import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func documentFingerprintStreamsLengthAndSHA256WithoutChangingTheFile() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
    let data = Data(repeating: 0xA5, count: 1_048_577)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let fingerprint = try DocumentFingerprint.read(from: url)
    let expectedDigest = SHA256.hash(data: data)
        .map { String(format: "%02x", $0) }
        .joined()

    #expect(fingerprint.contentLength == Int64(data.count))
    #expect(fingerprint.sha256 == expectedDigest)
    #expect(try Data(contentsOf: url) == data)
}

@Test func documentFingerprintSupportsEmptyFiles() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
    try Data().write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let fingerprint = try DocumentFingerprint.read(from: url)

    #expect(fingerprint.contentLength == 0)
    #expect(fingerprint.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
}
