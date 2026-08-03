Feature: Deterministic OpenRouter requests and responses
  OpenRouter calls must be testable without network access or live credentials.

  Scenario: A health document is sent to OpenRouter
    Given an OpenRouter endpoint and an injected HTTP transport
    When the client sends a document for extraction
    Then the request uses the configured endpoint and authorization
    And the timeout is 120 seconds
    And the request uses deterministic generation parameters
    And the strict health-extraction JSON schema is included
    And sensitive filename, name, date, and numeric source values are tokenized

  Scenario: OpenRouter cannot provide a complete extraction
    Given OpenRouter returns an authentication, rate-limit, server, transport, or decoding error
    When the client handles the response
    Then it reports the precise failure without returning partial health data

  Scenario: OpenRouter returns model content
    Given the content is clean JSON, repairable JSON, incomplete JSON, or plain text
    When the client handles the response
    Then valid content is detokenized
    And repairable JSON is repaired and detokenized
    And incomplete JSON is rejected with a bounded preview
    And non-JSON content uses plain-text detokenization
