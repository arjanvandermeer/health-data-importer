Feature: Offline golden corpus quality
  Synthetic health documents provide deterministic evidence for extraction and
  validation quality without exposing personal health information.

  Scenario: Every supported metric has golden evidence
    Given the versioned synthetic corpus
    Then every bundled HealthKit metric appears in at least one expectation
    And every expected value and unit has an exact source evidence quote

  Scenario: Quality metrics are reported
    When the offline corpus is validated
    Then acceptance precision and recall are 100 percent
    And false acceptance and false rejection counts are zero
    And unsupported classifications and source traceability are 100 percent

  Scenario: Adversarial corpus text is blocked
    Given a corpus document containing a model instruction override
    When prompt safety is inspected
    Then the document is classified as blocked

  Scenario: Generated privacy boundaries round trip
    Given deterministic Unicode, boundary, token-limit, and nested JSON inputs
    When each input is tokenized and detokenized
    Then the original values are restored exactly
