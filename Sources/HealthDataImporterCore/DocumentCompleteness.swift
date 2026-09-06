import Foundation

public struct DocumentCompleteness: Codable, Hashable, Sendable {
    public struct Page: Codable, Hashable, Sendable {
        public enum Status: String, Codable, Sendable { case readable, noExtractableText }
        public let number: Int
        public let status: Status
        public init(number: Int, status: Status) { self.number = number; self.status = status }
    }
    public struct Omission: Codable, Hashable, Sendable {
        public let sectionID: String
        public let pageNumber: Int?
        public let characterOffset: Int
        public let characterLength: Int
        public let reason: String
    }
    public let pages: [Page]
    public let omissions: [Omission]
    public init(pages: [Page] = [], omissions: [Omission] = []) {
        self.pages = pages
        self.omissions = omissions
    }
    public var unreadablePages: [Int] { pages.filter { $0.status == .noExtractableText }.map(\.number) }
    public var isPartial: Bool { !unreadablePages.isEmpty || !omissions.isEmpty }
    public var warning: String? {
        guard isPartial else { return nil }
        if !omissions.isEmpty { return "Some document content exceeds the processing limit. Use smaller files to include all results." }
        return "Pages \(unreadablePages.map(String.init).joined(separator: ", ")) have no readable text. Results from those pages are not included. The pages may be scanned or blank."
    }
    static let complete = DocumentCompleteness()

    func addingOmissions(from metadata: DocumentCompressionMetadata, source: String) -> Self {
        let characters = Array(source)
        let omitted = metadata.omittedSections.filter { span in
            let end = min(characters.count, span.characterOffset + span.characterLength)
            guard span.characterOffset >= 0, span.characterOffset < end else { return false }
            return !String(characters[span.characterOffset..<end]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map {
            Omission(sectionID: $0.sectionID, pageNumber: $0.pageNumber,
                     characterOffset: $0.characterOffset, characterLength: $0.characterLength,
                     reason: "documentCharacterLimit")
        }
        return Self(pages: pages, omissions: omissions + omitted)
    }
}

public enum DocumentCompletenessError: LocalizedError {
    case tooLong
    case partialConsentRequired
    case noReadableText
    public var errorDescription: String? {
        switch self {
        case .tooLong: "This document is too long to analyze completely. Split it into smaller files and try again. No truncated input was sent for analysis."
        case .partialConsentRequired: "Some pages have no readable text. Choose another copy or explicitly accept analysis of the readable pages only."
        case .noReadableText: "No readable text was found. This may be an image-only scan. Choose a PDF with selectable text or a copy with text recognition applied. Analysis has not started."
        }
    }
}
