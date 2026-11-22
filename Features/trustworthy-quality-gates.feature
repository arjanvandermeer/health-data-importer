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

  Scenario: Mutation tooling must activate real mutations
    Given an immutable reviewed source archive and dependency lockfile
    When mutation testing is dispatched
    Then both checksums are verified before building the tool
    And known assertion kills and a survivor are required before testing the project
    And nested mutations and complete ternary branches must activate correctly
    And the tool runs in a disposable copy without inherited credentials
    And missing, unknown or incomplete outcomes fail instead of producing a score
    And JSON, HTML, survivor Markdown and failure logs are retained

  Scenario: iOS checks execute the complete app test scheme
    Given an available iPhone simulator
    When the authoritative Apple quality gate runs
    Then the complete iOS UI test scheme runs once with local ad-hoc signing
    And each run owns a fresh simulator so concurrent checkouts cannot replace its test runner
    And CloudKit entitlements remain available to the production root
    And test failure fails the required PR quality status
    And the test result bundle is retained on success or failure

  Scenario: Missing or incomplete iOS execution is not success
    Given no available iPhone runtime or an empty or skipped test result
    When the authoritative Apple quality gate runs
    Then it fails without falling back to a build-only check or retrying to green

  Scenario: Release proxy configuration is parsed before shipping
    Given a release endpoint and a synthetic proxy token
    When app environment generation validates the release
    Then a valid HTTPS proxy URL ending in /v1/chat/completions is accepted
    And equivalent direct OpenRouter hosts and malformed URLs are rejected
    And embedded credentials, queries, and fragments are rejected
    And errors contain neither the supplied endpoint nor token

  Scenario: Settings UI regressions reflect the current controls
    Given Settings can scroll beyond the first screen
    Then Face ID checks reveal the security section before asserting enabled and unavailable states
    And Developer Tools controls sample installation and its feedback
    And turning processing debug buttons off does not hide sample installation
    And turning Developer Tools off hides sample installation, feedback, export, and the debug toggle
    And re-enabling Developer Tools preserves the saved debug preference

  Scenario: Additional hosted live validation preserves all outcomes
    Given an explicitly requested full matrix with five repetitions and an OpenRouter credential
    When multiple-date, hosted catalog, and workbook validation run
    Then each suite receives the predeclared repetition count and executes once
    And failure in one suite does not prevent the other suites from executing
    And any suite failure or failure to retain its log fails the job
    And synthetic logs and suite exit statuses are retained for 14 days
    And the inference deadline leaves time to retain partial evidence before the job deadline
    And invalid counts or missing credentials fail before any provider request
    And the scheduled canary scope is unchanged

  Scenario: Corrupt saved model selection blocks import on the current home screen
    Given the persisted user-owned model selection is corrupt
    When Upload Health Document is tapped
    Then the blocking error screen shows Model unavailable and the setup instruction
    And neither the document browser nor an analysis retry is available
