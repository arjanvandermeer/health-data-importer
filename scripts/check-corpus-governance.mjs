import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

export function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

export function validateCorpusSnapshot({ manifest, ledger, files, changelog }) {
  const failures = [];
  if (manifest.schemaVersion !== 2) failures.push("v2 manifest schemaVersion must be 2");
  if (manifest.corpusVersion !== "v2") failures.push("v2 manifest corpusVersion must be v2");
  if (ledger.schemaVersion !== 1) failures.push("expectation ledger schemaVersion must be 1");

  const documents = manifest.documents ?? [];
  const changes = ledger.changes ?? [];
  const documentIDs = new Set();
  const fixturePaths = new Set();
  const changeIDs = new Set();

  for (const change of changes) {
    if (changeIDs.has(change.id)) failures.push(`duplicate expectation change id: ${change.id}`);
    changeIDs.add(change.id);
  }

  for (const document of documents) {
    if (documentIDs.has(document.id)) failures.push(`duplicate corpus document id: ${document.id}`);
    documentIDs.add(document.id);

    for (const [field, expectedPrefix] of [
      ["sourceFile", "documents/"],
      ["expectationFile", "expectations/"],
      ["candidateFile", "candidates/"],
    ]) {
      const fixturePath = document[field];
      if (typeof fixturePath !== "string" || !fixturePath.startsWith(expectedPrefix) || fixturePath.includes("..")) {
        failures.push(`${document.id}: unsafe or misplaced ${field}`);
      }
      if (fixturePaths.has(fixturePath)) failures.push(`fixture path is reused: ${fixturePath}`);
      fixturePaths.add(fixturePath);
    }

    const source = files.get(document.sourceFile);
    const expectation = files.get(document.expectationFile);
    const candidate = files.get(document.candidateFile);
    for (const [kind, value, expectedHash] of [
      ["source", source, document.sourceSHA256],
      ["expectation", expectation, document.expectationSHA256],
      ["candidate", candidate, document.candidateSHA256],
    ]) {
      if (value === undefined) {
        failures.push(`${document.id}: missing ${kind} fixture`);
      } else if (sha256(value) !== expectedHash) {
        failures.push(`${document.id}: ${kind} SHA-256 does not match the manifest`);
      }
    }

    const expectedObject = parseJSON(expectation, `${document.id} expectation`, failures);
    const candidateObject = parseJSON(candidate, `${document.id} candidate`, failures);
    if (expectedObject) {
      if (expectedObject.documentID !== document.id) failures.push(`${document.id}: expectation documentID mismatch`);
      if (expectedObject.revision !== document.expectationRevision) failures.push(`${document.id}: expectation revision mismatch`);
      if (expectedObject.changeID !== document.expectationChangeID) failures.push(`${document.id}: expectation changeID mismatch`);
    }
    if (candidateObject) {
      if (candidateObject.documentID !== document.id) failures.push(`${document.id}: candidate documentID mismatch`);
      if (candidateObject.sourceSHA256 !== document.sourceSHA256) {
        failures.push(`${document.id}: candidate source hash does not match the document source`);
      }
      const producer = candidateObject.producer ?? {};
      if (!producer.kind || !producer.name || !producer.version) {
        failures.push(`${document.id}: candidate provenance is incomplete`);
      }
    }

    const change = changes.find(candidateChange => candidateChange.id === document.expectationChangeID);
    if (!change) {
      failures.push(`${document.id}: expectation change ledger entry is missing`);
    } else {
      if (change.documentID !== document.id) failures.push(`${document.id}: ledger documentID mismatch`);
      if (change.revision !== document.expectationRevision) failures.push(`${document.id}: ledger revision mismatch`);
      if (change.expectationSHA256 !== document.expectationSHA256) failures.push(`${document.id}: ledger expectation hash mismatch`);
      if (typeof change.explanation !== "string" || change.explanation.trim().length < 20) {
        failures.push(`${document.id}: ledger explanation must describe the behavior change`);
      }
    }
    if (!changelog.includes(document.expectationChangeID)) {
      failures.push(`${document.id}: changelog does not name ${document.expectationChangeID}`);
    }
  }
  return failures;
}

