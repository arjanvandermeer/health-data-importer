Feature: Source-bound dates and complete prepared input
  Both providers use the same source verification rules before accepting measurements.

  Scenario: Repeated values occur on different measurement dates
    Given Weight 78 kg appears under 2026-07-01 and 2026-07-02
    When either provider extracts the document
    Then both source occurrences are retained with their respective dates
    And persisted evidence identifies each original value, unit and date
    And HealthKit requests have distinct stable identities

  Scenario: A measurement date is missing or ambiguous
    Given the source does not establish one valid date for a measurement
    When a model supplies a date
    Then the measurement is not accepted using that unsupported date
    And a document summary date does not overwrite individual measurement dates

  Scenario: A quote contains a value from another row
    Given the claimed metric, value and unit do not occur together in the source
    When either provider returns that measurement
    Then deterministic source verification rejects it

  Scenario: A document exceeds the complete-input budget
    Given meaningful source text would need to be omitted to fit the request
    When the importer prepares analysis
    Then no model request is sent
    And the user can choose a smaller readable copy or cancel

  Scenario: A PDF has unreadable pages and the optional pause is disabled
    Given two of four pages contain no extractable text
    When the document is prepared
    Then the missing pages are shown before any model request
    And analysis requires explicit acceptance of the two readable pages
    And partial coverage remains visible in review and saved results

  Scenario: The prompt changes after preview
    Given analysis has been prepared using a resolved prompt and token map
    When the prompt file changes before execution
    Then execution sends the same prepared payload shown in preview
    And configuration changes require preparation again

  Scenario: Analysis completes after cancellation
    Given preparation or execution is still running
    When the user cancels or the deadline expires
    Then late completion does not update the current import
    And scoped document access is released when its operation finishes

  Scenario: The original document is previewed repeatedly
    Given an original document preview already holds security-scoped access
    When the same or another document is opened for preview
    Then the previous access is released before new access is acquired
    And dismissal releases only the current granted access

  Scenario: Archiving follows completed preparation
    Given preparation has released security-scoped source access
    When manual or automatic acceptance archives the document
    Then duplicate checking and archiving each acquire access for their protected copy
    And every granted access is released
