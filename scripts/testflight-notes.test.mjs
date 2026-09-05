import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";

const repositoryRoot = path.resolve(import.meta.dirname, "..");
const scriptPath = path.join(repositoryRoot, "iOS", "ci_scripts", "generate_testflight_notes.sh");

function git(repository, ...arguments_) {
  return execFileSync("git", arguments_, { cwd: repository, encoding: "utf8" }).trim();
}

function makeRepository() {
  const repository = mkdtempSync(path.join(tmpdir(), "health-importer-testflight-notes-"));
  git(repository, "init", "-q");
  git(repository, "config", "user.name", "Test Author");
  git(repository, "config", "user.email", "test@example.com");

  execFileSync("sh", ["-c", "printf seed > change.txt"], { cwd: repository });
  git(repository, "add", "change.txt");
  git(repository, "commit", "-q", "-m", "Seed repository");
  const base = git(repository, "rev-parse", "HEAD");

  execFileSync("sh", ["-c", "printf baseline > change.txt"], { cwd: repository });
  git(repository, "add", "change.txt");
  git(repository, "commit", "-q", "-m", "Baseline build (#114)", "-m", "Fixes #99");
  const baseline = git(repository, "rev-parse", "HEAD");

  execFileSync("sh", ["-c", "printf current > change.txt"], { cwd: repository });
  git(repository, "add", "change.txt");
  git(
    repository,
    "commit",
    "-q",
    "-m",
    "Import reviewed HealthKit metrics (#115)",
    "-m",
    "Fixes #100"
  );
  return { repository, base, baseline, head: git(repository, "rev-parse", "HEAD") };
}

function runScript({ repository, head, outputDirectory, action = "archive", exitCode = "0", base }) {
  const signedApp = path.join(repository, "Signed.app");
  mkdirSync(signedApp, { recursive: true });
  execFileSync("sh", [scriptPath], {
    cwd: repository,
    env: {
      ...process.env,
      CI_APP_STORE_SIGNED_APP_PATH: signedApp,
      CI_BUILD_NUMBER: "42",
      CI_COMMIT: head,
      CI_XCODEBUILD_ACTION: action,
      CI_XCODEBUILD_EXIT_CODE: exitCode,
      TESTFLIGHT_BASE_COMMIT: base ?? "",
      TESTFLIGHT_NOTES_DIRECTORY: outputDirectory,
      TESTFLIGHT_REPOSITORY_ROOT: repository,
      TESTFLIGHT_REPOSITORY_URL: "https://github.com/example/health-data-importer",
    },
  });
}

test("Xcode Cloud notes describe only the current build change with linked issue provenance", () => {
  assert.equal(statSync(scriptPath).mode & 0o111, 0o111);
  const { repository, head } = makeRepository();
  const outputDirectory = path.join(repository, "TestFlight");

  runScript({ repository, head, outputDirectory });

  const notes = readFileSync(path.join(outputDirectory, "WhatToTest.en-US.txt"), "utf8");
  assert.match(notes, /^Build 42 changes to test/m);
  assert.match(notes, /Import reviewed HealthKit metrics \(#115\)/);
  assert.match(notes, /Issue #100: https:\/\/github\.com\/example\/health-data-importer\/issues\/100/);
  assert.match(notes, /Pull request #115: https:\/\/github\.com\/example\/health-data-importer\/pull\/115/);
  assert.match(notes, new RegExp(`Commit ${head.slice(0, 7)}: https://github\\.com/example/health-data-importer/commit/${head}`));
  assert.doesNotMatch(notes, /Baseline build|Issue #99|Pull request #114/);
});

test("an explicit base commit includes every change in a batched build", () => {
  const { repository, base, head } = makeRepository();
  const outputDirectory = path.join(repository, "TestFlight");

  runScript({ repository, head, outputDirectory, base });

  const notes = readFileSync(path.join(outputDirectory, "WhatToTest.en-US.txt"), "utf8");
  assert.match(notes, /Baseline build \(#114\)/);
  assert.match(notes, /Import reviewed HealthKit metrics \(#115\)/);
});

test("a shallow Xcode Cloud checkout generates notes without requiring the parent object", () => {
  const { repository } = makeRepository();
  const cloneParent = mkdtempSync(path.join(tmpdir(), "health-importer-shallow-clone-"));
  const shallowRepository = path.join(cloneParent, "repository");
  execFileSync(
    "git",
    ["clone", "-q", "--depth", "1", `file://${repository}`, shallowRepository]
  );
  const head = git(shallowRepository, "rev-parse", "HEAD");
  const outputDirectory = path.join(shallowRepository, "TestFlight");

  runScript({ repository: shallowRepository, head, outputDirectory });

  const notes = readFileSync(path.join(outputDirectory, "WhatToTest.en-US.txt"), "utf8");
  assert.match(notes, /Import reviewed HealthKit metrics \(#115\)/);
  assert.doesNotMatch(notes, /Baseline build/);
});

test("optional TestFlight notes cannot fail an otherwise successful archive", () => {
  const { repository } = makeRepository();
  const outputDirectory = path.join(repository, "TestFlight");

  assert.doesNotThrow(() => {
    runScript({ repository, head: "missing-commit", outputDirectory });
  });
  assert.throws(() => statSync(path.join(outputDirectory, "WhatToTest.en-US.txt")));
});

test("non-archive and failed archive actions do not publish tester notes", () => {
  const { repository, head } = makeRepository();
  const buildOutput = path.join(repository, "BuildNotes");
  const failedOutput = path.join(repository, "FailedNotes");

  runScript({ repository, head, outputDirectory: buildOutput, action: "build" });
  runScript({ repository, head, outputDirectory: failedOutput, exitCode: "65" });

  assert.throws(() => statSync(path.join(buildOutput, "WhatToTest.en-US.txt")));
  assert.throws(() => statSync(path.join(failedOutput, "WhatToTest.en-US.txt")));
});
