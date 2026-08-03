Feature: Document ingestion
  Imported documents must be decoded according to their declared format.

  Scenario: A corrupt DOCX file contains readable plain text
    Given a file has a ".docx" extension but is not a valid ZIP archive
    And its bytes happen to contain readable plain text
    When the document is imported
    Then the import is rejected as an unreadable DOCX document

  Scenario: Supported document formats are converted to text
    Given a valid PDF, HTML, DOC, DOCX, ODT, RTF, RTFD, XLSX, or PPTX document
    When the document is imported
    Then its human-readable content is returned as plain text
    And format metadata and non-content XML are excluded

  Scenario: Extracted document text exceeds the model input limit
    Given a supported document contains more than 90000 characters
    When the document is imported
    Then the returned text contains exactly the first 90000 characters
