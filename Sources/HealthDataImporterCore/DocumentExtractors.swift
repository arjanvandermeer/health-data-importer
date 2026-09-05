import Foundation
import PDFKit
#if canImport(FoundationXML)
import FoundationXML
#endif
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

enum DocumentPlatform: String, Sendable {
    case macOS
    case iOS

    static var current: DocumentPlatform {
#if os(macOS)
        .macOS
#else
        .iOS
#endif
    }

    var displayName: String {
        switch self {
        case .macOS: "macOS"
        case .iOS: "iOS"
        }
    }
}

struct DocumentTextExtraction: Sendable {
    let documentType: String
    let text: String
    var completeness: DocumentCompleteness = .complete
}

protocol DocumentExtracting: Sendable {
    var formatName: String { get }
    var documentType: String { get }
    var supportedExtensions: Set<String> { get }
    var supportedPlatforms: Set<DocumentPlatform> { get }

    func extractText(from url: URL) throws -> String
    func extractDocument(from url: URL) throws -> DocumentTextExtraction
}

extension DocumentExtracting {
    func extractDocument(from url: URL) throws -> DocumentTextExtraction {
        DocumentTextExtraction(documentType: documentType, text: try extractText(from: url))
    }
}

struct DocumentExtractionRegistry: Sendable {
    let extractors: [any DocumentExtracting]

    static let standard = DocumentExtractionRegistry(extractors: [
        PDFDocumentExtractor(),
        HTMLDocumentExtractor(),
        DOCXDocumentExtractor(),
        PPTXDocumentExtractor(),
        LegacyOfficeDocumentExtractor()
    ])

    func extract(from url: URL, platform: DocumentPlatform) throws -> DocumentTextExtraction {
        let fileExtension = url.pathExtension.lowercased()
        guard let extractor = extractors.first(where: { $0.supportedExtensions.contains(fileExtension) }) else {
            throw ImportError.unsupportedDocumentType(url.lastPathComponent)
        }

        guard extractor.supportedPlatforms.contains(platform) else {
            throw ImportError.documentTypeUnavailable(
                fileName: url.lastPathComponent,
                format: extractor.formatName,
                platform: platform.displayName
            )
        }

        return try extractor.extractDocument(from: url)
    }

    func supportedExtensions(on platform: DocumentPlatform) -> Set<String> {
        extractors.reduce(into: Set<String>()) { extensions, extractor in
            guard extractor.supportedPlatforms.contains(platform) else {
                return
            }
            extensions.formUnion(extractor.supportedExtensions)
        }
    }
}

public enum DocumentImportCapabilities {
    public static let spreadsheetUnavailableMessage =
        "Spreadsheet import is not supported yet. Multiple measurement dates must be supported before XLSX imports are enabled."

    public static var iOSFileExtensions: Set<String> {
        DocumentExtractionRegistry.standard.supportedExtensions(on: .iOS)
    }

    public static func supportsOnIOS(fileURL: URL) -> Bool {
        iOSFileExtensions.contains(fileURL.pathExtension.lowercased())
    }
}

struct PDFDocumentExtractor: DocumentExtracting {
    let formatName = "PDF"
    let documentType = "pdf"
    let supportedExtensions: Set<String> = ["pdf"]
    let supportedPlatforms: Set<DocumentPlatform> = [.macOS, .iOS]

    func extractText(from url: URL) throws -> String {
        try extractDocument(from: url).text
    }

    func extractDocument(from url: URL) throws -> DocumentTextExtraction {
        try Task.checkCancellation()
        guard let document = PDFDocument(url: url) else {
            throw ImportError.unreadablePDF(url.lastPathComponent)
        }

        var pages: [String] = []
        var coverage: [DocumentCompleteness.Page] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index), let text = page.string,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                coverage.append(.init(number: index + 1, status: .noExtractableText))
                continue
            }
            coverage.append(.init(number: index + 1, status: .readable))
            pages.append("Page \(index + 1)\n\(text)")
        }
        return DocumentTextExtraction(documentType: documentType, text: pages.joined(separator: "\n\n"), completeness: .init(pages: coverage))
    }
}

struct HTMLDocumentExtractor: DocumentExtracting {
    let formatName = "HTML"
    let documentType = "html"
    let supportedExtensions: Set<String> = ["html", "htm"]
    let supportedPlatforms: Set<DocumentPlatform> = [.macOS, .iOS]

    func extractText(from url: URL) throws -> String {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        try Task.checkCancellation()
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]

        if let attributed = try? NSAttributedString(
            data: data,
            options: options,
            documentAttributes: nil
        ), !attributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return DocumentTextNormalizer.normalize(attributed.string)
        }

        guard let html = DocumentTextNormalizer.decode(data) else {
            throw ImportError.unsupportedEncoding(url.lastPathComponent)
        }

        return DocumentTextNormalizer.normalize(DocumentTextNormalizer.strippingMarkup(html))
    }
}

