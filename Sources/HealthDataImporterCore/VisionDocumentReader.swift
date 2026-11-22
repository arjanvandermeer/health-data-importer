import CoreGraphics
import Foundation
import PDFKit
import Vision

struct DocumentLayout: Codable, Sendable {
    struct Region: Codable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        init(_ rect: CGRect) {
            x = rect.origin.x; y = rect.origin.y
            width = rect.width; height = rect.height
        }

        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    struct Text: Codable, Sendable {
        let text: String
        let region: Region
    }

    struct Cell: Codable, Sendable {
        let text: String
        let row: ClosedRange<Int>
        let column: ClosedRange<Int>
        let region: Region
    }

    struct Table: Codable, Sendable {
        let rows: [[Cell]]
        let region: Region
    }

    struct Page: Codable, Sendable {
        let number: Int
        let selectableText: String?
        let lines: [Text]
        let tables: [Table]
    }

    let pages: [Page]

    func serialized() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

struct VisionPageContent: Sendable {
    let lines: [DocumentLayout.Text]
    let tables: [DocumentLayout.Table]
}

struct VisionDocumentReader: Sendable {
    typealias Recognizer = @Sendable (CGImage) async throws -> VisionPageContent
    private let recognize: Recognizer

    init(recognize: @escaping Recognizer = Self.recognizePage) {
        self.recognize = recognize
    }

    func extractDocument(from url: URL) async throws -> DocumentTextExtraction {
        try Task.checkCancellation()
        guard let document = PDFDocument(url: url), !document.isLocked else {
            throw ImportError.unreadablePDF(url.lastPathComponent)
        }
        var text: [String] = []
        var coverage: [DocumentCompleteness.Page] = []
        var pages: [DocumentLayout.Page] = []
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else {
                throw ImportError.unreadablePDF(url.lastPathComponent)
            }
            let image = try Self.render(page)
            let content = try await recognize(image)
            try Task.checkCancellation()
            try Self.validateLayout(content, page: index + 1)
            let recognizedText = try Self.renderText(content, page: index + 1)
            let selectableText = page.string.flatMap { $0.isEmpty ? nil : $0 }
            try Self.checkNumbers(selectableText: selectableText, recognizedText: recognizedText, page: index + 1)
            if selectableText != nil {
                try Self.checkRegions(page: page, content: content, image: image, number: index + 1)
            }
            let readable = !recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            coverage.append(.init(number: index + 1, status: readable ? .readable : .noExtractableText))
            if readable { text.append("Page \(index + 1)\n\(recognizedText)") }
            pages.append(.init(number: index + 1, selectableText: selectableText, lines: content.lines, tables: content.tables))
        }
        return DocumentTextExtraction(
            documentType: "pdf", text: text.joined(separator: "\n\n"),
            completeness: .init(pages: coverage), layout: DocumentLayout(pages: pages)
        )
    }

