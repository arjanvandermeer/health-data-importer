import Foundation
import ZIPFoundation

/// Takes a bounded, immutable snapshot so every worksheet is read from the same archive.
struct BoundedOOXMLArchiveReader: OOXMLArchiveReading {
    struct Limits: Sendable {
        var archiveBytes = 16 * 1_024 * 1_024
        var entryBytes = 8 * 1_024 * 1_024
        var expandedBytes = 32 * 1_024 * 1_024
        var entries = 1_000
    }

    enum Failure: Error {
        case invalidArchive, limitExceeded, invalidEntry, checksumMismatch, missingEntry
    }

    private let contents: [String: Data]

    init(url: URL, limits: Limits = Limits()) throws {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: 64 * 1_024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= limits.archiveBytes - bytes.count else { throw Failure.limitExceeded }
            bytes.append(chunk)
        }
        let expectedCount = try Self.entryCount(in: bytes)
        guard expectedCount > 0, expectedCount <= limits.entries else { throw Failure.limitExceeded }
        let archive = try Archive(data: bytes, accessMode: .read)
        var contents: [String: Data] = [:]
        var paths: Set<String> = []
        var total = 0
        for entry in archive {
            try Task.checkCancellation()
            guard paths.count < expectedCount, paths.insert(entry.path).inserted,
                  Self.isSafePath(entry.path), entry.type != .symlink else { throw Failure.invalidEntry }
            guard entry.uncompressedSize <= UInt64(max(0, limits.entryBytes)),
                  entry.uncompressedSize <= UInt64(max(0, limits.expandedBytes - total)) else {
                throw Failure.limitExceeded
            }
            var data = Data()
            let checksum = try archive.extract(entry, bufferSize: 32 * 1_024) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= limits.entryBytes - data.count,
                      chunk.count <= limits.expandedBytes - total else { throw Failure.limitExceeded }
                data.append(chunk)
                total += chunk.count
            }
            guard UInt64(data.count) == entry.uncompressedSize else { throw Failure.invalidEntry }
            guard checksum == entry.checksum else { throw Failure.checksumMismatch }
            if entry.type == .file { contents[entry.path] = data }
        }
        // ZIPFoundation stops iteration on unsupported/encrypted or malformed entries.
        guard paths.count == expectedCount else { throw Failure.invalidArchive }
        self.contents = contents
    }

    func entryPaths(in archiveURL: URL) throws -> [String] {
        try Task.checkCancellation()
        return contents.keys.sorted()
    }

    func data(in archiveURL: URL, at path: String) throws -> Data {
        try Task.checkCancellation()
        guard let data = contents[path] else { throw Failure.missingEntry }
        return data
    }

    private static func isSafePath(_ path: String) -> Bool {
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        return pieces.enumerated().allSatisfy { index, piece in
            piece != "." && piece != ".." && (!piece.isEmpty || index == pieces.count - 1)
        }
    }

    /// Restrict small document archives to single-disk ZIP32, and validate iterator completeness.
    private static func entryCount(in bytes: Data) throws -> Int {
        guard bytes.count >= 22 else { throw Failure.invalidArchive }
        func word(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        for offset in stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1) {
            guard bytes[offset..<offset + 4].elementsEqual([0x50, 0x4b, 0x05, 0x06]),
                  offset + 22 + word(offset + 20) == bytes.count else { continue }
            let count = word(offset + 10)
            guard word(offset + 4) == 0, word(offset + 6) == 0,
                  word(offset + 8) == count, count != 65_535 else { throw Failure.invalidArchive }
            return count
        }
        throw Failure.invalidArchive
    }
}
