import Foundation
import PDFKit
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct ImportedDocument: Sendable {
    let url: URL
    let fileName: String
    let documentType: String
    let text: String
    let originalCharacterCount: Int
    let visibleCharacterCount: Int
    let wasTruncated: Bool

    func replacing(fileName replacementFileName: String, text replacementText: String) -> ImportedDocument {
        ImportedDocument(
            url: url,
            fileName: replacementFileName,
            documentType: documentType,
            text: replacementText,
            originalCharacterCount: originalCharacterCount,
            visibleCharacterCount: replacementText.count,
            wasTruncated: wasTruncated
        )
    }
}

enum DocumentReader {
    private static let maxCharacters = 90_000

    static func importDocument(from url: URL) throws -> ImportedDocument {
        let extraction = try extractText(from: url)
        let extracted = extraction.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        guard !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImportError.emptyDocument(url.lastPathComponent)
        }

        let wasTruncated = extracted.count > maxCharacters
        let visibleText: String

        if wasTruncated {
            visibleText = String(extracted.prefix(maxCharacters)) + "\n\n[Input truncated before sending to the model.]"
        } else {
            visibleText = extracted
        }

        return ImportedDocument(
            url: url,
            fileName: url.lastPathComponent,
            documentType: extraction.type,
            text: visibleText,
            originalCharacterCount: extracted.count,
            visibleCharacterCount: visibleText.count,
            wasTruncated: wasTruncated
        )
    }

    private static func extractText(from url: URL) throws -> TextExtraction {
        switch url.pathExtension.lowercased() {
        case "pdf":
            return try TextExtraction(type: "pdf", text: extractPDFText(from: url))
        case "html", "htm":
            return try TextExtraction(type: "html", text: extractHTMLText(from: url))
        case "doc", "docx", "odt", "rtf", "rtfd":
            return try TextExtraction(type: "office-document", text: extractOfficeText(from: url))
        case "xlsx":
            return try TextExtraction(type: "office-spreadsheet", text: extractSpreadsheetText(from: url))
        case "pptx":
            return try TextExtraction(type: "office-presentation", text: extractPresentationText(from: url))
        default:
            throw ImportError.unsupportedDocumentType(url.lastPathComponent)
        }
    }

    private static func extractPDFText(from url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw ImportError.unreadablePDF(url.lastPathComponent)
        }

        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)

        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let text = page.string else {
                continue
            }

            pages.append("Page \(index + 1)\n\(text)")
        }

        return pages.joined(separator: "\n\n")
    }

    private static func extractHTMLText(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]

        if let attributed = try? NSAttributedString(data: data, options: options, documentAttributes: nil),
           !attributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return normalizeWhitespace(in: attributed.string)
        }

        guard let html = decodeTextData(data, fileName: url.lastPathComponent) else {
            throw ImportError.unsupportedEncoding(url.lastPathComponent)
        }

        return normalizeWhitespace(in: stripHTMLFallback(html))
    }

    private static func extractOfficeText(from url: URL) throws -> String {
#if os(macOS)
        if let text = try? ProcessRunner.runTextOutput(
            executable: "/usr/bin/textutil",
            arguments: ["-convert", "txt", "-stdout", url.path]
        ), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return normalizeWhitespace(in: text)
        }

        if url.pathExtension.lowercased() == "docx" {
            return try extractDocxText(from: url)
        }

        throw ImportError.unreadableOfficeDocument(url.lastPathComponent)
#else
        throw ImportError.officeDocumentsUnavailableOnThisPlatform(url.lastPathComponent)
