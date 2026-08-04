import assert from "node:assert/strict";
import test from "node:test";
import {
  sha256,
  validateCorpusSnapshot,
  validateExpectationChanges,
} from "./check-corpus-governance.mjs";

function fixtureState({ revision = 2, changeID = "doc-r2", expectation = "{}" } = {}) {
  const source = "Heart rate: 72 bpm\n";
  const candidate = JSON.stringify({
    documentID: "doc",
    sourceSHA256: sha256(source),
    producer: { kind: "recorded-offline-candidate", name: "test", version: "1" },
  });
  const expectationObject = JSON.stringify({
    documentID: "doc",
    revision,
    changeID,
  });
  const expectationValue = expectation === "{}" ? expectationObject : expectation;
  const document = {
    id: "doc",
    sourceFile: "documents/doc.txt",
    expectationFile: "expectations/doc.expected.json",
    candidateFile: "candidates/doc.candidate.json",
    sourceSHA256: sha256(source),
    expectationSHA256: sha256(expectationValue),
    candidateSHA256: sha256(candidate),
    expectationRevision: revision,
    expectationChangeID: changeID,
  };
  const manifest = { schemaVersion: 2, corpusVersion: "v2", documents: [document] };
  const ledger = {
    schemaVersion: 1,
    changes: [{
      id: changeID,
      documentID: "doc",
      revision,
      expectationSHA256: document.expectationSHA256,
      explanation: "A sufficiently detailed expectation behavior change.",
    }],
  };
  const files = new Map([
    [document.sourceFile, source],
    [document.expectationFile, expectationValue],
    [document.candidateFile, candidate],
  ]);
  return { manifest, ledger, files, changelog: changeID, document };
}

test("snapshot integrity binds separate fixtures to manifest hashes and ledger rationale", () => {
  const state = fixtureState();
  assert.deepEqual(validateCorpusSnapshot(state), []);
});

test("snapshot integrity rejects candidate or expectation tampering", () => {
  const state = fixtureState();
  state.files.set(state.document.expectationFile, "tampered");
  assert.match(validateCorpusSnapshot(state).join("\n"), /expectation SHA-256/);
});

test("snapshot integrity binds candidate output to the source hash", () => {
  const state = fixtureState();
  const candidate = JSON.parse(state.files.get(state.document.candidateFile));
  candidate.sourceSHA256 = sha256("a different source");
  const encoded = JSON.stringify(candidate);
  state.files.set(state.document.candidateFile, encoded);
  state.document.candidateSHA256 = sha256(encoded);

  assert.match(validateCorpusSnapshot(state).join("\n"), /candidate source hash/);
});

test("changed expected truth requires a new revision and change id", () => {
  const current = fixtureState({ revision: 1, changeID: "doc-r1" });
  const base = fixtureState({ revision: 1, changeID: "doc-r1" });
  const failures = validateExpectationChanges({
    manifest: current.manifest,
    ledger: current.ledger,
    baseManifest: base.manifest,
    baseLedger: base.ledger,
    changedExpectationFiles: ["TestCorpus/v2/expectations/doc.expected.json"],
    changelog: current.changelog,
    changelogChanged: true,
  });
  assert.match(failures.join("\n"), /expectationRevision must increase/);
  assert.match(failures.join("\n"), /expectationChangeID must change/);
  assert.match(failures.join("\n"), /newly appended ledger entry/);
});

test("valid expectation revision requires an appended ledger record and changelog", () => {
  const current = fixtureState({ revision: 2, changeID: "doc-r2" });
  const base = fixtureState({ revision: 1, changeID: "doc-r1" });
  current.ledger.changes.unshift(base.ledger.changes[0]);
  assert.deepEqual(validateExpectationChanges({
    manifest: current.manifest,
    ledger: current.ledger,
    baseManifest: base.manifest,
    baseLedger: base.ledger,
    changedExpectationFiles: ["TestCorpus/v2/expectations/doc.expected.json"],
    changelog: current.changelog,
    changelogChanged: true,
  }), []);
});

test("changed expected truth fails when the changelog is untouched", () => {
  const current = fixtureState({ revision: 2, changeID: "doc-r2" });
  const base = fixtureState({ revision: 1, changeID: "doc-r1" });
  current.ledger.changes.unshift(base.ledger.changes[0]);
  const failures = validateExpectationChanges({
    manifest: current.manifest,
    ledger: current.ledger,
    baseManifest: base.manifest,
    baseLedger: base.ledger,
    changedExpectationFiles: ["TestCorpus/v2/expectations/doc.expected.json"],
    changelog: current.changelog,
    changelogChanged: false,
  });
  assert.match(failures.join("\n"), /without changing TestCorpus\/CHANGELOG.md/);
});

test("the expectation change ledger is append-only", () => {
  const current = fixtureState({ revision: 2, changeID: "doc-r2" });
  const base = fixtureState({ revision: 1, changeID: "doc-r1" });
  base.ledger.changes[0].explanation = "Original immutable explanation with enough detail.";
  current.ledger.changes.push({ ...base.ledger.changes[0], explanation: "Rewritten explanation is forbidden." });
  const failures = validateExpectationChanges({
    manifest: current.manifest,
    ledger: current.ledger,
    baseManifest: base.manifest,
    baseLedger: base.ledger,
    changedExpectationFiles: [],
    changelog: current.changelog,
    changelogChanged: true,
  });
  assert.match(failures.join("\n"), /immutable and was rewritten/);
});
