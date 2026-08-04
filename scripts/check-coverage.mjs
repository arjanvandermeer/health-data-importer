import fs from "node:fs";
import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const overallMinimums = {
  lines: Number(process.env.COVERAGE_LINE_MINIMUM ?? "75"),
  functions: Number(process.env.COVERAGE_FUNCTION_MINIMUM ?? "70"),
  regions: Number(process.env.COVERAGE_REGION_MINIMUM ?? "60"),
};

export const criticalMinimums = new Map([
  ["HealthDataImporterEngine.swift", { lines: 85, functions: 70, regions: 80 }],
  ["DocumentTokenizer.swift", { lines: 90, functions: 90, regions: 90 }],
  ["HealthKitValidation.swift", { lines: 75, functions: 80, regions: 65 }],
  ["PromptInjectionValidator.swift", { lines: 90, functions: 90, regions: 80 }],
  ["ImportedFileStore.swift", { lines: 80, functions: 80, regions: 70 }],
]);

export function evaluateCoverage(report, options = {}) {
  const data = report.data?.[0];
  if (!data) throw new Error("Coverage report has no data.");
  const failures = [];
  const messages = [];

  for (const metric of ["lines", "functions", "regions"]) {
    const percent = data.totals[metric].percent;
    const minimum = overallMinimums[metric];
    messages.push(`Overall ${metric}: ${percent.toFixed(2)}% (minimum ${minimum}%)`);
    if (percent < minimum) failures.push(`overall ${metric} coverage ${percent.toFixed(2)}% is below ${minimum}%`);
  }

  for (const [fileName, minimums] of criticalMinimums) {
    const file = data.files.find(candidate => candidate.filename.endsWith(`/${fileName}`));
    if (!file) {
      failures.push(`${fileName} is missing from the coverage report`);
      continue;
    }
    for (const metric of ["lines", "functions", "regions"]) {
      const percent = file.summary[metric].percent;
      const minimum = minimums[metric];
      messages.push(`${fileName} ${metric}: ${percent.toFixed(2)}% (minimum ${minimum}%)`);
      if (percent < minimum) failures.push(`${fileName} ${metric} coverage ${percent.toFixed(2)}% is below ${minimum}%`);
    }
  }

  if (options.changedLines) {
    const changed = changedLineCoverage(data.files, options.changedLines);
    if (changed.executable === 0) {
      messages.push("Changed-line coverage: no changed executable Swift lines.");
    } else {
      const minimum = Number(process.env.CHANGED_LINE_COVERAGE_MINIMUM ?? "90");
      messages.push(`Changed-line coverage: ${changed.percent.toFixed(2)}% (${changed.covered}/${changed.executable}, minimum ${minimum}%)`);
      if (changed.percent < minimum) failures.push(`changed-line coverage ${changed.percent.toFixed(2)}% is below ${minimum}%`);
    }
  }
  return { failures, messages };
}

export function parseChangedLines(diff) {
  const changed = new Map();
  let currentFile;
  for (const line of diff.split("\n")) {
    if (line.startsWith("+++ b/")) {
      currentFile = line.slice(6);
      if (!currentFile.startsWith("Sources/") || !currentFile.endsWith(".swift")) currentFile = undefined;
      continue;
    }
    if (!currentFile || !line.startsWith("@@")) continue;
    const match = line.match(/\+(\d+)(?:,(\d+))?/);
    if (!match) continue;
    const start = Number(match[1]);
    const count = match[2] === undefined ? 1 : Number(match[2]);
    const lines = changed.get(currentFile) ?? new Set();
    for (let number = start; number < start + count; number += 1) lines.add(number);
    changed.set(currentFile, lines);
  }
  return changed;
}

export function changedLineCoverage(files, changedLines) {
  let executable = 0;
  let covered = 0;
  for (const [relativePath, lines] of changedLines) {
    const file = files.find(candidate => candidate.filename.endsWith(`/${relativePath}`));
    if (!file) continue;
    for (const line of lines) {
      const segments = file.segments.filter(segment => segment[0] === line && segment[3] && !segment[5]);
      if (segments.length === 0) continue;
      executable += 1;
      if (segments.some(segment => segment[2] > 0)) covered += 1;
    }
  }
  return { executable, covered, percent: executable === 0 ? 100 : covered / executable * 100 };
}

function resolveDiff(projectRoot) {
  let base = process.env.COVERAGE_DIFF_BASE;
  if (!base) {
    const dirty = spawnSync("git", ["diff", "--quiet", "HEAD", "--", "Sources"], { cwd: projectRoot });
    base = dirty.status === 1 ? "HEAD" : "HEAD^";
  }
  const result = spawnSync("git", ["diff", "--unified=0", "--no-ext-diff", base, "--", "Sources/**/*.swift"], {
    cwd: projectRoot,
    encoding: "utf8",
  });
  if (result.status !== 0) throw new Error(`Changed-line coverage unavailable for base ${base}: ${result.stderr.trim()}`);
  return { base, lines: parseChangedLines(result.stdout) };
}

function main() {
  const reportPath = process.argv[2];
  if (!reportPath) throw new Error("Usage: node scripts/check-coverage.mjs <Swift coverage JSON>");
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  const projectRoot = process.env.QUALITY_PROJECT_ROOT ?? process.cwd();
  const diff = resolveDiff(projectRoot);
  console.log(`Changed-line coverage base: ${diff.base}`);
  const result = evaluateCoverage(report, { changedLines: diff.lines });
  for (const message of result.messages) console.log(message);
  for (const failure of result.failures) console.error(`Coverage failure: ${failure}`);
  if (result.failures.length > 0) process.exitCode = 1;
}

if (path.resolve(process.argv[1] ?? "") === fileURLToPath(import.meta.url)) {
  try { main(); } catch (error) { console.error(error.message); process.exitCode = 2; }
}
