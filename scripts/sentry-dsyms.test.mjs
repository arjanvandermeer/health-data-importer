import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";

const hook = path.resolve(import.meta.dirname, "../iOS/ci_scripts/ci_post_xcodebuild.sh");
const uploader = path.join(path.dirname(hook), "upload_sentry_dsyms.sh");
const secret = "synthetic-upload-credential";
function fixture(t) {
  const root = mkdtempSync(path.join(tmpdir(), "sentry-upload-test-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const bin = path.join(root, "bin");
  mkdirSync(bin);
  const archive = path.join(root, "Archive with spaces.xcarchive");
  const dwarf = path.join(archive, "dSYMs/HealthDataImporterIOS.app.dSYM/Contents/Resources/DWARF");
  mkdirSync(dwarf, { recursive: true });
  writeFileSync(path.join(dwarf, "HealthDataImporterIOS"), "synthetic symbols");
  const cli = path.join(root, "fake-cli");
  const calls = path.join(root, "calls");
  writeFileSync(cli, `#!/bin/sh
[ "$4" = check ] && exit 0
printf '%s\\n' "$@" > '${calls}'
[ "$SENTRY_AUTH_TOKEN" = '${secret}' ] || exit 8
[ "$SENTRY_ORG" = test-org ] || exit 8
[ "$SENTRY_PROJECT" = test-project ] || exit 8
[ -z "\${SENTRY_ALLOW_FAILURE:-}" ] || exit 8
echo "${secret}" >&2
exit 0
`, { mode: 0o700 });
  writeFileSync(path.join(bin, "curl"), `#!/bin/sh
[ -z "\${SENTRY_AUTH_TOKEN:-}" ] || exit 8
printf '%s\\n' "$@" > '${root}/download-args'
while [ "$#" -gt 0 ]; do
  if [ "$1" = --output ]; then cp '${cli}' "$2"; exit 0; fi
  shift
done
exit 8
`, { mode: 0o700 });
  writeFileSync(path.join(bin, "shasum"), `#!/bin/sh
cat > '${root}/checksum'
exit 0
`, { mode: 0o700 });
  const env = { PATH: `${bin}:${process.env.PATH}`, TMPDIR: root,
    CI_XCODEBUILD_ACTION: "archive", CI_XCODEBUILD_EXIT_CODE: "0", CI_ARCHIVE_PATH: archive,
    SENTRY_AUTH_TOKEN: secret, SENTRY_ORG: "test-org", SENTRY_PROJECT: "test-project",
    SENTRY_ALLOW_FAILURE: "1", SENTRY_LOG_LEVEL: "debug" };
  const run = (overrides = {}, script = uploader) => spawnSync("sh", [script], {
    env: { ...env, ...overrides }, encoding: "utf8",
  });
  return { root, bin, archive, cli, calls, run };
}

test("upload pins checksum, waits for processing, and hides credentials", t => {
  const f = fixture(t), result = f.run();
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /processing completed/);
  assert.doesNotMatch(result.stdout + result.stderr, new RegExp(secret));
  assert.deepEqual(readFileSync(f.calls, "utf8").trim().split("\n"), [
    "--url", "https://sentry.io", "debug-files", "upload", "--type", "dsym", "--no-sources", "--wait", `${f.archive}/dSYMs`]);
  assert.match(readFileSync(path.join(f.root, "download-args"), "utf8"), /releases\/download\/3\.7\.0\/sentry-cli-Darwin-universal/);
  assert.equal(readFileSync(path.join(f.root, "checksum"), "utf8"),
    "10ccaaa39e6eee2b52034546f5f617533fdc76c64aa75c3038887045da1a367d  sentry-cli\n");
});
test("non-archive and failed actions skip without credentials or networking", t => {
  const f = fixture(t);
  for (const overrides of [{ CI_XCODEBUILD_ACTION: "build" }, { CI_XCODEBUILD_ACTION: "test" },
    { CI_XCODEBUILD_EXIT_CODE: "65" }, { CI_XCODEBUILD_EXIT_CODE: "" }]) {
    assert.equal(f.run({ ...overrides, SENTRY_AUTH_TOKEN: "" }).status, 0);
  }
  assert.equal(existsSync(path.join(f.root, "download-args")), false);
});
test("missing configuration fails before download", t => {
  const f = fixture(t);
  for (const key of ["SENTRY_AUTH_TOKEN", "SENTRY_ORG", "SENTRY_PROJECT", "CI_ARCHIVE_PATH"]) {
    const r = f.run({ [key]: "" });
    assert.equal(r.status, 1);
    assert.match(r.stderr, new RegExp(key));
    assert.doesNotMatch(r.stderr, new RegExp(secret));
  }
  assert.equal(existsSync(path.join(f.root, "download-args")), false);
});
test("missing app symbols cannot report success", t => {
  const f = fixture(t);
  rmSync(path.join(f.archive, "dSYMs"), { recursive: true });
  assert.equal(f.run().status, 1);
  assert.equal(existsSync(f.calls), false);
});
test("download and checksum failures stop before CLI execution", t => {
  for (const tool of ["curl", "shasum"]) {
    const f = fixture(t);
    writeFileSync(path.join(f.bin, tool), `#!/bin/sh\necho '${secret}' >&2\nexit 1\n`);
    const r = f.run();
    assert.equal(r.status, 1);
    assert.equal(existsSync(f.calls), false);
    assert.doesNotMatch(r.stderr + r.stdout, new RegExp(secret));
  }
});
test("upload failure propagates through the Xcode hook with sanitized output", t => {
  const f = fixture(t);
  writeFileSync(f.cli, `#!/bin/sh\n[ "$4" = check ] && exit 0\necho '${secret}' >&2\nexit 1\n`);
  const r = f.run({}, hook);
  assert.equal(r.status, 1);
  assert.match(r.stderr, /upload or server processing failed/);
  assert.doesNotMatch(r.stderr + r.stdout, new RegExp(secret));
});
test("optional notes failure does not prevent required upload", t => {
  const f = fixture(t);
  const r = f.run({ CI_APP_STORE_SIGNED_APP_PATH: f.archive, CI_COMMIT: "missing-commit" }, hook);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /continuing without build notes/);
  assert.equal(existsSync(f.calls), true);
});

test("unusable debug information fails before upload", t => {
  const f = fixture(t);
  writeFileSync(f.cli, "#!/bin/sh\nexit 1\n");
  const r = f.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /invalid or unusable/);
  assert.equal(existsSync(f.calls), false);
});
