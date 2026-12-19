import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { checkIOSTestResults } from "./check-ios-test-results.mjs";

const root = path.resolve(import.meta.dirname, "..");
const deviceID = "11111111-1111-1111-1111-111111111111";
const isolatedID = "22222222-2222-2222-2222-222222222222";

for (const [exitCode, cleanupCode] of [[0, 0], [65, 0], [0, 1], [65, 1]]) {
  test(`iOS gate preserves test exit ${exitCode} and artifacts when simulator cleanup exits ${cleanupCode}`, () => {
    const temporary = mkdtempSync(path.join(tmpdir(), "ios-gate-contract-"));
    try {
      const bin = path.join(temporary, "bin");
      mkdirSync(bin);
      const inventory = JSON.stringify({ devices: { "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
        { name: "iPhone 17 Pro", udid: deviceID, isAvailable: true, deviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro" },
      ] } });
      writeFileSync(path.join(bin, "xcrun"), `#!/bin/sh
printf '%s\\n' "$*" >> "$SIMULATOR_COMMANDS"
case "$1 $2" in
  'simctl list')
cat <<'JSON'
${inventory}
JSON
;;
  'simctl create') echo '${isolatedID}' ;;
  'simctl shutdown') exit 0 ;;
  'simctl delete') exit ${cleanupCode} ;;
  'xcresulttool get')
printf '%s\\n' '{"result":"Passed","totalTestCount":2,"passedTests":2,"failedTests":0,"skippedTests":0,"expectedFailures":0}'
;;
  *) exit 99 ;;
esac
`, { mode: 0o755 });
      writeFileSync(path.join(bin, "xcodebuild"), `#!/bin/bash
printf '%s\\n' "$@" >> "$INVOCATION_FILE"
while (( $# )); do
  if [[ "$1" == '-resultBundlePath' ]]; then
    mkdir -p "$2"
    printf 'synthetic test result' > "$2/result.txt"
  fi
  shift
done
exit ${exitCode}
`, { mode: 0o755 });
      const invocation = path.join(temporary, "invocation");
      const artifacts = path.join(temporary, "artifacts");
      const result = spawnSync("bash", ["scripts/test-ios.sh", root, path.join(temporary, "derived")], {
        cwd: root, encoding: "utf8",
        env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, INVOCATION_FILE: invocation,
          QUALITY_ARTIFACTS_DIR: artifacts, IOS_TEST_TEMPLATE_ID: deviceID, SIMULATOR_COMMANDS: path.join(temporary, "simulator-commands") },
      });
      assert.equal(result.status, exitCode || cleanupCode, result.stderr);
      const args = readFileSync(invocation, "utf8").trim().split("\n");
      assert.equal(args.filter(value => value === "test").length, 1);
      assert.equal(args.at(-1), "test");
      assert.ok(args.includes(`platform=iOS Simulator,id=${isolatedID}`));
      assert.ok(args.includes("CODE_SIGNING_ALLOWED=YES"));
      assert.ok(args.includes("CODE_SIGN_IDENTITY=-"));
      assert.equal(args[args.indexOf("-parallel-testing-enabled") + 1], "NO");
      assert.ok(!args.some(value => /only-testing|skip-testing|retry|test-iterations|CODE_SIGNING_ALLOWED=NO/.test(value)));
      const simulatorCommands = readFileSync(path.join(temporary, "simulator-commands"), "utf8");
      assert.match(simulatorCommands, /simctl create Health Importer quality .* com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-26-0/);
      assert.ok(simulatorCommands.includes(`simctl shutdown ${isolatedID}`));
      assert.ok(simulatorCommands.includes(`simctl delete ${isolatedID}`));
      assert.ok(!simulatorCommands.includes(`simctl delete ${deviceID}`));
      const results = readdirSync(artifacts);
      assert.equal(results.length, 1);
      assert.equal(readFileSync(path.join(artifacts, results[0], "results.xcresult/result.txt"), "utf8"), "synthetic test result");
    } finally {
      rmSync(temporary, { recursive: true, force: true });
    }
  });
}

test("the authoritative gate and both Apple workflows enforce and retain iOS test results", () => {
  const gate = readFileSync(path.join(root, "scripts/quality-gate.sh"), "utf8");
  assert.match(gate, /"\$gate_root\/scripts\/test-ios\.sh" "\$project_root" "\$derived_data"/);
  assert.doesNotMatch(gate, /CODE_SIGNING_ALLOWED=NO|generic\/platform=iOS Simulator/);
  for (const filename of ["ci.yml", "openrouter-pr-review.yml"]) {
    const workflow = readFileSync(path.join(root, ".github/workflows", filename), "utf8");
    assert.match(workflow, /runs-on: macos-latest\n    timeout-minutes: 60\n/);
    assert.match(workflow, /QUALITY_SCOPE: apple\n\s+QUALITY_ARTIFACTS_DIR:/);
    assert.match(workflow, /name: Retain iOS test results\n\s+if: always\(\)\n\s+uses: actions\/upload-artifact@[a-f0-9]{40}/);
    assert.match(workflow, /path: \$\{\{ runner.temp \}\}\/quality-artifacts/);
  }
});


test("iOS result validation rejects empty, partial, skipped, expected-failure, or failed suites", () => {
  const valid = { result: "Passed", totalTestCount: 2, passedTests: 2, failedTests: 0, skippedTests: 0, expectedFailures: 0 };
  assert.match(checkIOSTestResults(valid), /2 tests passed/);
  for (const override of [
    { totalTestCount: 0, passedTests: 0 }, { skippedTests: 1 }, { failedTests: 1 },
    { expectedFailures: 1 }, { passedTests: 1 }, { result: "Failed" }, { totalTestCount: "2" },
  ]) assert.throws(() => checkIOSTestResults({ ...valid, ...override }), /nonempty, fully passing/);
  assert.throws(() => checkIOSTestResults({}), /nonempty, fully passing/);
});
