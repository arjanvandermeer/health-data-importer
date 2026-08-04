Feature: Trustworthy quality gates
  A check must never look successful when it was skipped, crashed, timed out,
  or ran against an unreviewed dependency.

  Scenario: Coverage protects more than lines
    Given Swift coverage output and a source diff
    Then overall and critical-file line, function, and region thresholds apply
    And at least 90 percent of changed executable lines are covered

  Scenario: Disabled live tests are visible
    Given live model testing is not enabled
    When the offline Swift suite runs
    Then live tests are reported as skipped with a reason

  Scenario: Required live configuration is absent
    Given the live canary has no OpenRouter API key
    Then it fails instead of reporting a successful skip

  Scenario: Mutation infrastructure is not an assertion
    Given a mutation runner crashes or times out
    Then the mutant is not counted as killed
    And surviving mutants are written as actionable file and line output

  Scenario: Mutation tooling is unreviewed
    Given no exact reviewed mutation-runner artifact is pinned
    Then installation and execution remain disabled
    And the workflow reports the check as unavailable
