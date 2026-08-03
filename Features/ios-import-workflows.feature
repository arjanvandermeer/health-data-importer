Feature: Import health documents on iOS
  The iOS client must expose stored imports without bypassing the import engine
  and must release every security-scoped document access it acquires.

  Scenario: Stored imports are absent
    Given the iCloud archive contains no imported files
    When the iOS home screen opens
    Then the Imported Files button is not shown

  Scenario: Review and share a stored import
    Given the iCloud archive contains an imported file
    When the user opens Imported Files
    Then the file name is shown
    And the extracted document date is shown
    And the upload date is shown
    And an open or share action is available

  Scenario: Delete a stored import
    Given the iCloud archive contains an imported file
    When the user deletes the file from Imported Files
    Then the file disappears from the list
    And the empty archive state is shown

  Scenario: Finish processing an imported document
    Given the user selected a security-scoped document
    When processing succeeds or fails
    Then acquired security-scoped access is released exactly once
