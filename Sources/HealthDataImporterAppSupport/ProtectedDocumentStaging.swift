import Foundation
import OSLog

/// Coordinates all store instances in this app process; leases last through CKAsset upload.
private final class StagingOperations: @unchecked Sendable {
    static let shared = StagingOperations()
    struct State {
        var active: Set<URL> = []
        var pendingRemoval: Set<URL> = []
    }
    private let lock = NSLock()
    private var state = State()

    func withLock<T>(_ operation: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation(&state)
    }
}

struct ProtectedDocumentStaging {
    enum Failure: Error { case unsafePath }
    let root: URL
    let fileManager: FileManager
    let protect: @Sendable (URL) throws -> Void
    let excludeFromBackup: @Sendable (URL) throws -> Void
    let remove: @Sendable (URL) throws -> Void
    let reportCleanupFailure: @Sendable () -> Void

    init(
        root: URL,
        fileManager: FileManager = .default,
        protect: @escaping @Sendable (URL) throws -> Void,
        excludeFromBackup: @escaping @Sendable (URL) throws -> Void = { url in
            var url = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        },
        remove: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        reportCleanupFailure: @escaping @Sendable () -> Void = {
            Logger(subsystem: "HealthDataImporter", category: "staging")
                .error("Temporary document cleanup failed; recovery will retry.")
        }
    ) {
        self.root = root.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(root.lastPathComponent, isDirectory: true).standardizedFileURL
        self.fileManager = fileManager
        self.protect = protect
        self.excludeFromBackup = excludeFromBackup
        self.remove = remove
        self.reportCleanupFailure = reportCleanupFailure
    }

    func prepare(source: URL, id: UUID, copy: (URL, URL) throws -> Void, now: Date = Date()) throws -> URL {
        try StagingOperations.shared.withLock { state in
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            guard try fileManager.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory,
                  source.resolvingSymlinksInPath().deletingLastPathComponent().path != root.resolvingSymlinksInPath().path else {
                throw Failure.unsafePath
            }
            try excludeFromBackup(root)
            try protect(root)
            recover(now: now, state: &state)
            let ext = source.pathExtension.lowercased()
            let safeExtension = ext.range(of: "^[a-z0-9]{1,16}$", options: .regularExpression) != nil ? ext : "bin"
            let destination = root.appendingPathComponent("\(id.uuidString).\(safeExtension)")
            guard !fileManager.fileExists(atPath: destination.path), !state.active.contains(destination) else {
                throw Failure.unsafePath
            }
            state.active.insert(destination)
            do {
                try copy(source, destination)
                guard isOwnedRegularFile(destination) else { throw Failure.unsafePath }
                try protect(destination)
                try excludeFromBackup(destination)
                return destination
            } catch {
                state.active.remove(destination)
                cleanup(destination, state: &state)
                throw error
            }
        }
    }

    func release(_ url: URL) {
        StagingOperations.shared.withLock { state in
            guard state.active.remove(url) != nil else { return }
            cleanup(url, state: &state)
        }
    }

    private func cleanup(_ url: URL, state: inout StagingOperations.State) {
        guard url.deletingLastPathComponent().path == root.path else { return }
        guard (try? fileManager.attributesOfItem(atPath: root.path)[.type]) as? FileAttributeType == .typeDirectory else {
            state.pendingRemoval.insert(url)
            reportCleanupFailure()
            return
        }
        // Removing a direct symlink removes only the link, never its target.
        do {
            if (try? fileManager.attributesOfItem(atPath: url.path)) != nil { try remove(url) }
            state.pendingRemoval.remove(url)
        } catch {
            state.pendingRemoval.insert(url)
            reportCleanupFailure()
        }
    }

    private func recover(now: Date, state: inout StagingOperations.State) {
        let pending = state.pendingRemoval.filter { $0.deletingLastPathComponent().path == root.path }
        for url in pending.prefix(100) where !state.active.contains(url) {
            cleanup(url, state: &state)
        }
        guard let entries = fileManager.enumerator(at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else { return }
        // Bound each recovery pass; files left by a terminated process age out after one day.
        for _ in 0..<200 {
            guard let url = entries.nextObject() as? URL else { break }
            let normalized = root.appendingPathComponent(url.lastPathComponent)
            guard !state.active.contains(normalized), isOwnedRegularFile(normalized),
                  let modified = try? normalized.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) >= 86_400 else { continue }
            cleanup(normalized, state: &state)
        }
    }

    private func isOwnedRegularFile(_ url: URL) -> Bool {
        guard url.deletingLastPathComponent().path == root.path,
              UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
              url.resolvingSymlinksInPath().deletingLastPathComponent().path == root.resolvingSymlinksInPath().path,
              let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeRegular
    }
}
