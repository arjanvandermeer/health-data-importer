import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

export function paritySHA256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

export function validateProviderParitySnapshot({ manifest, files, changelog }) {
  const failures = [];
  if (manifest.schemaVersion !== 1) failures.push("provider parity manifest schemaVersion must be 1");
  if (manifest.suiteVersion !== "v1") failures.push("provider parity suiteVersion must be v1");
  if (!Number.isInteger(manifest.goldenRevision) || manifest.goldenRevision < 1) {
    failures.push("provider parity goldenRevision must be a positive integer");
  }
  if (typeof manifest.changeID !== "string" || manifest.changeID.trim() === "") {
    failures.push("provider parity changeID is required");
  }

  const changes = manifest.changes ?? [];
  const changeIDs = new Set();
  for (const change of changes) {
    if (changeIDs.has(change.id)) failures.push(`duplicate provider parity change id: ${change.id}`);
    changeIDs.add(change.id);
  }
  const currentChange = changes.find(change => change.id === manifest.changeID);
  if (!currentChange) {
    failures.push(`provider parity change record is missing: ${manifest.changeID}`);
  } else {
    if (currentChange.revision !== manifest.goldenRevision) failures.push("provider parity change revision mismatch");
    if (typeof currentChange.explanation !== "string" || currentChange.explanation.trim().length < 20) {
      failures.push("provider parity change explanation must describe the behavior change");
    }
  }
  if (!changelog.includes(manifest.changeID ?? "")) {
    failures.push(`provider parity changelog does not name ${manifest.changeID}`);
  }

  checkPath(manifest.goldenReportFile, "reports/", "goldenReportFile", failures);
  checkHash(files, manifest.goldenReportFile, manifest.goldenReportSHA256, "golden report", failures);
  const report = parseJSON(files.get(manifest.goldenReportFile), "provider parity golden report", failures);
  if (report) {
    if (report.schemaVersion !== 1) failures.push("provider parity golden report schemaVersion must be 1");
    if (report.goldenRevision !== manifest.goldenRevision) failures.push("provider parity report revision mismatch");
    if (report.changeID !== manifest.changeID) failures.push("provider parity report changeID mismatch");
  }

  const documentIDs = new Set();
  for (const document of manifest.documents ?? []) {
    if (documentIDs.has(document.id)) failures.push(`duplicate provider parity document id: ${document.id}`);
    documentIDs.add(document.id);
    checkPath(document.sourceFile, "Samples/", `${document.id} sourceFile`, failures);
    checkPath(document.expectationFile, "expectations/", `${document.id} expectationFile`, failures);
    checkHash(files, document.sourceFile, document.sourceSHA256, `${document.id} source`, failures);
    checkHash(files, document.expectationFile, document.expectationSHA256, `${document.id} expectation`, failures);

    const expectation = parseJSON(files.get(document.expectationFile), `${document.id} expectation`, failures);
    if (expectation?.documentID !== document.id) failures.push(`${document.id}: expectation documentID mismatch`);

    const providers = new Set();
    for (const recording of document.recordings ?? []) {
      if (providers.has(recording.provider)) failures.push(`${document.id}: duplicate recording provider ${recording.provider}`);
      providers.add(recording.provider);
      checkPath(recording.responseFile, "responses/", `${document.id} responseFile`, failures);
      checkHash(files, recording.responseFile, recording.responseSHA256, `${document.id} ${recording.provider} response`, failures);
      const response = parseJSON(files.get(recording.responseFile), `${document.id} ${recording.provider} response`, failures);
      if (response) {
        if (response.schemaVersion !== 1) failures.push(`${document.id}: response schemaVersion must be 1`);
        if (response.documentID !== document.id) failures.push(`${document.id}: response documentID mismatch`);
        if (response.provider !== recording.provider) failures.push(`${document.id}: response provider mismatch`);
        if (!response.model || !response.response) failures.push(`${document.id}: response provenance or payload is incomplete`);
      }
    }
    for (const requiredProvider of ["openrouter", "apple-foundation"]) {
      if (!providers.has(requiredProvider)) failures.push(`${document.id}: missing ${requiredProvider} recording`);
    }
  }

  if (report) {
    const reportIDs = new Set((report.reports ?? []).map(item => item.documentID));
    for (const documentID of documentIDs) {
      if (!reportIDs.has(documentID)) failures.push(`${documentID}: golden report entry is missing`);
    }
    for (const reportID of reportIDs) {
      if (!documentIDs.has(reportID)) failures.push(`${reportID}: golden report has no manifest document`);
    }
  }
  return failures;
}