#endif
    }

    private static func extractDocxText(from url: URL) throws -> String {
        let paths = try zippedPaths(in: url).filter { path in
            path == "word/document.xml"
                || path.hasPrefix("word/header")
                || path.hasPrefix("word/footer")
        }

        let text = try paths
            .sorted()
            .map { try unzipText(from: url, path: $0) }
            .map(xmlToText)
            .joined(separator: "\n")

        return normalizeWhitespace(in: text)
    }

    private static func extractSpreadsheetText(from url: URL) throws -> String {
        let paths = try zippedPaths(in: url)
        let sharedStrings = try paths.contains("xl/sharedStrings.xml")
            ? xmlToText(unzipText(from: url, path: "xl/sharedStrings.xml"))
            : ""

        let worksheets = try paths
            .filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }
            .sorted()
            .map { path in
                "Worksheet \(path)\n\(xmlToText(try unzipText(from: url, path: path)))"
            }
            .joined(separator: "\n")

        return normalizeWhitespace(in: [sharedStrings, worksheets].joined(separator: "\n"))
    }

    private static func extractPresentationText(from url: URL) throws -> String {
        let text = try zippedPaths(in: url)
            .filter { $0.hasPrefix("ppt/slides/") && $0.hasSuffix(".xml") }
            .sorted()
            .map { path in
                "Slide \(path)\n\(xmlToText(try unzipText(from: url, path: path)))"
            }
            .joined(separator: "\n")

        return normalizeWhitespace(in: text)
    }

    private static func zippedPaths(in url: URL) throws -> [String] {
#if os(macOS)
        let output = try ProcessRunner.runTextOutput(executable: "/usr/bin/unzip", arguments: ["-Z1", url.path])
        return output.components(separatedBy: .newlines).filter { !$0.isEmpty }
#else
        throw ImportError.officeDocumentsUnavailableOnThisPlatform(url.lastPathComponent)
#endif
    }

    private static func unzipText(from url: URL, path: String) throws -> String {
#if os(macOS)
        try ProcessRunner.runTextOutput(executable: "/usr/bin/unzip", arguments: ["-p", url.path, path])
#else
        throw ImportError.officeDocumentsUnavailableOnThisPlatform(url.lastPathComponent)
#endif
    }

    private static func decodeTextData(_ data: Data, fileName: String) -> String? {
        let encodings: [String.Encoding] = [.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .isoLatin1, .ascii]

        for encoding in encodings {
            if let text = String(data: data, encoding: encoding) {
                return text
            }
        }

        return nil
    }

    private static func stripHTMLFallback(_ html: String) -> String {
        var output = html
        let replacements: [(String, String)] = [
            (#"(?is)<script[^>]*>.*?</script>"#, " "),
            (#"(?is)<style[^>]*>.*?</style>"#, " "),
            (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)</p\s*>"#, "\n"),
            (#"(?i)</div\s*>"#, "\n"),
            (#"(?s)<[^>]+>"#, " ")
        ]

        for (pattern, replacement) in replacements {
            output = output.replacingOccurrences(
                of: pattern,
                with: replacement,
                options: .regularExpression
            )
        }

        return output
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private static func xmlToText(_ xml: String) -> String {
        stripHTMLFallback(xml)
    }

    private static func normalizeWhitespace(in text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

private struct TextExtraction {
    let type: String
    let text: String
}

#if os(macOS)
private enum ProcessRunner {
    static func runTextOutput(executable: String, arguments: [String]) throws -> String {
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
            throw ImportError.helperToolFailed(URL(fileURLWithPath: executable).lastPathComponent, message ?? "unknown error")
        }

        return String(data: output, encoding: .utf8) ?? ""
    }
}
#endif

enum ImportError: LocalizedError {
    case emptyDocument(String)
    case helperToolFailed(String, String)
    case officeDocumentsUnavailableOnThisPlatform(String)
    case unreadablePDF(String)
    case unreadableOfficeDocument(String)
    case unsupportedDocumentType(String)
    case unsupportedEncoding(String)

    var errorDescription: String? {
        switch self {
        case .emptyDocument(let fileName):
            return "\(fileName) did not contain extractable text."
        case .helperToolFailed(let tool, let message):
            return "\(tool) failed while extracting document text: \(message)"
        case .officeDocumentsUnavailableOnThisPlatform(let fileName):
            return "\(fileName) is an Office document. Office extraction currently requires the macOS command-line build; PDF and HTML are supported in the iOS app."
        case .unreadablePDF(let fileName):
            return "\(fileName) could not be opened as a PDF."
        case .unreadableOfficeDocument(let fileName):
            return "\(fileName) could not be converted to text."
        case .unsupportedDocumentType(let fileName):
            return "\(fileName) is not a supported PDF, HTML, or Office document."
        case .unsupportedEncoding(let fileName):
            return "\(fileName) is not a supported text encoding."
        }
    }
}
