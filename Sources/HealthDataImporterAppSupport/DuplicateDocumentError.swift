import Foundation

public struct DuplicateDocumentError: LocalizedError, Equatable, Sendable {
    public let existingFileName: String?

    public init(existingFileName: String?) {
        self.existingFileName = existingFileName
    }

    public var errorDescription: String? {
        if let existingFileName, !existingFileName.isEmpty {
            return "This document was already imported as \(existingFileName)."
        }
        return "This document has already been imported."
    }
}
