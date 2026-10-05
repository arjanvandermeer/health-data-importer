import Foundation

/// Owns the single security scope associated with the currently presented original.
@MainActor
public final class DocumentPreviewAccess {
    private var activeURL: URL?
    private let start: (URL) -> Bool
    private let stop: (URL) -> Void
    private let canRead: (URL) -> Bool

    public init(
        start: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stop: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() },
        canRead: @escaping (URL) -> Bool = { FileManager.default.isReadableFile(atPath: $0.path) }
    ) {
        self.start = start
        self.stop = stop
        self.canRead = canRead
    }

    @discardableResult
    public func open(_ url: URL) -> Bool {
        close()
        activeURL = start(url) ? url : nil
        guard canRead(url) else {
            close()
            return false
        }
        return true
    }

    public func close() {
        if let activeURL { stop(activeURL) }
        activeURL = nil
    }
}
