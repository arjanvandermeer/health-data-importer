import assert from "node:assert/strict";
import test from "node:test";
import {
  paritySHA256,
  validateProviderParityChanges,
  validateProviderParitySnapshot,
} from "./check-provider-parity-governance.mjs";

function fixture() {
  const source = Buffer.from("Height 178 cm");
  const expectation = Buffer.from(JSON.stringify({ documentID: "sample" }));
  const openRouter = Buffer.from(JSON.stringify({
    schemaVersion: 1,
    documentID: "sample",
    provider: "openrouter",
    model: "fixture",
    response: { observations: [] },
  }));
  const apple = Buffer.from(JSON.stringify({
    schemaVersion: 1,
    documentID: "sample",
    provider: "apple-foundation",
    model: "fixture",
    response: { observations: [] },
  }));
  const report = Buffer.from(JSON.stringify({
    schemaVersion: 1,
    goldenRevision: 1,
    changeID: "initial-parity-change",
    reports: [{ documentID: "sample" }],
  }));
  const manifest = {
    schemaVersion: 1,
    suiteVersion: "v1",
    goldenRevision: 1,
    changeID: "initial-parity-change",
    goldenReportFile: "reports/report.json",
    goldenReportSHA256: paritySHA256(report),
    changes: [{
      id: "initial-parity-change",
      revision: 1,
      explanation: "Establish the initial provider parity fixture baseline.",
    }],
    documents: [{
      id: "sample",
      sourceFile: "Samples/sample.pdf",
      sourceSHA256: paritySHA256(source),
      expectationFile: "expectations/sample.json",
      expectationSHA256: paritySHA256(expectation),
      recordings: [
        { provider: "openrouter", responseFile: "responses/openrouter.json", responseSHA256: paritySHA256(openRouter) },
        { provider: "apple-foundation", responseFile: "responses/apple.json", responseSHA256: paritySHA256(apple) },
      ],
    }],
  };
  return {
    manifest,
    files: new Map([
      ["Samples/sample.pdf", source],
      ["expectations/sample.json", expectation],
      ["responses/openrouter.json", openRouter],
      ["responses/apple.json", apple],
      ["reports/report.json", report],
    ]),
  };
}

test("valid provider parity snapshot passes governance", () => {
  const { manifest, files } = fixture();
  assert.deepEqual(
    validateProviderParitySnapshot({ manifest, files, changelog: "initial-parity-change" }),
    [],
  );
});

test("provider parity snapshot rejects altered and unsafe fixtures", () => {
  const { manifest, files } = fixture();
  files.set("responses/openrouter.json", Buffer.from("altered"));
  manifest.documents[0].expectationFile = "../sample.json";
  const failures = validateProviderParitySnapshot({ manifest, files, changelog: "initial-parity-change" });
  assert.ok(failures.some(failure => failure.includes("unsafe or misplaced")));
  assert.ok(failures.some(failure => failure.includes("SHA-256")));
});

test("provider parity changes require a new revision, immutable record, and changelog", () => {
  const { manifest } = fixture();
  const failures = validateProviderParityChanges({
    manifest,
    baseManifest: structuredClone(manifest),
    changedGoldenFiles: ["TestCorpus/provider-parity/v1/reports/report.json"],
    changelogChanged: false,
  });
  assert.ok(failures.some(failure => failure.includes("goldenRevision")));
  assert.ok(failures.some(failure => failure.includes("changeID")));
  assert.ok(failures.some(failure => failure.includes("CHANGELOG")));
});
