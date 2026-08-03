import Foundation
import Testing
@testable import HealthDataImporterCore

#if os(macOS)
@Test func readsPDFWithPageMarkersAndMetadata() throws {
    let url = TestFixtures.sampleURL("dummy_health_report.pdf")
    let document = try DocumentReader.importDocument(from: url)

    #expect(document.url == url)
    #expect(document.fileName == "dummy_health_report.pdf")
    #expect(document.documentType == "pdf")
    #expect(document.text.hasPrefix("Page 1\n"))
    #expect(document.text.contains("Blood pressure 122/78 mmHg"))
    #expect(document.originalCharacterCount == document.text.count)
    #expect(document.visibleCharacterCount == document.text.count)
    #expect(!document.wasTruncated)
}

@Test func readsHTMLWhileRemovingExecutableMarkupAndNormalizingWhitespace() throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let url = fixture.url("report.html")
    let html = """
    <html>
      <head><style>.hidden { color: red; }</style><script>steal()</script></head>
      <body>
        <p>Patient&nbsp;Renée Sample</p>
        <div>Blood pressure 122/78 mmHg &amp; pulse 60 bpm</div>
      </body>
    </html>
    """
    try Data(html.utf8).write(to: url)

    let document = try DocumentReader.importDocument(from: url)

    #expect(document.documentType == "html")
    #expect(document.text.contains("Renée Sample"))
    #expect(document.text.contains("Blood pressure 122/78 mmHg & pulse 60 bpm"))
    #expect(!document.text.contains("steal()"))
    #expect(!document.text.contains("color: red"))
}

@Test(arguments: [89_900, 90_100])
func enforcesDocumentCharacterLimit(_ characterCount: Int) throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let url = fixture.url("large.html")
    try Data(("<html><body>" + String(repeating: "7", count: characterCount) + "</body></html>").utf8)
        .write(to: url)

    let document = try DocumentReader.importDocument(from: url)

    if document.originalCharacterCount > 90_000 {
        #expect(document.wasTruncated)
        #expect(document.text.hasSuffix("[Input truncated before sending to the model.]"))
        #expect(document.visibleCharacterCount == 90_000 + 48)
    } else {
        #expect(!document.wasTruncated)
        #expect(document.visibleCharacterCount == document.originalCharacterCount)
    }
}

@Test(arguments: ["doc", "odt", "rtf", "rtfd"])
func readsTextUtilOfficeFormats(_ fileExtension: String) throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let rtfURL = fixture.url("source.rtf")
    try Data(#"{\rtf1\ansi Report date 5 July 2026\par Height 178 cm}"#.utf8).write(to: rtfURL)
    let documentURL: URL

    if fileExtension == "rtf" {
        documentURL = rtfURL
    } else {
        documentURL = fixture.url("report.\(fileExtension)")
        try fixture.run(
            "/usr/bin/textutil",
            arguments: ["-convert", fileExtension, "-output", documentURL.path, rtfURL.path]
        )
    }

    let document = try DocumentReader.importDocument(from: documentURL)

    #expect(document.documentType == "office-document")
    #expect(document.text.contains("Report date 5 July 2026"))
    #expect(document.text.contains("Height 178 cm"))
}

@Test func readsDocxBodyHeadersAndFootersFromZipFallback() throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let url = fixture.url("report.docx")
    try fixture.makeZip(
        at: url,
        entries: [
            "word/document.xml": "<document><p>Blood pressure 122/78 mmHg</p></document>",
            "word/header1.xml": "<header><p>Patient Alex Sample</p></header>",
            "word/footer1.xml": "<footer><p>Report date 5 July 2026</p></footer>",
            "word/ignored.bin": "must not be included"
        ]
    )

    let document = try DocumentReader.importDocument(from: url)

    #expect(document.documentType == "office-document")
    #expect(document.text.contains("Blood pressure 122/78 mmHg"))
    #expect(document.text.contains("Patient Alex Sample"))
    #expect(document.text.contains("Report date 5 July 2026"))
    #expect(!document.text.contains("must not be included"))
}

