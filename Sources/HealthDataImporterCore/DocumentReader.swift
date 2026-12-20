import Foundation

struct ImportedDocument: Sendable {
    private static let safeModelFileExtensions: Set<String> = [
        "doc", "docx", "htm", "html", "odt", "pdf", "pptx", "rtf", "rtfd", "xlsx"
    ]

    let url: URL
    let fileName: String
    let documentType: String
    let pageCount: Int?
    let text: String
    let originalCharacterCount: Int
    let visibleCharacterCount: Int
    let wasTruncated: Bool
    let compressionMetadata: DocumentCompressionMetadata
    let securityScanText: String
    let completeness: DocumentCompleteness
    let layout: DocumentLayout?

    init(
        url: URL,
        fileName: String,
        documentType: String,
        pageCount: Int? = nil,
        text: String,
        originalCharacterCount: Int,
        visibleCharacterCount: Int,
        wasTruncated: Bool,
        compressionMetadata: DocumentCompressionMetadata? = nil,
        securityScanText: String? = nil,
        completeness: DocumentCompleteness = .complete,
        layout: DocumentLayout? = nil
    ) {
        self.url = url
        self.fileName = fileName
        self.documentType = documentType
        self.pageCount = pageCount
        self.text = text
        self.originalCharacterCount = originalCharacterCount
        self.visibleCharacterCount = visibleCharacterCount
        self.wasTruncated = wasTruncated
        self.compressionMetadata = compressionMetadata ?? .uncompressed(
            originalCharacterCount: originalCharacterCount,
            visibleCharacterCount: visibleCharacterCount
        )
        self.securityScanText = securityScanText ?? text
        self.completeness = completeness
        self.layout = layout
    }

    func replacing(fileName replacementFileName: String, text replacementText: String) -> ImportedDocument {
        ImportedDocument(
            url: url,
            fileName: replacementFileName,
            documentType: documentType,
            pageCount: pageCount,
            text: replacementText,
            originalCharacterCount: originalCharacterCount,
            visibleCharacterCount: replacementText.count,
            wasTruncated: wasTruncated,
            compressionMetadata: compressionMetadata,
            securityScanText: securityScanText,
            completeness: completeness,
            layout: layout
        )
    }

    var modelFacingFileName: String {
        let fileExtension = url.pathExtension.lowercased()
        guard Self.safeModelFileExtensions.contains(fileExtension) else {
            return "Health document"
        }
        return "Health document.\(fileExtension)"
    }
}

enum DocumentReader {
    private static let registry = DocumentExtractionRegistry.standard
    private static let compressor = DocumentEvidenceCompressor()

    static func importDocument(from url: URL) throws -> ImportedDocument {
        try importDocument(from: url, platform: .current)
    }

    static func importDocument(from url: URL, platform: DocumentPlatform) throws -> ImportedDocument {
        let extraction = try registry.extract(from: url, platform: platform)
        return try importedDocument(from: extraction, url: url)
    }

    static func importVisionDocument(from url: URL, reader: VisionDocumentReader = VisionDocumentReader()) async throws -> ImportedDocument {
        guard url.pathExtension.lowercased() == "pdf" else { return try importDocument(from: url) }
        return try importedDocument(from: await reader.extractDocument(from: url), url: url)
    }

    private static func importedDocument(from extraction: DocumentTextExtraction, url: URL) throws -> ImportedDocument {
        let extracted = extraction.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        guard !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DocumentCompletenessError.noReadableText
        }

        let compressed = compressor.compress(extracted)

        return ImportedDocument(
            url: url,
            fileName: url.lastPathComponent,
            documentType: extraction.documentType,
            pageCount: extraction.documentType == "pdf" ? extraction.completeness.pages.count : nil,
            text: compressed.text,
            originalCharacterCount: extracted.count,
            visibleCharacterCount: compressed.text.count,
            wasTruncated: compressed.metadata.wasCompressed,
            compressionMetadata: compressed.metadata,
            securityScanText: extracted,
            completeness: extraction.completeness.addingOmissions(from: compressed.metadata, source: extracted),
            layout: extraction.layout
        )
    }
}

enum ImportError: LocalizedError {
    case preparedConfigurationChanged
    case emptyDocument(String)
    case helperToolFailed(String, String)
    case documentTypeUnavailable(fileName: String, format: String, platform: String)
    case unreadablePDF(String)
    case unreadableOfficeDocument(String)
    case unsupportedDocumentType(String)
    case unsupportedEncoding(String)

    var errorDescription: String? {
        switch self {
        case .preparedConfigurationChanged:
            return "Import settings changed. Prepare this document again before analysis."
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
            if URL(fileURLWithPath: fileName).pathExtension.lowercased() == "xlsx" {
                return DocumentImportCapabilities.spreadsheetUnavailableMessage
            }
            return "\(fileName) is not a supported PDF, HTML, or Office document."
        case .unsupportedEncoding(let fileName):
            return "\(fileName) is not a supported text encoding."
        }
    }
}
