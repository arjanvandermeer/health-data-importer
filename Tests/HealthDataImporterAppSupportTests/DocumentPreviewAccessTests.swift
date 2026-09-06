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
    })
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