export function validateProviderParityChanges({
  manifest,
  baseManifest,
  changedGoldenFiles,
  changelogChanged,
}) {
  if (!baseManifest || changedGoldenFiles.length === 0) return [];
  const failures = [];
  if (manifest.goldenRevision <= baseManifest.goldenRevision) {
    failures.push("provider parity goldenRevision must increase when governed fixtures change");
  }
  if (manifest.changeID === baseManifest.changeID) {
    failures.push("provider parity changeID must change when governed fixtures change");
  }
  if (!changelogChanged) {
    failures.push("provider parity fixtures changed without changing TestCorpus/provider-parity/CHANGELOG.md");
  }

  const currentChanges = manifest.changes ?? [];
  const baseChanges = baseManifest.changes ?? [];
  for (const baseChange of baseChanges) {
    const current = currentChanges.find(change => change.id === baseChange.id);
    if (!current) {
      failures.push(`provider parity change record was deleted: ${baseChange.id}`);
    } else if (JSON.stringify(current) !== JSON.stringify(baseChange)) {
      failures.push(`provider parity change record is immutable: ${baseChange.id}`);
    }
  }
  if (baseChanges.some(change => change.id === manifest.changeID)) {
    failures.push("provider parity changeID must name a newly appended change record");
  }
  return failures;
}

function checkPath(value, prefix, label, failures) {
  if (typeof value !== "string" || !value.startsWith(prefix) || value.includes("..")) {
    failures.push(`unsafe or misplaced provider parity ${label}`);
  }
}

function checkHash(files, filePath, expectedHash, label, failures) {
  const value = files.get(filePath);
  if (value === undefined) {
    failures.push(`missing provider parity ${label}`);
  } else if (paritySHA256(value) !== expectedHash) {
    failures.push(`provider parity ${label} SHA-256 does not match the manifest`);
  }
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

function resolveDiffBase(projectRoot) {
  const configured = process.env.PARITY_DIFF_BASE ?? process.env.COVERAGE_DIFF_BASE;
  if (configured) return configured;
  const dirty = git(projectRoot, ["diff", "--quiet", "HEAD", "--", "TestCorpus/provider-parity"], { allowFailure: true });
  return dirty.status === 1 ? "HEAD" : "HEAD^";
}

function readBaseManifest(projectRoot, base) {
  const result = git(
    projectRoot,
    ["show", `${base}:TestCorpus/provider-parity/v1/manifest.json`],
    { allowFailure: true },
  );
  return result.status === 0 ? JSON.parse(result.stdout) : undefined;
}

function main() {
  const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
  const gateRoot = path.resolve(scriptDirectory, "..");
  const projectRoot = path.resolve(process.env.QUALITY_PROJECT_ROOT ?? gateRoot);
  const suiteRoot = path.join(projectRoot, "TestCorpus", "provider-parity", "v1");
  const manifest = JSON.parse(fs.readFileSync(path.join(suiteRoot, "manifest.json"), "utf8"));
  const changelogPath = path.join(projectRoot, "TestCorpus", "provider-parity", "CHANGELOG.md");
  const changelog = fs.readFileSync(changelogPath, "utf8");
  const files = new Map();
  files.set(manifest.goldenReportFile, fs.readFileSync(path.join(suiteRoot, manifest.goldenReportFile)));
  for (const document of manifest.documents ?? []) {
    files.set(document.sourceFile, fs.readFileSync(path.join(projectRoot, document.sourceFile)));
    files.set(document.expectationFile, fs.readFileSync(path.join(suiteRoot, document.expectationFile)));
    for (const recording of document.recordings ?? []) {
      files.set(recording.responseFile, fs.readFileSync(path.join(suiteRoot, recording.responseFile)));
    }
  }

  const base = resolveDiffBase(projectRoot);
  const changedGoldenFiles = git(projectRoot, [
    "diff", "--name-only", "--diff-filter=ACMRD", base, "--",
    "TestCorpus/provider-parity/v1/expectations",
    "TestCorpus/provider-parity/v1/responses",
    "TestCorpus/provider-parity/v1/reports",
  ]).stdout.trim().split("\n").filter(Boolean);
  const changelogChanged = git(
    projectRoot,
    ["diff", "--quiet", base, "--", "TestCorpus/provider-parity/CHANGELOG.md"],
    { allowFailure: true },
  ).status === 1;
  const failures = [
    ...validateProviderParitySnapshot({ manifest, files, changelog }),
    ...validateProviderParityChanges({
      manifest,
      baseManifest: readBaseManifest(projectRoot, base),
      changedGoldenFiles,
      changelogChanged,
    }),
  ];

  console.log(`Provider parity governance diff base: ${base}`);
  if (failures.length > 0) {
    failures.forEach(failure => console.error(`Provider parity governance failure: ${failure}`));
    process.exitCode = 1;
  } else {
    console.log(`Provider parity governance passed for ${(manifest.documents ?? []).length} documents.`);
  }
}

if (path.resolve(process.argv[1] ?? "") === fileURLToPath(import.meta.url)) {
  try {
    main();
  } catch (error) {
    console.error(`Provider parity governance failed: ${error.message}`);
    process.exitCode = 2;
  }
}
