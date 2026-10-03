import Foundation

public struct SampleFileInstallResult: Equatable, Sendable {
    public let installedFileNames: [String]
    public let destinationDirectory: URL

    public var installedCount: Int { installedFileNames.count }

    public init(installedFileNames: [String], destinationDirectory: URL) {
        self.installedFileNames = installedFileNames
        self.destinationDirectory = destinationDirectory
    }
}

public enum SampleFileInstallerError: LocalizedError, Equatable, Sendable {
    case bundledSamplesUnavailable
    case noSupportedSamples

    public var errorDescription: String? {
        switch self {
        case .bundledSamplesUnavailable:
            "The bundled sample files are unavailable. Reinstall the app and try again."
        case .noSupportedSamples:
            "No sample PDF, HTML or XLSX files were found in this version of the app."
        }
    }
}

public struct SampleFileInstaller {
    public static let directoryName = "Health Importer Samples"

    private let sourceDirectory: URL
    private let destinationDirectory: URL
    private let fileManager: FileManager

    public init(
        sourceDirectory: URL,
        destinationDirectory: URL,
        fileManager: FileManager = .default
    ) {
        self.sourceDirectory = sourceDirectory.standardizedFileURL
        self.destinationDirectory = destinationDirectory.standardizedFileURL
        self.fileManager = fileManager
    }

    public static func live(
        bundle: Bundle = .main,
        fileManager: FileManager = .default,
        documentsDirectory: URL? = nil
    ) throws -> SampleFileInstaller {
        guard let resourceURL = bundle.resourceURL else {
            throw SampleFileInstallerError.bundledSamplesUnavailable
        }
        let sourceDirectory = resourceURL.appendingPathComponent("Samples", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw SampleFileInstallerError.bundledSamplesUnavailable
        }

        let resolvedDocumentsDirectory: URL
        if let documentsDirectory {
            resolvedDocumentsDirectory = documentsDirectory
        } else {
            resolvedDocumentsDirectory = try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }
        return SampleFileInstaller(
            sourceDirectory: sourceDirectory,
            destinationDirectory: resolvedDocumentsDirectory.appendingPathComponent(directoryName, isDirectory: true),
            fileManager: fileManager
        )
    }

    public func install() throws -> SampleFileInstallResult {
        let samples = try supportedSamples()
        guard !samples.isEmpty else {
            throw SampleFileInstallerError.noSupportedSamples
        }

        let parentDirectory = destinationDirectory.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let stagingDirectory = parentDirectory.appendingPathComponent(
            ".\(Self.directoryName)-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        do {
            for sample in samples {
                let destination = stagingDirectory.appendingPathComponent(
                    sample.lastPathComponent,
                    isDirectory: false
                )
                try fileManager.copyItem(at: sample, to: destination)
                try protectLocalFile(at: destination)
            }
            try excludeFromBackup(stagingDirectory)

            if fileManager.fileExists(atPath: destinationDirectory.path) {
                _ = try fileManager.replaceItemAt(
                    destinationDirectory,
                    withItemAt: stagingDirectory,
                    backupItemName: nil,
                    options: []
                )
            } else {
                try fileManager.moveItem(at: stagingDirectory, to: destinationDirectory)
            }
            try excludeFromBackup(destinationDirectory)
        } catch {
            try? fileManager.removeItem(at: stagingDirectory)
            throw error
        }

        return SampleFileInstallResult(
            installedFileNames: samples.map(\.lastPathComponent),
            destinationDirectory: destinationDirectory
        )
    }

    private func supportedSamples() throws -> [URL] {
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        return try fileManager.contentsOfDirectory(
            at: sourceDirectory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        )
        .filter { url in
            guard ["pdf", "html", "htm", "xlsx"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: resourceKeys) else {
                return false
            }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func protectLocalFile(at url: URL) throws {
#if os(iOS)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
#endif
        try excludeFromBackup(url)
    }

    private func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }
}
