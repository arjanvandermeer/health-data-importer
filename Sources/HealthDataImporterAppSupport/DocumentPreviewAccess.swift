import Foundation

/// Owns the single security scope associated with the currently presented original.
@MainActor
public final class DocumentPreviewAccess {
    private var activeURL: URL?
    private let start: (URL) -> Bool
    private let stop: (URL) -> Void

    public init(
        start: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stop: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.start = start
        self.stop = stop
    }

    public func open(_ url: URL) {
        close()
        activeURL = start(url) ? url : nil
    }

    public func close() {
        if let activeURL { stop(activeURL) }
        activeURL = nil
    }
}
