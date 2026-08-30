import Foundation

enum AppleFoundationInputBudget {
    static let maximumDocumentCharacters = 6_000

    static func prepare(_ document: ImportedDocument) -> ImportedDocument {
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
