import Foundation

enum AppleFoundationInputBudget {
    static let contextSize = 4_096
    static let fallbackSchemaTokenAllowance = 640
    static let fallbackFixedRequestTokenAllowance = 1_408
    static let reservedResponseTokens = 1_536
    static let safetyMarginTokens = 128
    static let maximumDocumentCharacters = contextSize
        - fallbackFixedRequestTokenAllowance
        - reservedResponseTokens
        - safetyMarginTokens
    static let maximumMeasuredDocumentCharacters = 6_000

    static func prepare(
        _ document: ImportedDocument,
        maximumDocumentCharacters: Int = maximumDocumentCharacters
    ) -> ImportedDocument {
        guard document.text.count > maximumDocumentCharacters else {
            return document
        }

        let compressed = DocumentEvidenceCompressor(
            maxCharacters: maximumDocumentCharacters
        ).compress(document.text)
        return ImportedDocument(
            url: document.url,
            fileName: document.fileName,
            documentType: document.documentType,
            text: compressed.text,
            originalCharacterCount: document.originalCharacterCount,
            visibleCharacterCount: compressed.text.count,
            wasTruncated: true,
            compressionMetadata: compressed.metadata,
            securityScanText: document.securityScanText
        )
    }
}
