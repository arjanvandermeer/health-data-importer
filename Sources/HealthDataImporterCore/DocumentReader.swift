import Foundation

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
    private static let registry = DocumentExtractionRegistry.standard

    static func importDocument(from url: URL) throws -> ImportedDocument {
        try importDocument(from: url, platform: .current)
    }

    static func importDocument(from url: URL, platform: DocumentPlatform) throws -> ImportedDocument {
        let extraction = try registry.extract(from: url, platform: platform)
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
            documentType: extraction.documentType,
            text: visibleText,
            originalCharacterCount: extracted.count,
            visibleCharacterCount: visibleText.count,
            wasTruncated: wasTruncated
        )
    }
}

enum ImportError: LocalizedError {
    case emptyDocument(String)
    case helperToolFailed(String, String)
    case documentTypeUnavailable(fileName: String, format: String, platform: String)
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
        case .documentTypeUnavailable(let fileName, let format, let platform):
            return "\(fileName) is a \(format) document, which cannot be extracted on \(platform). PDF and HTML are supported on iOS; Office extraction currently requires macOS."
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
