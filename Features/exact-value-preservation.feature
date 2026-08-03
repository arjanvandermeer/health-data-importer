Feature: Exact source-value preservation
  Extracted health values must remain traceable to the original document.

  Scenario: Blood pressure components are preserved
    Given a document contains "Blood pressure 122/78 mmHg"
    When the document is tokenized and detokenized
    Then the result is exactly "Blood pressure 122/78 mmHg"

  Scenario: Decimal values adjacent to units remain complete
    Given a document contains "eGFR 92 mL/min/1.73m2"
    When the document is tokenized
    Then "1.73" is represented by one complete token
    And detokenization reproduces the original text exactly

  Scenario: Unit exponents survive privacy filtering
    Given a unit is "kg/m2"
    When the OpenRouter privacy rule is applied
    Then the result remains "kg/m2"

  Scenario: A model returns the wrong source token
    Given the systolic token represents "122"
    And the diastolic token represents "78"
    When the model substitutes an unrelated page-number token
    Then deterministic validation rejects the corrupted observation
