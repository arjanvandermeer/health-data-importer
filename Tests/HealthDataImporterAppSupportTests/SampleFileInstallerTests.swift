import Foundation
import Testing
@testable import HealthDataImporterAppSupport

@Test func sampleInstallerCopiesEveryPDFWithItsOriginalNameAndBytes() throws {
    let fixture = try SampleInstallerFixture()
    defer { fixture.remove() }
    try fixture.writeSource("first.pdf", bytes: [0x25, 0x50, 0x44, 0x46, 0x01])
    try fixture.writeSource("second.PDF", bytes: [0x25, 0x50, 0x44, 0x46, 0x02])
    try fixture.writeSource("expectation.json", bytes: [0x7B, 0x7D])

    let result = try fixture.installer.install()

    #expect(result.installedFileNames == ["first.pdf", "second.PDF"])
    #expect(result.installedCount == 2)
    #expect(try Data(contentsOf: result.destinationDirectory.appendingPathComponent("first.pdf")) == Data([0x25, 0x50, 0x44, 0x46, 0x01]))
    #expect(try Data(contentsOf: result.destinationDirectory.appendingPathComponent("second.PDF")) == Data([0x25, 0x50, 0x44, 0x46, 0x02]))
    #expect(!FileManager.default.fileExists(atPath: result.destinationDirectory.appendingPathComponent("expectation.json").path))
}

@Test func addingAnotherPDFRequiresNoInstallerConfigurationChange() throws {
    let fixture = try SampleInstallerFixture()
    defer { fixture.remove() }
    try fixture.writeSource("one.pdf", bytes: [1])
    #expect(try fixture.installer.install().installedFileNames == ["one.pdf"])

    try fixture.writeSource("newly-added.pdf", bytes: [2])
    let result = try fixture.installer.install()

    #expect(result.installedFileNames == ["newly-added.pdf", "one.pdf"])
    #expect(try fixture.installedNames() == ["newly-added.pdf", "one.pdf"])
}

@Test func reinstallReplacesChangedFilesWithoutCreatingDuplicates() throws {
    let fixture = try SampleInstallerFixture()
    defer { fixture.remove() }
    try fixture.writeSource("sample.pdf", bytes: [1, 2, 3])
    _ = try fixture.installer.install()

    try fixture.writeSource("sample.pdf", bytes: [4, 5, 6])
    let result = try fixture.installer.install()

    #expect(try fixture.installedNames() == ["sample.pdf"])
    #expect(try Data(contentsOf: result.destinationDirectory.appendingPathComponent("sample.pdf")) == Data([4, 5, 6]))
}

@Test func sampleInstallerRejectsAnEmptySourceDirectory() throws {
    let fixture = try SampleInstallerFixture()
    defer { fixture.remove() }

    #expect(throws: SampleFileInstallerError.noSamplePDFs) {
        try fixture.installer.install()
    }
}

@Test func sampleInstallerSurfacesDestinationFailuresWithoutLeavingStagingFiles() throws {
    let fixture = try SampleInstallerFixture()
    defer { fixture.remove() }
    try fixture.writeSource("sample.pdf", bytes: [1, 2, 3])
    try Data("not a directory".utf8).write(to: fixture.destinationParent)

    #expect(throws: (any Error).self) {
        try fixture.installer.install()
    }
    let parent = fixture.destinationParent.deletingLastPathComponent()
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        .filter { $0.hasPrefix(".Health Importer Samples-") }
    #expect(leftovers.isEmpty)
}

@Test func liveInstallerDiscoversTheBundledSamplesDirectory() throws {
    let fixture = try SampleBundleFixture(includeSample: true)
    defer { fixture.remove() }

    _ = try SampleFileInstaller.live(bundle: fixture.bundle)
    let installer = try SampleFileInstaller.live(
        bundle: fixture.bundle,
        documentsDirectory: fixture.documentsDirectory
    )
    let result = try installer.install()

    #expect(result.installedFileNames == ["bundled.pdf"])
    #expect(
        try Data(contentsOf: result.destinationDirectory.appendingPathComponent("bundled.pdf"))
            == Data([0x25, 0x50, 0x44, 0x46])
    )
}

@Test func liveInstallerRejectsABundleWithoutSamplesUsingActionableErrors() throws {
    let fixture = try SampleBundleFixture(includeSample: false)
    defer { fixture.remove() }

    #expect(
        SampleFileInstallerError.bundledSamplesUnavailable.errorDescription
            == "The bundled sample files are unavailable. Reinstall the app and try again."
    )
    #expect(
        SampleFileInstallerError.noSamplePDFs.errorDescription
            == "No sample PDF files were found in this version of the app."
    )
    #expect(throws: SampleFileInstallerError.bundledSamplesUnavailable) {
        try SampleFileInstaller.live(
            bundle: fixture.bundle,
            documentsDirectory: fixture.documentsDirectory
        )
    }
}

private struct SampleInstallerFixture {
    let root: URL
    let source: URL
    let destinationParent: URL
    let destination: URL

    var installer: SampleFileInstaller {
        SampleFileInstaller(sourceDirectory: source, destinationDirectory: destination)
    }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleFileInstallerTests-\(UUID().uuidString)", isDirectory: true)
        source = root.appendingPathComponent("Samples", isDirectory: true)
        destinationParent = root.appendingPathComponent("Documents", isDirectory: true)
        destination = destinationParent.appendingPathComponent(SampleFileInstaller.directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    }

    func writeSource(_ name: String, bytes: [UInt8]) throws {
        let url = source.appendingPathComponent(name, isDirectory: false)
        try Data(bytes).write(to: url, options: .atomic)
    }

    func installedNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.path)
            .filter { !$0.hasPrefix(".") }
            .sorted()
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private struct SampleBundleFixture {
    let root: URL
    let bundle: Bundle
    let documentsDirectory: URL

    init(includeSample: Bool) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleBundleFixture-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = root.appendingPathComponent("Samples.bundle", isDirectory: true)
        let resources = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        let samples = resources.appendingPathComponent("Samples", isDirectory: true)
        documentsDirectory = root.appendingPathComponent("Documents", isDirectory: true)

        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.SampleFileInstallerTests.\(UUID().uuidString)",
                "CFBundleName": "Samples",
                "CFBundlePackageType": "BNDL",
                "CFBundleVersion": "1"
            ],
            format: .xml,
            options: 0
        )
        try info.write(
            to: bundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false),
            options: .atomic
        )
        if includeSample {
            try Data([0x25, 0x50, 0x44, 0x46]).write(
                to: samples.appendingPathComponent("bundled.pdf", isDirectory: false),
                options: .atomic
            )
        } else {
            try FileManager.default.removeItem(at: samples)
        }

        guard let bundle = Bundle(url: bundleURL) else {
            throw SampleFileInstallerError.bundledSamplesUnavailable
        }
        self.bundle = bundle
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
