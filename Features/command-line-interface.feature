Feature: Command-line interface
  The executable must expose deterministic commands, output streams, and exit codes.

  Scenario: Import succeeds but archiving fails
    Given extraction returns validated health data
    And storing the original file fails
    When the import command runs
    Then validated output is written to stdout
    And an archive warning is written to stderr
    And the exit code is zero

  Scenario: Stored files are managed through the CLI
    Given an archived file whose name contains spaces, Unicode, tabs, and newlines
    When files list, retrieve, and delete are run as subprocesses
    Then list metadata is written to stdout with control characters escaped
    And retrieve restores the original bytes
    And delete removes the stored file
    And every successful exit code is zero

  Scenario: CLI input is invalid
    Given arguments are unknown, missing, or contain an invalid stored-file UUID
    Or a requested input or archived file is missing
    Or required OpenRouter credentials are missing
    When the executable runs
    Then the exit code is one
    And the error and applicable help text are written to stderr

  Scenario: Help is requested
    When the executable runs with --help
    Then the complete usage text is written to stdout
    And stderr is empty
    And the exit code is zero
