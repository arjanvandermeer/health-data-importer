import Foundation
import Testing
@testable import HealthDataImporterAppSupport

@MainActor
@Test func replacingOrRepeatingOriginalPreviewBalancesEveryGrantedScope() {
    let first = URL(fileURLWithPath: "/tmp/first.pdf")
    let second = URL(fileURLWithPath: "/tmp/second.pdf")
    let denied = URL(fileURLWithPath: "/tmp/denied.pdf")
    var active: [URL] = []
    var stopped: [URL] = []
    let access = DocumentPreviewAccess(start: { url in
        if url == denied { return false }
        active.append(url)
        return true
    }, stop: { url in
        stopped.append(url)
        active.remove(at: active.firstIndex(of: url)!)
    }, canRead: { $0 != denied })
    access.open(first)
    access.open(first)
    #expect(active == [first])
    access.open(second)
    #expect(active == [second])
    access.open(denied)
    #expect(active.isEmpty)
    access.close()
    access.close()
    #expect(stopped == [first, first, second])
    access.open(first)
    access.close()
    #expect(active.isEmpty)
    #expect(stopped == [first, first, second, first])
}

@MainActor
@Test func unavailableOriginalReleasesScopeAndCanBeRetried() {
    let url = URL(fileURLWithPath: "/tmp/report.pdf")
    var readable = false
    var starts = 0
    var stops = 0
    let access = DocumentPreviewAccess(start: { _ in starts += 1; return true },
                                      stop: { _ in stops += 1 }, canRead: { _ in readable })
    #expect(!access.open(url))
    #expect(starts == 1 && stops == 1)
    readable = true
    #expect(access.open(url))
    #expect(starts == 2 && stops == 1)
    access.close()
    access.close()
    #expect(stops == 2)
}

@MainActor
@Test func sandboxOriginalNeedsNoGrantedSecurityScope() {
    var stops = 0
    let access = DocumentPreviewAccess(start: { _ in false }, stop: { _ in stops += 1 }, canRead: { _ in true })
    #expect(access.open(URL(fileURLWithPath: "/tmp/local.pdf")))
    access.close()
    #expect(stops == 0)
}

@MainActor
@Test func originalPreviewChecksTheActualSourceFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
    try Data("<p>Original report</p>".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let access = DocumentPreviewAccess()
    #expect(access.open(url))
    access.close()
    #expect(String(decoding: try Data(contentsOf: url), as: UTF8.self) == "<p>Original report</p>")
    try FileManager.default.removeItem(at: url)
    #expect(!access.open(url))
    access.close()
}
