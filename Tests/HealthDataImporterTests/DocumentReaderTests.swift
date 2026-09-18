import Foundation
import Testing
@testable import HealthDataImporterCore

struct DocumentReaderTests {
    @Test(arguments: ["xlsx", "XLSX", "XlSx"])
    func acceptsValidatedXLSXAndRejectsMalformedFiles(fileExtension: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".\(fileExtension)")
        try FileManager.default.copyItem(at: TestFixtures.sampleURL("dummy_health_measurements.xlsx"), to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for platform in [DocumentPlatform.macOS, .iOS] {
            let document = try DocumentReader.importDocument(from: url, platform: platform)
            #expect(document.documentType == "office-spreadsheet")
            #expect(document.securityScanText.contains("[column B; row 31] Weight 72.9 kg"))
            #expect(document.modelFacingFileName == "Health document.xlsx")
            #expect(DocumentExtractionRegistry.standard.supportedExtensions(on: platform).contains("xlsx"))
            #expect(!DocumentExtractionRegistry.standard.supportedExtensions(on: platform).contains("xls"))
        }
        try Data("invalid workbook".utf8).write(to: url)
        for platform in [DocumentPlatform.macOS, .iOS] {
            #expect(throws: SpreadsheetReadError.self) {
                try DocumentReader.importDocument(from: url, platform: platform)
            }
        }
    }

    @Test func extractsSamplePDFWithPageBoundaries() throws {
        let document = try DocumentReader.importDocument(
            from: TestFixtures.sampleURL("dummy_health_report.pdf")
        )

        #expect(document.documentType == "pdf")
        #expect(document.text.contains("Page 1"))
        #expect(document.text.contains("Alex Sample"))
    }

    @Test func pdfExtractionHonorsCancellationBeforeOpeningTheDocument() async {
        let wasCancelled = await Task {
            withUnsafeCurrentTask { task in
                task?.cancel()
            }
            do {
                _ = try DocumentReader.importDocument(
                    from: TestFixtures.sampleURL("dummy_health_report.pdf")
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }.value

        #expect(wasCancelled)
    }

    @Test func extractsHTMLTableCells() throws {
        let url = try temporaryFile(
            named: "observations.html",
            contents: """
            <html><body><table>
              <tr><th>Observation</th><th>Value</th><th>Unit</th></tr>
              <tr><td>Systolic blood pressure</td><td>120</td><td>mmHg</td></tr>
            </table></body></html>
            """
        )
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let document = try DocumentReader.importDocument(from: url)

        #expect(document.documentType == "html")
        #expect(document.text.contains("Systolic blood pressure"))
        #expect(document.text.contains("120"))
        #expect(document.text.contains("mmHg"))
    }

    @Test func largeHTMLImportPreservesLateClinicalEvidenceAndFullSecurityText() throws {
        let filler = String(repeating: "Administrative narrative without clinical values. ", count: 2_200)
        let lateEvidence = "Report date 5 July 2026 Weight 72.5 kg"
        let url = try temporaryFile(
            named: "large-observations.html",
            contents: "<html><body><p>Patient name Alex Sample</p><p>\(filler)</p><p>\(lateEvidence)</p></body></html>"
        )
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let document = try DocumentReader.importDocument(from: url)

        #expect(document.wasTruncated)
        #expect(document.originalCharacterCount > DocumentEvidenceCompressor.defaultCharacterLimit)
        #expect(document.visibleCharacterCount <= DocumentEvidenceCompressor.defaultCharacterLimit)
        #expect(document.text.contains("Patient name Alex Sample"))
        #expect(document.text.contains(lateEvidence))
        #expect(document.securityScanText.count == document.originalCharacterCount)
        #expect(document.securityScanText.contains("Administrative narrative without clinical values."))
        #expect(document.compressionMetadata.reason == .characterLimitExceeded)
        #expect(!document.compressionMetadata.omittedSections.isEmpty)
    }

    @Test func rejectsUnreadablePDF() throws {
        let url = try temporaryFile(named: "broken.pdf", contents: "This is not a PDF.")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        do {
            _ = try DocumentReader.importDocument(from: url)
            Issue.record("Expected an unreadable PDF error.")
        } catch let error as ImportError {
            guard case .unreadablePDF("broken.pdf") = error else {
                Issue.record("Unexpected import error: \(error.localizedDescription)")
                return
            }
        }
    }

    @Test func extractsLegacyRTFThroughTextutil() throws {
        let url = try temporaryFile(named: "measurement.rtf", contents: #"{\rtf1\ansi Weight 72 kg}"#)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let document = try DocumentReader.importDocument(from: url)

        #expect(document.documentType == "office-document")
        #expect(document.text.contains("Weight 72 kg"))
    }

    @Test func extractsRealDOCXArchiveThroughProcessReader() throws {
        let url = try temporaryDOCXArchive(xml: """
            <w:document xmlns:w="urn:word"><w:body><w:tbl><w:tr>
              <w:tc><w:p><w:r><w:t>Heart rate</w:t></w:r></w:p></w:tc>
              <w:tc><w:p><w:r><w:t>68 bpm</w:t></w:r></w:p></w:tc>
            </w:tr></w:tbl></w:body></w:document>
            """)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let document = try DocumentReader.importDocument(from: url)

        #expect(document.text.contains("Row 1: Heart rate | 68 bpm"))
    }

    @Test func reportsUnzipFailureForInvalidDOCXArchive() throws {
        let url = try temporaryFile(named: "broken.docx", contents: "This is not a ZIP archive.")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        do {
            _ = try DocumentReader.importDocument(from: url)
            Issue.record("Expected unzip to reject the invalid DOCX archive.")
        } catch let error as ImportError {
            guard case .helperToolFailed("unzip", let message) = error else {
                Issue.record("Unexpected import error: \(error.localizedDescription)")
                return
            }
            #expect(!message.isEmpty)
        }
    }

    @Test func preservesDOCXTableRowsAndCells() throws {
        let archive = FakeOOXMLArchiveReader(entries: [
            "word/document.xml": """
            <w:document xmlns:w="urn:word"><w:body>
              <w:p><w:r><w:t>Laboratory report</w:t></w:r></w:p>
              <w:tbl>
                <w:tr><w:tc><w:p><w:r><w:t>Test</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Value</w:t></w:r></w:p></w:tc></w:tr>
                <w:tr><w:tc><w:p><w:r><w:t>Glucose</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>5.4 mmol/L</w:t></w:r></w:p></w:tc></w:tr>
              </w:tbl>
            </w:body></w:document>
            """,
            "word/header1.xml": "<w:hdr xmlns:w=\"urn:word\"><w:p><w:r><w:t>Patient summary</w:t></w:r></w:p></w:hdr>",
            "word/footer2.xml": "<w:ftr xmlns:w=\"urn:word\"><w:p><w:r><w:t>Confidential</w:t></w:r></w:p></w:ftr>"
        ])

        let text = try DOCXDocumentExtractor(archiveReader: archive)
            .extractText(from: URL(fileURLWithPath: "/report.docx"))

        #expect(text.contains("Document\nLaboratory report"))
        #expect(text.contains("Table 1"))
        #expect(text.contains("Row 1: Test | Value"))
        #expect(text.contains("Row 2: Glucose | 5.4 mmol/L"))
        #expect(text.contains("Header 1\nPatient summary"))
        #expect(text.contains("Footer 2\nConfidential"))
    }

    @Test func resolvesXLSXSharedStringsAndPreservesCellReferences() throws {
        let archive = FakeOOXMLArchiveReader(entries: [
            "_rels/.rels": "<Relationships><Relationship Type=\"x/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>",
            "xl/workbook.xml": "<workbook xmlns:r=\"urn:r\"><sheets><sheet name=\"First\" r:id=\"r1\"/><sheet name=\"Second\" r:id=\"r2\"/><sheet name=\"Tenth\" r:id=\"r10\"/></sheets></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships><Relationship Type=\"x/sharedStrings\" Target=\"sharedStrings.xml\"/><Relationship Id=\"r1\" Type=\"x/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"r2\" Type=\"x/worksheet\" Target=\"worksheets/sheet2.xml\"/><Relationship Id=\"r10\" Type=\"x/worksheet\" Target=\"worksheets/sheet10.xml\"/></Relationships>",
            "xl/sharedStrings.xml": """
            <sst xmlns="urn:sheet"><si><t>Date</t></si><si><t>Weight</t></si><si><t>kg</t></si></sst>
            """,
            "xl/worksheets/sheet1.xml": """
            <worksheet xmlns="urn:sheet"><sheetData>
              <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>
              <row r="2"><c r="A2" t="inlineStr"><is><t>2026-07-05</t></is></c><c r="B2"><v>72.5</v></c><c r="C2" t="s"><v>2</v></c><c r="D2" t="str"><v>true</v></c></row>
            </sheetData></worksheet>
            """,
            "xl/worksheets/sheet2.xml": "<worksheet xmlns=\"urn:sheet\"><sheetData><row r=\"1\"><c r=\"A1\"><v>2</v></c></row></sheetData></worksheet>",
            "xl/worksheets/sheet10.xml": "<worksheet xmlns=\"urn:sheet\"><sheetData><row r=\"1\"><c r=\"A1\"><v>10</v></c></row></sheetData></worksheet>"
        ])

        let text = try XLSXDocumentExtractor(archiveReader: archive)
            .extractText(from: URL(fileURLWithPath: "/report.xlsx"))

        // Headings now accompany each data cell, with sheet names resolved through relationships.
        // Native boolean cells are rejected (covered by rejectsUnsafeCellSemantics); literal text remains text.
        #expect(text.contains("Sheet: First (xl/worksheets/sheet1.xml)"))
        #expect(text.contains("Row 1: [column A; row 1] Date | [column B; row 1] Weight | [column C; row 1] kg"))
        #expect(text.contains("Row 2: [column A; row 2] Date 2026-07-05 | [column B; row 2] Weight 72.5 | [column C; row 2] kg kg | [column D; row 2]  true"))
        #expect(text.contains("Sheet: Second (xl/worksheets/sheet2.xml)"))
        #expect(text.contains("Sheet: Tenth (xl/worksheets/sheet10.xml)"))
    }

    @Test func extractsPPTXSlideTextAndTableRows() throws {
        let archive = FakeOOXMLArchiveReader(entries: [
            "ppt/slides/slide1.xml": """
            <p:sld xmlns:p="urn:presentation" xmlns:a="urn:drawing"><p:cSld>
              <a:p><a:r><a:t>Vitals overview</a:t></a:r></a:p>
              <a:tbl><a:tr><a:tc><a:p><a:r><a:t>Pulse</a:t></a:r></a:p></a:tc><a:tc><a:p><a:r><a:t>68 bpm</a:t></a:r></a:p></a:tc></a:tr></a:tbl>
            </p:cSld></p:sld>
            """
        ])

        let text = try PPTXDocumentExtractor(archiveReader: archive)
            .extractText(from: URL(fileURLWithPath: "/report.pptx"))

        #expect(text.contains("Slide 1\nVitals overview"))
        #expect(text.contains("Row 1: Pulse | 68 bpm"))
    }

    @Test func rejectsMalformedOOXMLAsUnreadable() throws {
        let archive = FakeOOXMLArchiveReader(entries: ["word/document.xml": "<w:document>"])

        do {
            _ = try DOCXDocumentExtractor(archiveReader: archive)
                .extractText(from: URL(fileURLWithPath: "/broken.docx"))
            Issue.record("Expected malformed OOXML to be rejected.")
        } catch let error as ImportError {
            guard case .unreadableOfficeDocument("broken.docx") = error else {
                Issue.record("Unexpected import error: \(error.localizedDescription)")
                return
            }
        }
    }

    @Test func rejectsUnsupportedIOSFormatBeforeReadingTheFile() throws {
        let missingURL = URL(fileURLWithPath: "/this-file-does-not-exist.docx")

        do {
            _ = try DocumentReader.importDocument(from: missingURL, platform: .iOS)
            Issue.record("Expected DOCX extraction to be unavailable on iOS.")
        } catch let error as ImportError {
            guard case .documentTypeUnavailable(let fileName, let format, let platform) = error else {
                Issue.record("Unexpected import error: \(error.localizedDescription)")
                return
            }
            #expect(fileName == "this-file-does-not-exist.docx")
            #expect(format == "DOCX")
            #expect(platform == "iOS")
        }
    }

    @Test func rejectsUnknownExtensions() throws {
        do {
            _ = try DocumentReader.importDocument(from: URL(fileURLWithPath: "/report.csv"))
            Issue.record("Expected an unsupported document type error.")
        } catch let error as ImportError {
            guard case .unsupportedDocumentType("report.csv") = error else {
                Issue.record("Unexpected import error: \(error.localizedDescription)")
                return
            }
            #expect(error.localizedDescription == "report.csv is not a supported PDF, HTML, or Office document.")
        }
    }

    private func temporaryFile(named name: String, contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func temporaryDOCXArchive(xml: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let wordDirectory = directory.appendingPathComponent("word", isDirectory: true)
        try FileManager.default.createDirectory(at: wordDirectory, withIntermediateDirectories: true)
        try Data(xml.utf8).write(to: wordDirectory.appendingPathComponent("document.xml"))

        let archiveURL = directory.appendingPathComponent("structured.docx")
        let process = Process()
        process.currentDirectoryURL = directory
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", archiveURL.path, "word"]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FixtureError.zipFailed(process.terminationStatus)
        }
        return archiveURL
    }
}

private struct FakeOOXMLArchiveReader: OOXMLArchiveReading {
    let entries: [String: Data]

    init(entries: [String: String]) {
        self.entries = entries.mapValues { Data($0.utf8) }
    }

    func entryPaths(in archiveURL: URL) throws -> [String] {
        Array(entries.keys)
    }

    func data(in archiveURL: URL, at path: String) throws -> Data {
        guard let data = entries[path] else {
            throw FakeArchiveError.missingEntry(path)
        }
        return data
    }
}

private enum FakeArchiveError: Error {
    case missingEntry(String)
}

private enum FixtureError: Error {
    case zipFailed(Int32)
}