@Test(arguments: [true, false])
func readsXlsxWorksheetsWithAndWithoutSharedStrings(_ includeSharedStrings: Bool) throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let url = fixture.url("report.xlsx")
    var entries = [
        "xl/worksheets/sheet2.xml": "<worksheet><row><c>Pulse</c><v>60 bpm</v></row></worksheet>",
        "xl/worksheets/sheet1.xml": "<worksheet><row><c>Height</c><v>178 cm</v></row></worksheet>"
    ]
    if includeSharedStrings {
        entries["xl/sharedStrings.xml"] = "<sst><si><t>Patient Alex Sample</t></si></sst>"
    }
    try fixture.makeZip(at: url, entries: entries)

    let document = try DocumentReader.importDocument(from: url)

    #expect(document.documentType == "office-spreadsheet")
    #expect(document.text.contains("Worksheet xl/worksheets/sheet1.xml"))
    #expect(document.text.contains("Height"))
    #expect(document.text.contains("Pulse"))
    #expect(document.text.contains("Patient Alex Sample") == includeSharedStrings)
}

@Test func readsPptxSlidesInStablePathOrder() throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let url = fixture.url("report.pptx")
    try fixture.makeZip(
        at: url,
        entries: [
            "ppt/slides/slide2.xml": "<slide><text>Weight 72 kg</text></slide>",
            "ppt/slides/slide1.xml": "<slide><text>Height 178 cm</text></slide>",
            "ppt/notesSlides/notes1.xml": "<notes>must not be included</notes>"
        ]
    )

    let document = try DocumentReader.importDocument(from: url)

    #expect(document.documentType == "office-presentation")
    let first = try #require(document.text.range(of: "Slide ppt/slides/slide1.xml"))
    let second = try #require(document.text.range(of: "Slide ppt/slides/slide2.xml"))
    #expect(first.lowerBound < second.lowerBound)
    #expect(document.text.contains("Height 178 cm"))
    #expect(document.text.contains("Weight 72 kg"))
    #expect(!document.text.contains("must not be included"))
}

@Test func rejectsUnsupportedEmptyAndUnreadableDocuments() throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }

    let unsupported = fixture.url("report.txt")
    try Data("Height 178 cm".utf8).write(to: unsupported)
    #expect(throws: ImportError.self) {
        _ = try DocumentReader.importDocument(from: unsupported)
    }

    let emptyHTML = fixture.url("empty.html")
    try Data("<html><body>   </body></html>".utf8).write(to: emptyHTML)
    #expect(throws: ImportError.self) {
        _ = try DocumentReader.importDocument(from: emptyHTML)
    }

    let invalidPDF = fixture.url("invalid.pdf")
    try Data("not a pdf".utf8).write(to: invalidPDF)
    #expect(throws: ImportError.self) {
        _ = try DocumentReader.importDocument(from: invalidPDF)
    }

    let invalidRTF = fixture.url("invalid.rtf")
    try Data().write(to: invalidRTF)
    #expect(throws: ImportError.self) {
        _ = try DocumentReader.importDocument(from: invalidRTF)
    }
}

@Test(arguments: ["docx", "xlsx", "pptx"])
func reportsCorruptZipHelperFailures(_ fileExtension: String) throws {
    let fixture = try TemporaryDocumentFixtures()
    defer { fixture.remove() }
    let url = fixture.url("corrupt.\(fileExtension)")
    try Data("not a zip container".utf8).write(to: url)

    do {
        _ = try DocumentReader.importDocument(from: url)
        Issue.record("Expected corrupt \(fileExtension) input to fail.")
    } catch ImportError.helperToolFailed(let tool, let message) {
        #expect(tool == "unzip")
        #expect(!message.isEmpty)
    } catch {
        Issue.record("Unexpected corrupt \(fileExtension) error: \(error)")
    }
}

private struct TemporaryDocumentFixtures {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("document-reader-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func url(_ name: String) -> URL {
        root.appendingPathComponent(name)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func makeZip(at destination: URL, entries: [String: String]) throws {
        let contents = root.appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)

        for (path, value) in entries {
            let fileURL = contents.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(value.utf8).write(to: fileURL)
        }

        try run(
            "/usr/bin/zip",
            arguments: ["-q", "-r", destination.path, "."],
            currentDirectory: contents
        )
    }

    func run(_ executable: String, arguments: [String], currentDirectory: URL? = nil) throws {
        let process = Process()
        let errorPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8) ?? "unknown fixture error"
            throw TemporaryFixtureError.commandFailed(executable, message)
        }
    }
}

private enum TemporaryFixtureError: Error {
    case commandFailed(String, String)
}
#endif
