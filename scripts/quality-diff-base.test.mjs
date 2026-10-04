import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { resolveQualityDiffBase, checkDiffHygiene } from "./quality-diff-base.mjs";
import { parseChangedLines } from "./check-coverage.mjs";

function repository(t) {
  const root = mkdtempSync(path.join(os.tmpdir(), "quality-base-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
  git("init", "-b", "main");
  git("config", "user.name", "Quality Test");
  git("config", "user.email", "quality@example.invalid");
  git("commit", "--allow-empty", "-m", "baseline");
  const baseline = git("rev-parse", "HEAD");
  git("update-ref", "refs/remotes/origin/main", baseline);
  const write = (name, text) => {
    mkdirSync(path.dirname(path.join(root, name)), { recursive: true });
    writeFileSync(path.join(root, name), text);
  };
  const commit = () => { git("add", "."); git("commit", "-m", "candidate"); };
  return { root, git, baseline, write, commit };
}

test("the shared base includes Swift and both fixture families from earlier commits", t => {
  const { root, git, baseline, write, commit } = repository(t);
  write("Sources/Core.swift", "let value = 1\n");
  write("TestCorpus/v2/expectations/example.json", "{}\n");
  write("TestCorpus/provider-parity/v1/responses/example.json", "{}\n");
  commit();
  write("later.txt", "second commit\n");
  commit();
  const base = resolveQualityDiffBase(root, {});
  assert.equal(base, baseline);
  assert.deepEqual([...parseChangedLines(git("diff", "--unified=0", base, "--", "Sources" )).keys()], ["Sources/Core.swift"]);
  for (const directory of ["TestCorpus/v2/expectations", "TestCorpus/provider-parity/v1/responses"]) {
    assert.match(git("diff", "--name-only", base, "--", directory), /example.json/);
    assert.equal(git("diff", "--name-only", "HEAD^", "--", directory), "");
  }
});

test("missing, ambiguous and non-ancestor baselines fail closed", t => {
  const { root, git, baseline, write, commit } = repository(t);
  assert.throws(() => resolveQualityDiffBase(root, {}), /Set QUALITY_DIFF_BASE/);
  assert.throws(() => resolveQualityDiffBase(root, { QUALITY_DIFF_BASE: "missing" }), /unavailable/);
  assert.throws(() => resolveQualityDiffBase(root, { QUALITY_DIFF_BASE: "" }), /reachable/);
  write("one", "one\n"); commit();
  const head = git("rev-parse", "HEAD");
  assert.throws(() => resolveQualityDiffBase(root, { QUALITY_DIFF_BASE: baseline, CORPUS_DIFF_BASE: head }), /same comparison/);
  git("checkout", "-b", "other", baseline);
  write("two", "two\n"); commit();
  assert.throws(() => resolveQualityDiffBase(root, { QUALITY_DIFF_BASE: head }), /unavailable/);
  git("update-ref", "-d", "refs/remotes/origin/main");
  assert.throws(() => resolveQualityDiffBase(root, {}), /unavailable/);
  assert.equal(resolveQualityDiffBase(root, { COVERAGE_DIFF_BASE: baseline, PARITY_DIFF_BASE: baseline }), baseline);
});

test("diff hygiene catches committed whitespace and local layers even when cancelled out", t => {
  const { root, git, baseline, write, commit } = repository(t);
  write("bad.txt", "bad trailing space \n"); commit();
  write("later.txt", "later\n"); commit();
  assert.throws(() => checkDiffHygiene(root, baseline), /trailing whitespace/);
  const current = git("rev-parse", "HEAD");
  write("staged.txt", "staged \n"); git("add", "staged.txt");
  write("staged.txt", "staged\n");
  assert.throws(() => checkDiffHygiene(root, current), /trailing whitespace/);
  git("add", "staged.txt");
  write("local.txt", "tracked\n"); git("add", "local.txt");
  write("local.txt", "unstaged \n");
  assert.throws(() => checkDiffHygiene(root, current), /trailing whitespace/);
  write("local.txt", "clean\n");
  assert.doesNotThrow(() => checkDiffHygiene(root, current));
});

test("the shell gate stops immediately when its comparison base is unavailable", t => {
  const { root } = repository(t);
  const env = { ...process.env, QUALITY_PROJECT_ROOT: root, QUALITY_SCOPE: "portable", QUALITY_DIFF_BASE: "missing" };
  for (const key of ["COVERAGE_DIFF_BASE", "CORPUS_DIFF_BASE", "PARITY_DIFF_BASE"]) delete env[key];
  const result = spawnSync("bash", [fileURLToPath(new URL("quality-gate.sh", import.meta.url))], { env, encoding: "utf8" });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Quality comparison unavailable/);
  assert.doesNotMatch(result.stdout, /Quality metric script tests|Quality gate passed/);
});
