import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import HealthDataImporterCore

struct VisionDocumentReaderTests {
    @Test func keepsTableCellsAndPageGeometryWithoutDuplicatingTableText() throws {
        let table = sampleTable()
        let content = VisionPageContent(lines: [
            text("Report date 5 July 2026", y: 0.9),
            text("Glucose 5.4 mmol/L 3.9-5.5", y: 0.55)
        ], tables: [table])
        let rendered = try VisionDocumentReader.renderText(content)
        #expect(rendered.hasPrefix("Report date 5 July 2026"))
        #expect(rendered.contains("Glucose\t5.4\tmmol/L\t3.9-5.5"))
        #expect(!rendered.contains("Glucose 5.4 mmol/L 3.9-5.5"))
        let candidates = try ObservationCandidateExtractor.extract(from: rendered)
        #expect(candidates.count == 1)
        #expect(candidates.first?.value == "5.4")
        let layout = DocumentLayout(pages: [.init(number: 1, selectableText: "original", lines: content.lines, tables: content.tables)])
        let encoded = try layout.serialized()
        #expect(try JSONDecoder().decode(DocumentLayout.self, from: Data(encoded.utf8)).pages[0].tables[0].rows[1][2].text == "mmol/L")
        #expect(encoded.contains("selectableText"))
        #expect(encoded.contains("region"))
        #expect(try JSONDecoder().decode(DocumentLayout.self, from: Data(encoded.utf8)).pages[0].tables[0].rows[1][1].text == "5.4")
    }