struct LegacyOfficeDocumentExtractor: DocumentExtracting {
    let formatName = "legacy Office"
    let documentType = "office-document"
    let supportedExtensions: Set<String> = ["doc", "odt", "rtf", "rtfd"]
    let supportedPlatforms: Set<DocumentPlatform> = [.macOS]

    func extractText(from url: URL) throws -> String {
#if os(macOS)
        let text = try ProcessRunner.runTextOutput(
            executable: "/usr/bin/textutil",
            arguments: ["-convert", "txt", "-stdout", url.path]
        )
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImportError.unreadableOfficeDocument(url.lastPathComponent)
        }
        return DocumentTextNormalizer.normalize(text)
#else
        throw ImportError.documentTypeUnavailable(
            fileName: url.lastPathComponent,
            format: formatName,
            platform: DocumentPlatform.current.displayName
        )
#endif
    }
}

protocol OOXMLArchiveReading: Sendable {
    func entryPaths(in archiveURL: URL) throws -> [String]
    func data(in archiveURL: URL, at path: String) throws -> Data
}

struct ProcessOOXMLArchiveReader: OOXMLArchiveReading {
    func entryPaths(in archiveURL: URL) throws -> [String] {
#if os(macOS)
        let output = try ProcessRunner.runTextOutput(
            executable: "/usr/bin/unzip",
            arguments: ["-Z1", archiveURL.path]
        )
        return output.components(separatedBy: .newlines).filter { !$0.isEmpty }
#else
        throw ImportError.documentTypeUnavailable(
            fileName: archiveURL.lastPathComponent,
            format: "Office Open XML",
            platform: DocumentPlatform.current.displayName
        )
#endif
    }

    func data(in archiveURL: URL, at path: String) throws -> Data {
#if os(macOS)
        try ProcessRunner.runDataOutput(
            executable: "/usr/bin/unzip",
            arguments: ["-p", archiveURL.path, path]
        )
#else
        throw ImportError.documentTypeUnavailable(
            fileName: archiveURL.lastPathComponent,
            format: "Office Open XML",
            platform: DocumentPlatform.current.displayName
        )
#endif
    }
}

struct DOCXDocumentExtractor: DocumentExtracting {
    let formatName = "DOCX"
    let documentType = "office-document"
    let supportedExtensions: Set<String> = ["docx"]
    let supportedPlatforms: Set<DocumentPlatform> = [.macOS]
    private let archiveReader: any OOXMLArchiveReading

    init(archiveReader: any OOXMLArchiveReading = ProcessOOXMLArchiveReader()) {
        self.archiveReader = archiveReader
    }

    func extractText(from url: URL) throws -> String {
        let paths = try archiveReader.entryPaths(in: url)
            .filter { path in
                path == "word/document.xml"
                    || path.hasPrefix("word/header") && path.hasSuffix(".xml")
                    || path.hasPrefix("word/footer") && path.hasSuffix(".xml")
            }
            .sorted(by: documentPartPrecedes)

        guard paths.contains("word/document.xml") else {
            throw ImportError.unreadableOfficeDocument(url.lastPathComponent)
        }

        let sections = try paths.map { path in
            let data = try archiveReader.data(in: url, at: path)
            let body = try StructuredOOXMLParser.parse(data, fileName: url.lastPathComponent)
            return "\(documentPartLabel(path))\n\(body)"
        }
        return DocumentTextNormalizer.normalize(sections.joined(separator: "\n\n"))
    }

    private func documentPartPrecedes(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return false }
        if lhs == "word/document.xml" { return true }
        if rhs == "word/document.xml" { return false }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private func documentPartLabel(_ path: String) -> String {
        if path == "word/document.xml" { return "Document" }
        if path.contains("/header") { return "Header \(OOXMLPathOrder.number(in: path))" }
        return "Footer \(OOXMLPathOrder.number(in: path))"
    }
}

struct XLSXDocumentExtractor: DocumentExtracting {
    let formatName = "XLSX"
    let documentType = "office-spreadsheet"
    let supportedExtensions: Set<String> = ["xlsx"]
    let supportedPlatforms: Set<DocumentPlatform> = [.macOS]
    private let archiveReader: any OOXMLArchiveReading

    init(archiveReader: any OOXMLArchiveReading = ProcessOOXMLArchiveReader()) {
        self.archiveReader = archiveReader
    }

    func extractText(from url: URL) throws -> String {
        let paths = try archiveReader.entryPaths(in: url)
        let worksheetPaths = paths
            .filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }
            .sorted(by: OOXMLPathOrder.precedes)
        guard !worksheetPaths.isEmpty else {
            throw ImportError.unreadableOfficeDocument(url.lastPathComponent)
        }

