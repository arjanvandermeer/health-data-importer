import Foundation
import Testing
@testable import HealthDataImporterAppSupport

private enum StagingTestFailure: Error { case injected }

private final class StagingTestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func record(_ value: String) { lock.lock(); defer { lock.unlock() }; entries.append(value) }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return entries }
}

private func stagingFixture() throws -> (URL, URL, URL) {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let source = parent.appendingPathComponent("fictional.pdf")
    try Data("fictional report".utf8).write(to: source)
    return (parent, parent.appendingPathComponent("staging"), source)
}

@Test func stagingExcludesNewAndExistingDirectoriesBeforeCopyAndProtectsFiles() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let log = StagingTestLog()
    let staging = ProtectedDocumentStaging(root: root, protect: { log.record($0.lastPathComponent) })
    for _ in 0..<2 {
        let url = try staging.prepare(source: source, id: UUID()) { source, destination in
            #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            #expect(log.values.last == "staging")
            try FileManager.default.copyItem(at: source, to: destination)
        }
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(log.values.last == url.lastPathComponent)
        #expect(try Data(contentsOf: url) == Data(contentsOf: source))
        staging.release(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test(arguments: ["copy", "protection", "backup"])
func stagingCleansPartialFilesWithoutMaskingPreparationErrors(stage: String) throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let staging = ProtectedDocumentStaging(root: root, protect: { url in
        if stage == "protection", url.pathExtension == "pdf" { throw StagingTestFailure.injected }
    }, excludeFromBackup: { url in
        if stage == "backup", url.pathExtension == "pdf" { throw StagingTestFailure.injected }
    })
    #expect(throws: StagingTestFailure.self) {
        try staging.prepare(source: source, id: UUID()) { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
            if stage == "copy" { throw StagingTestFailure.injected }
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    #expect(try String(contentsOf: source, encoding: .utf8) == "fictional report")
}

@Test func stagingFailsBeforeCopyWhenDirectoryProtectionOrBackupExclusionFails() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    for protection in [false, true] {
        let staging = ProtectedDocumentStaging(root: root, protect: { _ in
            if protection { throw StagingTestFailure.injected }
        }, excludeFromBackup: { _ in
            if !protection { throw StagingTestFailure.injected }
        })
        #expect(throws: StagingTestFailure.self) {
            try staging.prepare(source: source, id: UUID()) { _, _ in Issue.record("Copy must not start") }
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func stagingRecoveryPreservesActiveFilesAcrossInstancesAndRecentFiles() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let staging = ProtectedDocumentStaging(root: root, protect: { _ in })
    let active = try staging.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    defer { staging.release(active) }
    let abandoned = root.appendingPathComponent("\(UUID().uuidString).pdf")
    let recent = root.appendingPathComponent("\(UUID().uuidString).pdf")
    let unrelated = root.appendingPathComponent("keep.txt")
    for url in [abandoned, recent, unrelated] { try Data("fixture".utf8).write(to: url) }
    for url in [active, abandoned, unrelated] {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: url.path)
    }
    let other = ProtectedDocumentStaging(root: root, protect: { _ in })
    let next = try other.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    other.release(next)
    #expect(!FileManager.default.fileExists(atPath: abandoned.path))
    for url in [active, recent, unrelated, source] { #expect(FileManager.default.fileExists(atPath: url.path)) }
}

@Test func stagingRemovalFailureIsRetriedAndDoesNotMaskOriginalError() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let log = StagingTestLog()
    let staging = ProtectedDocumentStaging(root: root, protect: { _ in }, remove: { _ in
        throw StagingTestFailure.injected
    }, reportCleanupFailure: { log.record("cleanup-failed") })
    #expect(throws: StagingTestFailure.self) {
        try staging.prepare(source: source, id: UUID()) { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
            throw StagingTestFailure.injected
        }
    }
    #expect(log.values == ["cleanup-failed"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    let recovery = ProtectedDocumentStaging(root: root, protect: { _ in })
    let next = try recovery.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    recovery.release(next)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func stagingRejectsSymlinksAndNeverDeletesTheSourceOrOutsideFiles() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let staging = ProtectedDocumentStaging(root: root, protect: { _ in })
    try FileManager.default.createSymbolicLink(at: root, withDestinationURL: parent)
    #expect(throws: ProtectedDocumentStaging.Failure.self) {
        try staging.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    }
    try FileManager.default.removeItem(at: root)
    #expect(throws: ProtectedDocumentStaging.Failure.self) {
        try staging.prepare(source: source, id: UUID()) { source, destination in
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
        }
    }
    staging.release(source)
    #expect(try String(contentsOf: source, encoding: .utf8) == "fictional report")
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func stagingRecoveryIsBoundedAndMakesProgressAcrossRuns() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for _ in 0..<205 {
        let file = root.appendingPathComponent("\(UUID().uuidString).pdf")
        try Data().write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file.path)
    }
    let staging = ProtectedDocumentStaging(root: root, protect: { _ in })
    let first = try staging.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    staging.release(first)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count >= 5)
    let second = try staging.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    staging.release(second)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func stagingRejectsCollisionsAndSourcesInsideItsOwnRecoveryDirectory() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let staging = ProtectedDocumentStaging(root: root, protect: { _ in })
    let id = UUID()
    let first = try staging.prepare(source: source, id: id, copy: FileManager.default.copyItem)
    defer { staging.release(first) }
    #expect(throws: ProtectedDocumentStaging.Failure.self) {
        try staging.prepare(source: source, id: id, copy: FileManager.default.copyItem)
    }
    #expect(throws: ProtectedDocumentStaging.Failure.self) {
        try staging.prepare(source: first, id: UUID(), copy: FileManager.default.copyItem)
    }
    #expect(try Data(contentsOf: first) == Data(contentsOf: source))
}

@Test func stagingReleaseRefusesReplacedRootAndRecoversAfterItIsRestored() throws {
    let (parent, root, source) = try stagingFixture()
    defer { try? FileManager.default.removeItem(at: parent) }
    let log = StagingTestLog()
    let staging = ProtectedDocumentStaging(root: root, protect: { _ in },
        reportCleanupFailure: { log.record("cleanup-failed") })
    let staged = try staging.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    let moved = parent.appendingPathComponent("saved-root")
    let outside = parent.appendingPathComponent(staged.lastPathComponent)
    try Data("do not delete".utf8).write(to: outside)
    try FileManager.default.moveItem(at: root, to: moved)
    try FileManager.default.createSymbolicLink(at: root, withDestinationURL: parent)
    staging.release(staged)
    #expect(log.values == ["cleanup-failed"])
    #expect(try String(contentsOf: outside, encoding: .utf8) == "do not delete")
    try FileManager.default.removeItem(at: root)
    try FileManager.default.moveItem(at: moved, to: root)
    let next = try staging.prepare(source: source, id: UUID(), copy: FileManager.default.copyItem)
    staging.release(next)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}
