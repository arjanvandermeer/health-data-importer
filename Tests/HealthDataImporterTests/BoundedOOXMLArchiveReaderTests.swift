import Foundation
import Testing
import ZIPFoundation
@testable import HealthDataImporterCore

struct BoundedOOXMLArchiveReaderTests {
    @Test func readsPhysicalStoredAndCompressedEntriesWithoutExtractingFiles() throws {
        let url = try archive([
            ("xl/workbook.xml", Data("<workbook/>".utf8), .none),
            ("xl/worksheets/sheet1.xml", Data(repeating: 65, count: 4_096), .deflate)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try BoundedOOXMLArchiveReader(url: url)
        #expect(try reader.entryPaths(in: url) == ["xl/workbook.xml", "xl/worksheets/sheet1.xml"])
        #expect(try reader.data(in: url, at: "xl/workbook.xml") == Data("<workbook/>".utf8))
        #expect(try reader.data(in: url, at: "xl/worksheets/sheet1.xml").count == 4_096)
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try reader.data(in: url, at: "missing") }
        try Data("changed after snapshot".utf8).write(to: url)
        #expect(try reader.data(in: url, at: "xl/workbook.xml") == Data("<workbook/>".utf8))
    }

    @Test func enforcesArchiveEntryTotalAndCountLimits() throws {
        let url = try archive([
            ("first.xml", Data(repeating: 65, count: 256), .deflate),
            ("second.xml", Data(repeating: 66, count: 256), .deflate)
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let policies: [BoundedOOXMLArchiveReader.Limits] = [
            .init(archiveBytes: 1), .init(entryBytes: 255), .init(expandedBytes: 511), .init(entries: 1)
        ]
        for policy in policies {
            #expect(throws: BoundedOOXMLArchiveReader.Failure.self) {
                try BoundedOOXMLArchiveReader(url: url, limits: policy)
            }
        }
        #expect(try BoundedOOXMLArchiveReader(url: url, limits: .init(entryBytes: 256, expandedBytes: 512, entries: 2))
            .entryPaths(in: url).count == 2)
    }

    @Test(arguments: ["../outside.xml", "/absolute.xml", "xl/../outside.xml", "xl\\outside.xml", "C:drive.xml", "xl//sheet.xml", "./sheet.xml", "xl/\nsheet.xml"])
    func rejectsUnsafeArchivePaths(path: String) throws {
        let url = try archive([(path, Data("test".utf8), .none)])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
    }

    @Test func rejectsCorruptedPayloadAndTruncatedDirectory() throws {
        let url = try archive([("entry.xml", Data("UNIQUE-PAYLOAD".utf8), .none)])
        defer { try? FileManager.default.removeItem(at: url) }
        let original = try Data(contentsOf: url)
        var corrupted = original
        let range = try #require(corrupted.range(of: Data("UNIQUE-PAYLOAD".utf8)))
        corrupted[range.lowerBound] ^= 1
        try corrupted.write(to: url)
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
        try original.dropLast(10).write(to: url)
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
        try Data("not a zip".utf8).write(to: url)
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
    }

    @Test func rejectsEncryptedEntryInsteadOfReturningPartialWorkbook() throws {
        let url = try archive([("first.xml", Data("first".utf8), .none), ("second.xml", Data("second".utf8), .none)])
        defer { try? FileManager.default.removeItem(at: url) }
        var data = try Data(contentsOf: url)
        let first = try #require(data.range(of: Data([0x50, 0x4b, 0x01, 0x02])))
        let second = try #require(data.range(of: Data([0x50, 0x4b, 0x01, 0x02]), in: first.upperBound..<data.endIndex))
        data[second.lowerBound + 8] |= 1
        try data.write(to: url)
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
    }

    @Test func rejectsDuplicatePathsAndSymlinks() throws {
        let url = try archive([("same.xml", Data("a".utf8), .none), ("same.xml", Data("b".utf8), .none)])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
        let linkURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: linkURL) }
        let zip = try Archive(url: linkURL, accessMode: .create)
        let target = Data("/tmp/outside".utf8)
        try zip.addEntry(with: "link.xml", type: .symlink, uncompressedSize: Int64(target.count)) { position, size in
            target.subdata(in: Int(position)..<Int(position) + size)
        }
        #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: linkURL) }
    }

    @Test func rejectsMultiDiskAndMismatchedCounts() throws {
        let url = try archive([("entry.xml", Data("test".utf8), .none)])
        defer { try? FileManager.default.removeItem(at: url) }
        let original = try Data(contentsOf: url)
        for field in [4, 6, 8, 10] {
            var bytes = original
            bytes[bytes.count - 22 + field] = 2
            try bytes.write(to: url)
            #expect(throws: BoundedOOXMLArchiveReader.Failure.self) { try BoundedOOXMLArchiveReader(url: url) }
        }
    }

    @Test func cancellationStopsBeforeReadingArchive() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try BoundedOOXMLArchiveReader(url: URL(fileURLWithPath: "/missing.xlsx"))
        }
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch is CancellationError { }
    }

    private func archive(_ entries: [(String, Data, CompressionMethod)]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        let archive = try Archive(url: url, accessMode: .create)
        for (path, bytes, compression) in entries {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: compression) { position, size in
                bytes.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return url
    }
}
