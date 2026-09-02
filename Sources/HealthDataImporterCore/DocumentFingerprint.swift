import CryptoKit
import Foundation

public struct DocumentFingerprint: Codable, Hashable, Sendable {
    public let contentLength: Int64
    public let sha256: String

    public init(contentLength: Int64, sha256: String) {
        self.contentLength = contentLength
        self.sha256 = sha256
    }

    public static func read(from url: URL) throws -> Self {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        var contentLength: Int64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            let (nextLength, overflow) = contentLength.addingReportingOverflow(Int64(chunk.count))
            guard !overflow else {
                throw CocoaError(.fileReadTooLarge)
            }
            contentLength = nextLength
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return Self(contentLength: contentLength, sha256: digest)
    }
}
