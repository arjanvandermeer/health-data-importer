Feature: Provider parity regression reporting
  The importer must make provider behavior differences visible before provider or prompt changes are accepted.

  Scenario: Offline provider recordings are compared without model availability
    Given governed OpenRouter and Apple Foundation recordings for the same sample documents
    When the provider parity suite runs during the normal test gate
    Then no network or Apple Foundation model is invoked
    And the report lists added, missed, changed, rejected, and unsupported observations for each provider
    And metadata and source traceability differences are reported

  Scenario: Live providers process one shared sample set
    Given live provider parity is explicitly enabled
    When OpenRouter and Apple Foundation are selected
    Then both providers process every document in the parity manifest
    And each run prints provider and pairwise differences
    And unavailable credentials or model support fail explicitly

  Scenario: Golden parity behavior changes intentionally
    Given a parity expectation, recording, or report changes
    When the quality gate validates parity governance
    Then the golden revision and change identifier must change
    And an immutable change record and changelog explanation are required