        let sharedStrings: [String]
        if paths.contains("xl/sharedStrings.xml") {
            sharedStrings = try SpreadsheetSharedStringsParser.parse(
                archiveReader.data(in: url, at: "xl/sharedStrings.xml"),
                fileName: url.lastPathComponent
            )
        } else {
            sharedStrings = []
        }

        let sheets = try worksheetPaths.enumerated().map { index, path in
            let rows = try SpreadsheetWorksheetParser.parse(
                archiveReader.data(in: url, at: path),
                sharedStrings: sharedStrings,
                fileName: url.lastPathComponent
            )
            let renderedRows = rows.map { row in
                "Row \(row.number): " + row.cells.map { "\($0.reference)=\($0.value)" }.joined(separator: " | ")
            }
            return (["Sheet \(index + 1) (\(URL(fileURLWithPath: path).lastPathComponent))"] + renderedRows)
                .joined(separator: "\n")
        }
        return DocumentTextNormalizer.normalize(sheets.joined(separator: "\n\n"))
    }
}

struct PPTXDocumentExtractor: DocumentExtracting {
    let formatName = "PPTX"
    let documentType = "office-presentation"
    let supportedExtensions: Set<String> = ["pptx"]
    let supportedPlatforms: Set<DocumentPlatform> = [.macOS]
    private let archiveReader: any OOXMLArchiveReading

    init(archiveReader: any OOXMLArchiveReading = ProcessOOXMLArchiveReader()) {
        self.archiveReader = archiveReader
    }

    func extractText(from url: URL) throws -> String {
        let paths = try archiveReader.entryPaths(in: url)
            .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .sorted(by: OOXMLPathOrder.precedes)
        guard !paths.isEmpty else {
            throw ImportError.unreadableOfficeDocument(url.lastPathComponent)
        }

        let slides = try paths.enumerated().map { index, path in
            let data = try archiveReader.data(in: url, at: path)
            return "Slide \(index + 1)\n\(try StructuredOOXMLParser.parse(data, fileName: url.lastPathComponent))"
        }
        return DocumentTextNormalizer.normalize(slides.joined(separator: "\n\n"))
    }
}

private enum OOXMLPathOrder {
    static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        let lhsNumber = number(in: lhs)
        let rhsNumber = number(in: rhs)
        return lhsNumber == rhsNumber ? lhs < rhs : lhsNumber < rhsNumber
    }

    static func number(in path: String) -> Int {
        let fileName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let digits = fileName.reversed().prefix(while: \.isNumber).reversed()
        return Int(String(digits)) ?? 0
    }
}

private enum DocumentTextNormalizer {
    static func decode(_ data: Data) -> String? {
        let encodings: [String.Encoding] = [
            .utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .isoLatin1, .ascii
        ]
        return encodings.lazy.compactMap { String(data: data, encoding: $0) }.first
    }

