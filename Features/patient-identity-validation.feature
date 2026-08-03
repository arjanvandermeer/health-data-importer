Feature: Patient identity validation
  Extracted health data must be matched against active-user evidence before import.

  Scenario: Every extracted identity field matches active-user evidence
    Given injected local-account, Contacts, and HealthKit identity sources
    And the patient name matches by exact name, accent folding, alias, reordering, or safe partial name
    And the patient date of birth matches a parseable active-user date
    When patient identity is validated
    Then the identity decision is accept

  Scenario: A verified identity field conflicts
    Given at least one active-user identity source has usable evidence
    And the extracted patient name or date of birth conflicts with all candidates for that field
    When patient identity is validated
    Then the identity decision is reject
    And the rejection reasons identify the conflicting field

  Scenario: Identity evidence cannot establish a match
    Given identity permission is denied, a source is unavailable, evidence is empty, or dates are malformed
    And no verified identity field conflicts
    When patient identity is validated
    Then the identity decision is unable to verify

  Scenario: Unit tests gather active-user identity
    Given injected local-account, Contacts, and HealthKit source fixtures
    When active-user identity is gathered
    Then the fixture evidence and statuses are returned
    And live Contacts and HealthKit APIs are not accessed