    static func render(_ page: PDFPage) throws -> CGImage {
        guard let reference = page.pageRef else { throw VisionDocumentError.unrenderablePage }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw VisionDocumentError.unrenderablePage
        }
        let scale = min(3, 3_200 / max(bounds.width, bounds.height))
        let width = max(1, Int(ceil(bounds.width * scale)))
        let height = max(1, Int(ceil(bounds.height * scale)))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw VisionDocumentError.unrenderablePage }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(target)
        context.concatenate(reference.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(reference)
        guard let image = context.makeImage() else { throw VisionDocumentError.unrenderablePage }
        return image
    }

    static func renderText(_ content: VisionPageContent, page: Int = 1) throws -> String {
        // Do not flatten table text into prose as well: that would duplicate results
        // and let reference or historical columns bypass header-based extraction.
        var blocks: [(CGRect, String)] = try content.lines.compactMap { line in
            let rect = line.region.rect
            let containingTables = content.tables.filter { table in
                table.region.rect.contains(CGPoint(x: rect.midX, y: rect.midY))
            }
            if !containingTables.isEmpty {
                let represented = containingTables.contains { table in
                    let cells = table.rows.flatMap { $0.map(\.text) }.joined(separator: " ")
                    return normalizedText(cells).contains(normalizedText(line.text))
                }
                guard represented else { throw VisionDocumentError.ambiguousLayout(page) }
                return nil
            }
            return (rect, line.text)
        }
        blocks.append(contentsOf: content.tables.map { table in
            (table.region.rect, StructuredTableText.render(rows: table.rows.map { row in row.map(\.text) }))
        })
        return blocks.sorted { lhs, rhs in
            if abs(lhs.0.maxY - rhs.0.maxY) > 0.005 { return lhs.0.maxY > rhs.0.maxY }
            return lhs.0.minX < rhs.0.minX
        }.map(\.1).joined(separator: "\n")
    }

    static func checkNumbers(selectableText: String?, recognizedText: String, page: Int) throws {
        guard let selectableText, !recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pattern = #"(?<!\d)[+-]?\d+(?:[.,]\d+)?"#
        let regex = try NSRegularExpression(pattern: pattern)
        func numbers(_ text: String) -> [String] {
            regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range, in: text).map { String(text[$0]) }
            }.sorted()
        }
        let units = try HealthKitMetricCatalog.load().mappings.flatMap(\.units).map(\.unit).filter { !$0.isEmpty }
        let alternatives = Set(units).sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let unitRegex = try NSRegularExpression(pattern: "(?<![\\p{L}])(?:" + alternatives + ")(?![\\p{L}])")
        func sourceUnits(_ text: String) -> [String] {
            unitRegex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range, in: text).map { String(text[$0]) }
            }.sorted()
        }
        guard numbers(selectableText) == numbers(recognizedText), sourceUnits(selectableText) == sourceUnits(recognizedText) else {
            throw VisionDocumentError.sourceDisagreement(page)
        }
        let original = try ObservationCandidateExtractor.extract(from: selectableText)
        let recognized = try ObservationCandidateExtractor.extract(from: recognizedText)
        let catalog = try HealthKitMetricCatalog.load()
        func key(_ candidate: ObservationCandidate) -> String {
            catalog.mapping(for: candidate.deterministicName)?.healthKitIdentifier ?? normalizedText(candidate.rawLabel)
        }
        var tuples = Dictionary(grouping: original, by: key)
        for candidate in recognized where tuples[key(candidate)] != nil {
            let metric = key(candidate)
            guard let index = tuples[metric]?.firstIndex(where: { $0.value == candidate.value && $0.unit == candidate.unit }) else {
                throw VisionDocumentError.sourceDisagreement(page)
            }
            tuples[metric]?.remove(at: index)
        }
    }

    static func validateLayout(_ content: VisionPageContent, page: Int) throws {
        func separateColumns(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
            lhs.maxX <= rhs.minX || rhs.maxX <= lhs.minX
        }
        for (index, table) in content.tables.enumerated() {
            for other in content.tables.dropFirst(index + 1) where separateColumns(table.region.rect, other.region.rect) {
                throw VisionDocumentError.ambiguousLayout(page)
            }
        }
        let dated = content.lines.filter { !DocumentDateInferrer.dateMatches(in: $0.text).isEmpty }
        for (index, line) in dated.enumerated() {
            for other in dated.dropFirst(index + 1) where separateColumns(line.region.rect, other.region.rect) {
                throw VisionDocumentError.ambiguousLayout(page)
            }
        }
    }

    private static func checkRegions(page: PDFPage, content: VisionPageContent, image: CGImage, number: Int) throws {
        guard let reference = page.pageRef else { throw VisionDocumentError.unrenderablePage }
        let target = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let inverse = reference.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true).inverted()
        let regions = content.lines + content.tables.flatMap { $0.rows.flatMap { $0.map { DocumentLayout.Text(text: $0.text, region: $0.region) } } }
        for region in regions where !region.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rect = region.region.rect
            let pixels = CGRect(x: rect.minX * target.width, y: rect.minY * target.height,
                                width: rect.width * target.width, height: rect.height * target.height).insetBy(dx: -2, dy: -2)
            guard let original = page.selection(for: pixels.applying(inverse))?.string,
                  normalizedText(original) == normalizedText(region.text) else {
                throw VisionDocumentError.sourceDisagreement(number)
            }
        }
    }

    private static func normalizedText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func recognizePage(_ image: CGImage) async throws -> VisionPageContent {
        guard #available(iOS 26.0, macOS 26.0, *) else { throw VisionDocumentError.unavailable }
        let request = RecognizeDocumentsRequest()
        let observations = try await request.perform(on: image)
        guard let document = observations.first?.document else { return .init(lines: [], tables: []) }
        return VisionPageContent(
            lines: document.text.lines.map { line in
                .init(text: line.transcript, region: .init(line.boundingRegion.boundingBox.cgRect))
            },
            tables: document.tables.map { table in
                .init(rows: table.rows.map { row in
                    row.map { cell in
                        .init(text: cell.content.text.transcript, row: cell.rowRange, column: cell.columnRange,
                              region: .init(cell.content.boundingRegion.boundingBox.cgRect))
                    }
                }, region: .init(table.boundingRegion.boundingBox.cgRect))
            }
        )
    }
}

enum VisionDocumentError: LocalizedError, Equatable {
    case unavailable
    case unrenderablePage
    case sourceDisagreement(Int)
    case ambiguousLayout(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Apple Vision document recognition requires iOS 26 or macOS 26. No substitute model was used."
        case .unrenderablePage:
            "A PDF page could not be rendered safely for on-device document recognition."
        case .sourceDisagreement(let page):
            "Text recognition disagrees with the PDF's values or units on page \(page). No results were accepted. Review the source or select another extraction method."
        case .ambiguousLayout(let page):
            "The table or date layout on page \(page) is ambiguous. No results were accepted. Review the source or choose another extraction method."
        }
    }
}