    static func strippingMarkup(_ markup: String) -> String {
        var output = markup
        let replacements: [(String, String)] = [
            (#"(?is)<script[^>]*>.*?</script>"#, " "),
            (#"(?is)<style[^>]*>.*?</style>"#, " "),
            (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)</(p|div|tr|table|h[1-6])\s*>"#, "\n"),
            (#"(?i)</(td|th)\s*>"#, " | "),
            (#"(?s)<[^>]+>"#, " ")
        ]

        for (pattern, replacement) in replacements {
            output = output.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }

        return output
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    static func normalize(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { line in
                line.replacingOccurrences(of: #"[\t ]+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

private enum StructuredOOXMLParser {
    static func parse(_ data: Data, fileName: String) throws -> String {
        let delegate = StructuredOOXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ImportError.unreadableOfficeDocument(fileName)
        }
        return delegate.renderedText
    }
}

private final class StructuredOOXMLParserDelegate: NSObject, XMLParserDelegate {
    private enum Block {
        case paragraph(String)
        case table([[String]])
    }

    private var blocks: [Block] = []
    private var tableDepth = 0
    private var textDepth = 0
    private var paragraph = ""
    private var cellParagraphs: [String] = []
    private var rowCells: [String] = []
    private var tableRows: [[String]] = []

    var renderedText: String {
        var tableNumber = 0
        return blocks.map { block in
            switch block {
            case .paragraph(let text):
                return text
            case .table(let rows):
                tableNumber += 1
                let renderedRows = rows.enumerated().map { index, cells in
                    "Row \(index + 1): " + cells.joined(separator: " | ")
                }
                return (["Table \(tableNumber)"] + renderedRows).joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "tbl":
            if tableDepth == 0 { tableRows = [] }
            tableDepth += 1
        case "tr":
            if tableDepth > 0 { rowCells = [] }
        case "tc":
            if tableDepth > 0 { cellParagraphs = [] }
        case "p":
            paragraph = ""
        case "t":
            textDepth += 1
        case "tab":
            paragraph += "\t"
        case "br":
            paragraph += "\n"
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textDepth > 0 { paragraph += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch localName(elementName) {
        case "t":
            textDepth = max(0, textDepth - 1)
        case "p":
            let value = inlineText(paragraph)
            if tableDepth > 0 {
                if !value.isEmpty { cellParagraphs.append(value) }
            } else if !value.isEmpty {
                blocks.append(.paragraph(value))
            }
            paragraph = ""
        case "tc":
            if tableDepth > 0 {
                rowCells.append(cellParagraphs.joined(separator: " "))
                cellParagraphs = []
            }
        case "tr":
            if tableDepth > 0 {
                tableRows.append(rowCells)
                rowCells = []
            }
        case "tbl":
            tableDepth = max(0, tableDepth - 1)
            if tableDepth == 0 {
                blocks.append(.table(tableRows))
                tableRows = []
            }
        default:
            break
        }
    }

    private func localName(_ qualifiedName: String) -> Substring {
        qualifiedName.split(separator: ":").last ?? Substring(qualifiedName)
    }

    private func inlineText(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private enum SpreadsheetSharedStringsParser {
    static func parse(_ data: Data, fileName: String) throws -> [String] {
        let delegate = SpreadsheetSharedStringsParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ImportError.unreadableOfficeDocument(fileName)
        }
        return delegate.strings
    }
}

private final class SpreadsheetSharedStringsParserDelegate: NSObject, XMLParserDelegate {
    private(set) var strings: [String] = []
    private var insideString = false
    private var insideText = false
    private var value = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName.split(separator: ":").last {
        case "si":
            insideString = true
            value = ""
        case "t":
            if insideString { insideText = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText { value += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName.split(separator: ":").last {
        case "t":
            insideText = false
        case "si":
            strings.append(value)
            insideString = false
        default:
            break
        }
    }
}

struct SpreadsheetRow: Equatable, Sendable {
    struct Cell: Equatable, Sendable {
        let reference: String
        let value: String
    }

    let number: String
    let cells: [Cell]
}

private enum SpreadsheetWorksheetParser {
    static func parse(_ data: Data, sharedStrings: [String], fileName: String) throws -> [SpreadsheetRow] {
        let delegate = SpreadsheetWorksheetParserDelegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ImportError.unreadableOfficeDocument(fileName)
        }
        return delegate.rows
    }
}

private final class SpreadsheetWorksheetParserDelegate: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private(set) var rows: [SpreadsheetRow] = []
    private var rowNumber = ""
    private var rowCells: [SpreadsheetRow.Cell] = []
    private var cellReference = ""
    private var cellType = ""
    private var value = ""
    private var inlineValue = ""
    private var capturedElement: Substring?

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.split(separator: ":").last ?? Substring(elementName)
        switch name {
        case "row":
            rowNumber = attributeDict["r"] ?? String(rows.count + 1)
            rowCells = []
        case "c":
            cellReference = attributeDict["r"] ?? "Cell\(rowCells.count + 1)"
            cellType = attributeDict["t"] ?? ""
            value = ""
            inlineValue = ""
        case "v", "t":
            capturedElement = name
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch capturedElement {
        case "v": value += string
        case "t": inlineValue += string
        default: break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName.split(separator: ":").last {
        case "v", "t":
            capturedElement = nil
        case "c":
            let resolvedValue = resolveValue()
            if !resolvedValue.isEmpty {
                rowCells.append(.init(reference: cellReference, value: resolvedValue))
            }
        case "row":
            if !rowCells.isEmpty {
                rows.append(SpreadsheetRow(number: rowNumber, cells: rowCells))
            }
        default:
            break
        }
    }

    private func resolveValue() -> String {
        if cellType == "s", let index = Int(value), sharedStrings.indices.contains(index) {
            return sharedStrings[index]
        }
        if cellType == "inlineStr" || cellType == "str" {
            return inlineValue.isEmpty ? value : inlineValue
        }
        if cellType == "b" {
            return value == "1" ? "true" : "false"
        }
        return value.isEmpty ? inlineValue : value
    }
}

#if os(macOS)
private enum ProcessRunner {
    static func runTextOutput(executable: String, arguments: [String]) throws -> String {
        let data = try runDataOutput(executable: executable, arguments: arguments)
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func runDataOutput(executable: String, arguments: [String]) throws -> Data {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = errorPipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            let message = String(data: errorOutput, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ImportError.helperToolFailed(
                URL(fileURLWithPath: executable).lastPathComponent,
                message ?? "unknown error"
            )
        }
        return output
    }
}
#endif