export function validateExpectationChanges({
  manifest,
  ledger,
  baseManifest,
  baseLedger,
  changedExpectationFiles,
  changelog,
  changelogChanged,
}) {
  const failures = [];
  const currentDocuments = manifest.documents ?? [];
  const baseDocuments = baseManifest?.documents ?? [];
  const currentChanges = ledger.changes ?? [];
  const baseChanges = baseLedger?.changes ?? [];
  const baseChangeIDs = new Set(baseChanges.map(change => change.id));

  for (const baseChange of baseChanges) {
    const currentChange = currentChanges.find(change => change.id === baseChange.id);
    if (!currentChange) {
      failures.push(`expectation ledger entry was deleted instead of retained: ${baseChange.id}`);
    } else if (JSON.stringify(currentChange) !== JSON.stringify(baseChange)) {
      failures.push(`expectation ledger entry is immutable and was rewritten: ${baseChange.id}`);
    }
  }

  if (changedExpectationFiles.length === 0) return failures;

  if (!changelogChanged) failures.push("expectation fixtures changed without changing TestCorpus/CHANGELOG.md");

  for (const repositoryPath of changedExpectationFiles) {
    const relativePath = repositoryPath.replace(/^TestCorpus\/v2\//, "");
    const current = currentDocuments.find(document => document.expectationFile === relativePath);
    if (!current) {
      failures.push(`changed expectation is not referenced by the v2 manifest: ${repositoryPath}`);
      continue;
    }
    const previous = baseDocuments.find(document => document.id === current.id);
    if (previous && current.expectationRevision <= previous.expectationRevision) {
      failures.push(`${current.id}: expectationRevision must increase when expected truth changes`);
    }
    if (previous && current.expectationChangeID === previous.expectationChangeID) {
      failures.push(`${current.id}: expectationChangeID must change when expected truth changes`);
    }
    if (baseChangeIDs.has(current.expectationChangeID)) {
      failures.push(`${current.id}: expectationChangeID must name a newly appended ledger entry`);
    }

    const change = currentChanges.find(candidate => candidate.id === current.expectationChangeID);
    if (!change) {
      failures.push(`${current.id}: new expectation change ledger entry is missing`);
    } else if (change.expectationSHA256 !== current.expectationSHA256) {
      failures.push(`${current.id}: new ledger entry does not name the current expectation hash`);
    }
    if (!changelog.includes(current.expectationChangeID)) {
      failures.push(`${current.id}: changelog does not include the new expectationChangeID`);
    }
  }
  return failures;
}

function parseJSON(value, label, failures) {
  if (value === undefined) return undefined;
  try {
    return JSON.parse(value);
  } catch (error) {
    failures.push(`${label} is not valid JSON: ${error.message}`);
    return undefined;
  }
}

function git(projectRoot, args, { allowFailure = false } = {}) {
  const result = spawnSync("git", args, { cwd: projectRoot, encoding: "utf8" });
  if (!allowFailure && result.status !== 0) throw new Error(result.stderr.trim() || `git ${args.join(" ")} failed`);
  return result;
}

function readBaseJSON(projectRoot, base, repositoryPath) {
  const result = git(projectRoot, ["show", `${base}:${repositoryPath}`], { allowFailure: true });
  if (result.status !== 0) return undefined;
  return JSON.parse(result.stdout);
}

function resolveDiffBase(projectRoot) {
  const configured = process.env.CORPUS_DIFF_BASE ?? process.env.COVERAGE_DIFF_BASE;
  if (configured) return configured;
  const dirty = git(projectRoot, ["diff", "--quiet", "HEAD", "--", "TestCorpus"], { allowFailure: true });
  return dirty.status === 1 ? "HEAD" : "HEAD^";
}

function main() {
  const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
  const gateRoot = path.resolve(scriptDirectory, "..");
  const projectRoot = path.resolve(process.env.QUALITY_PROJECT_ROOT ?? gateRoot);
  const corpusRoot = path.join(projectRoot, "TestCorpus", "v2");
  const manifest = JSON.parse(fs.readFileSync(path.join(corpusRoot, "manifest.json"), "utf8"));
  const ledger = JSON.parse(fs.readFileSync(path.join(projectRoot, "TestCorpus", "expectation-changes.json"), "utf8"));
  const changelog = fs.readFileSync(path.join(projectRoot, "TestCorpus", "CHANGELOG.md"), "utf8");
  const files = new Map();
  for (const document of manifest.documents ?? []) {
    for (const fixturePath of [document.sourceFile, document.expectationFile, document.candidateFile]) {
      const absolutePath = path.resolve(corpusRoot, fixturePath);
      const corpusPrefix = `${path.resolve(corpusRoot)}${path.sep}`;
      if (absolutePath.startsWith(corpusPrefix) && fs.existsSync(absolutePath)) {
        files.set(fixturePath, fs.readFileSync(absolutePath));
      }
    }
  }

  const base = resolveDiffBase(projectRoot);
  const changed = git(projectRoot, [
    "diff", "--name-only", "--diff-filter=ACMRD", base, "--", "TestCorpus/v2/expectations",
  ]).stdout.trim().split("\n").filter(Boolean);
  const changelogDiff = git(
    projectRoot,
    ["diff", "--quiet", base, "--", "TestCorpus/CHANGELOG.md"],
    { allowFailure: true },
  );
  const failures = [
    ...validateCorpusSnapshot({ manifest, ledger, files, changelog }),
    ...validateExpectationChanges({
      manifest,
      ledger,
      baseManifest: readBaseJSON(projectRoot, base, "TestCorpus/v2/manifest.json"),
      baseLedger: readBaseJSON(projectRoot, base, "TestCorpus/expectation-changes.json"),
      changedExpectationFiles: changed,
      changelog,
      changelogChanged: changelogDiff.status === 1,
    }),
  ];

  console.log(`Corpus governance diff base: ${base}`);
  if (failures.length > 0) {
    for (const failure of failures) console.error(`Corpus governance failure: ${failure}`);
    process.exitCode = 1;
  } else {
    console.log(`Corpus governance passed for ${manifest.documents.length} documents.`);
  }
}

if (path.resolve(process.argv[1] ?? "") === fileURLToPath(import.meta.url)) {
  try {
    main();
  } catch (error) {
    console.error(`Corpus governance failed: ${error.message}`);
    process.exitCode = 2;
  }
}
