Feature: Spreadsheet imports remain disabled pending multi-date support
  Scenario Outline: Reject spreadsheets before processing
    Given a selected file with extension "<extension>"
    When it enters the document ingestion boundary on macOS or iOS
    Then it is rejected as an unsupported spreadsheet
    And no parser, model, archive, or HealthKit write runs

    Examples:
      | extension |
      | xlsx      |
      | XLSX      |
      | XlSx      |

  Scenario: Reject an iOS picker or share selection
    Given an XLSX file selected through the picker or external document entry point
    When the import workflow receives the selection
    Then it explains that spreadsheet import is not supported yet
    And no processing, archiving, or HealthKit write begins