    @Test func numericCrossCheckRejectsMissingChangedAndRepeatedValues() throws {
        #expect(throws: Never.self) {
            try VisionDocumentReader.checkNumbers(selectableText: "Weight 72.5 kg\nHeight 178 cm", recognizedText: "Height 178 cm\nWeight 72.5 kg", page: 1)
        }
        for recognized in ["Weight 725 kg Height 178 cm", "Weight 72.5 kg", "Weight 72.5 kg Height 178 cm 178"] {
            #expect(throws: VisionDocumentError.sourceDisagreement(2)) {
                try VisionDocumentReader.checkNumbers(selectableText: "Weight 72.5 kg Height 178 cm", recognizedText: recognized, page: 2)
            }
        }
        try VisionDocumentReader.checkNumbers(selectableText: nil, recognizedText: "Weight 72.5 kg", page: 1)
        try VisionDocumentReader.checkNumbers(selectableText: "Weight 72.5 kg", recognizedText: "", page: 1)
        for pair in [("Weight 72.5 kg", "Weight 72.5 mg"), ("Result -5.4 mmol/L", "Result 5.4 mmol/L"), ("Result +5.4 mmol/L", "Result 5.4 mmol/L")] {
            #expect(throws: VisionDocumentError.sourceDisagreement(1)) {
                try VisionDocumentReader.checkNumbers(selectableText: pair.0, recognizedText: pair.1, page: 1)
            }
        }
        #expect(throws: VisionDocumentError.sourceDisagreement(1)) {
            try VisionDocumentReader.checkNumbers(selectableText: "Weight 72 kg\nHeight 178 cm", recognizedText: "Weight 178 kg\nHeight 72 cm", page: 1)
        }
        #expect(throws: Never.self) {
            try VisionDocumentReader.checkNumbers(selectableText: "Glucose 5.4 mmol/L 3.9-5.5", recognizedText: "Glucose 5.4 mmol/L 3.9 - 5.5", page: 1)
        }
    }

    @Test func scannedPDFUsesVisionAndRetainsPartialPageCoverage() async throws {
        let url = try makePDF(pages: [nil, nil])
        defer { try? FileManager.default.removeItem(at: url) }
        let recognizer = PageSequence()
        let document = try await DocumentReader.importVisionDocument(from: url, reader: VisionDocumentReader { image in
            #expect(image.width > 0 && image.width <= 3_200)
            #expect(image.height > 0 && image.height <= 3_200)
            return await recognizer.next()
        })
        #expect(document.text.contains("Weight 72.5 kg"))
        #expect(document.pageCount == 2)
        #expect(document.layout?.pages.count == 2)
        #expect(document.completeness.unreadablePages == [2])
        let copied = document.replacing(fileName: "safe.pdf", text: "tokenized")
        #expect(copied.layout?.pages.count == 2)
        #expect(copied.securityScanText == document.securityScanText)
    }

    @Test func selectablePDFDisagreementStopsBeforeAcceptingResults() async throws {
        let url = try makePDF(pages: ["Weight 72.5 kg"])
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VisionDocumentError.sourceDisagreement(1)) {
            try await VisionDocumentReader { _ in
                VisionPageContent(lines: [text("Weight 725 kg", y: 0.8)], tables: [])
            }.extractDocument(from: url)
        }
    }

    @Test func unavailableAndUnreadablePagesNeverFallBackSilently() async throws {
        let url = try makePDF(pages: [nil])
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VisionDocumentError.unavailable) {
            try await VisionDocumentReader { _ in throw VisionDocumentError.unavailable }.extractDocument(from: url)
        }
        await #expect(throws: DocumentCompletenessError.self) {
            try await DocumentReader.importVisionDocument(from: url, reader: VisionDocumentReader { _ in
                .init(lines: [], tables: [])
            })
        }
        await #expect(throws: ImportError.self) {
            try await VisionDocumentReader().extractDocument(from: URL(fileURLWithPath: "/nonexistent/health-report.pdf"))
        }
    }

    @Test func cancellationStopsBeforeCallingVision() async throws {
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await VisionDocumentReader { _ in
                    Issue.record("Cancelled reading must not invoke Vision.")
                    return .init(lines: [], tables: [])
                }.extractDocument(from: URL(fileURLWithPath: "/unused.pdf"))
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        #expect(cancelled)
    }

    @Test func unsupportedSpatialLayoutsAndUnrepresentedLinesStopForReview() throws {
        let left = DocumentLayout.Table(rows: [], region: .init(CGRect(x: 0.05, y: 0.3, width: 0.4, height: 0.4)))
        let right = DocumentLayout.Table(rows: [], region: .init(CGRect(x: 0.55, y: 0.3, width: 0.4, height: 0.4)))
        #expect(throws: VisionDocumentError.ambiguousLayout(3)) {
            try VisionDocumentReader.validateLayout(.init(lines: [], tables: [left, right]), page: 3)
        }
        let staggered = DocumentLayout.Table(rows: [], region: .init(CGRect(x: 0.55, y: 0.01, width: 0.4, height: 0.1)))
        #expect(throws: VisionDocumentError.ambiguousLayout(3)) {
            try VisionDocumentReader.validateLayout(.init(lines: [], tables: [left, staggered]), page: 3)
        }
        let dates: [DocumentLayout.Text] = [
            .init(text: "Report date 5 July 2025", region: .init(CGRect(x: 0.05, y: 0.8, width: 0.4, height: 0.05))),
            .init(text: "Report date 5 July 2026", region: .init(CGRect(x: 0.55, y: 0.8, width: 0.4, height: 0.05)))
        ]
        #expect(throws: VisionDocumentError.ambiguousLayout(1)) {
            try VisionDocumentReader.validateLayout(.init(lines: dates, tables: []), page: 1)
        }
        let staggeredDate = DocumentLayout.Text(text: "Report date 5 July 2026", region: .init(CGRect(x: 0.55, y: 0.7, width: 0.4, height: 0.05)))
        #expect(throws: VisionDocumentError.ambiguousLayout(1)) {
            try VisionDocumentReader.validateLayout(.init(lines: [dates[0], staggeredDate], tables: []), page: 1)
        }
        #expect(throws: VisionDocumentError.ambiguousLayout(1)) {
            try VisionDocumentReader.renderText(.init(lines: [text("Height 178 cm", y: 0.55)], tables: [sampleTable()]))
        }
        #expect(throws: Never.self) {
            try VisionDocumentReader.validateLayout(.init(lines: [text("Report date 5 July 2026", y: 0.9)], tables: [left]), page: 1)
        }
    }

    @Test func nonPDFDocumentsKeepTheirExistingReader() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try Data("<p>Weight 72.5 kg</p>".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try await DocumentReader.importVisionDocument(from: url)
        #expect(document.text.contains("Weight 72.5 kg"))
        #expect(document.layout == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUN_LIVE_VISION_TESTS"] == "1"))
    func liveVisionReadsSyntheticPDF() async throws {
        let url = try makePDF(pages: ["Weight 72.5 kg"])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try await DocumentReader.importVisionDocument(from: url)
        #expect(document.text.contains("72.5"))
        #expect(document.layout?.pages[0].selectableText?.contains("72.5") == true)
        #expect(try ObservationCandidateExtractor.extract(from: document.text).contains { $0.value == "72.5" && $0.unit == "kg" })
    }
}

private actor PageSequence {
    private var count = 0
    func next() -> VisionPageContent {
        defer { count += 1 }
        return .init(lines: count == 0 ? [text("Weight 72.5 kg", y: 0.8)] : [], tables: [])
    }
}

private func text(_ value: String, y: Double) -> DocumentLayout.Text {
    .init(text: value, region: .init(CGRect(x: 0.1, y: y, width: 0.8, height: 0.04)))
}

private func sampleTable() -> DocumentLayout.Table {
    let rows = [["Measurement", "Result", "Unit", "Reference range"], ["Glucose", "5.4", "mmol/L", "3.9-5.5"]]
    return .init(rows: rows.enumerated().map { r, row in
        row.enumerated().map { c, value in
            .init(text: value, row: r...r, column: c...c, region: .init(CGRect(x: 0.1 + Double(c) * 0.2, y: 0.6 - Double(r) * 0.1, width: 0.2, height: 0.1)))
        }
    }, region: .init(CGRect(x: 0.1, y: 0.5, width: 0.8, height: 0.2)))
}

private func makePDF(pages: [String?]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = try #require(CGDataConsumer(url: url as CFURL))
    let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    for content in pages {
        context.beginPDFPage(nil)
        if let content {
            let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            let string = NSAttributedString(string: content, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return url
}
