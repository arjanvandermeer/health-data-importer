import Foundation
import Testing
@testable import HealthDataImporterCore

struct DocumentReaderTests {
    @Test func extractsSamplePDFWithPageBoundaries() throws {
        let document = try DocumentReader.importDocument(
            from: TestFixtures.sampleURL("dummy_health_report.pdf")
        )

        #expect(document.documentType == "pdf")
        #expect(document.text.contains("Page 1"))
        #expect(document.text.contains("Alex Sample"))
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
            """
        ])

        let text = try DOCXDocumentExtractor(archiveReader: archive)
            .extractText(from: URL(fileURLWithPath: "/report.docx"))

        #expect(text.contains("Document\nLaboratory report"))
        #expect(text.contains("Table 1"))
        #expect(text.contains("Row 1: Test | Value"))
        #expect(text.contains("Row 2: Glucose | 5.4 mmol/L"))
    }

    @Test func resolvesXLSXSharedStringsAndPreservesCellReferences() throws {
        let archive = FakeOOXMLArchiveReader(entries: [
            "xl/sharedStrings.xml": """
            <sst xmlns="urn:sheet"><si><t>Date</t></si><si><t>Weight</t></si><si><t>kg</t></si></sst>
            """,
            "xl/worksheets/sheet1.xml": """
            <worksheet xmlns="urn:sheet"><sheetData>
              <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>
              <row r="2"><c r="A2" t="inlineStr"><is><t>2026-07-05</t></is></c><c r="B2"><v>72.5</v></c><c r="C2" t="s"><v>2</v></c></row>
            </sheetData></worksheet>
            """
        ])

        let text = try XLSXDocumentExtractor(archiveReader: archive)
            .extractText(from: URL(fileURLWithPath: "/report.xlsx"))

        #expect(text.contains("Sheet 1 (sheet1.xml)"))
        #expect(text.contains("Row 1: A1=Date | B1=Weight | C1=kg"))
        #expect(text.contains("Row 2: A2=2026-07-05 | B2=72.5 | C2=kg"))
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
