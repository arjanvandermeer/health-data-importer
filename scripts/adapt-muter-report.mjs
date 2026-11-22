import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { evaluateMutations, survivorMarkdown } from "./check-mutation-score.mjs";

// Schema reviewed at Muter 28f31592fc2779fa69a7c373aaa765106782d70a.
// Its aggregate score counts runtime errors as kills; never use that score.
const statuses = new Map([
  ["passed", "Survived"], ["failed", "Killed"], ["runtimeError", "InfrastructureCrash"],
  ["buildError", "CompileError"], ["noCoverage", "NoCoverage"], ["timeout", "Timeout"],
]);

export function adaptMuterReport(report, scope) {
  if (!Array.isArray(report?.fileReports) || !Number.isSafeInteger(report.totalAppliedMutationOperators)
      || report.totalAppliedMutationOperators <= 0 || !Array.isArray(scope) || scope.length === 0) {
    throw new Error("Missing or incomplete Muter report/scope.");
  }
  const files = {};
  const identities = new Set();
  let count = 0;
  for (const file of report.fileReports) {
    if (!Array.isArray(file.appliedOperators)) throw new Error("Missing Muter outcomes.");
    for (const outcome of file.appliedOperators) {
      const point = outcome.mutationPoint;
      const relative = typeof point?.filePath === "string" && scope.find(candidate =>
        point.filePath === candidate || point.filePath.endsWith(`/${candidate}`));
      const status = statuses.get(outcome.testSuiteOutcome);
      if (!relative || !status || !Number.isSafeInteger(point?.position?.line) || point.position.line < 1
          || !Number.isSafeInteger(point.position.utf8Offset) || point.position.utf8Offset < 0
          || typeof point.mutationOperatorId !== "string" || !point.mutationOperatorId) {
        throw new Error("Invalid Muter outcome, location, or scope.");
      }
      const id = `${relative}:${point.position.utf8Offset}:${point.mutationOperatorId}`;
      if (identities.has(id)) throw new Error("Duplicate Muter outcome.");
      identities.add(id);
      (files[relative] ??= { mutants: [] }).mutants.push({
        id, status, line: point.position.line, mutatorName: point.mutationOperatorId,
      });
      count += 1;
    }
  }
  if (count !== report.totalAppliedMutationOperators) throw new Error("Incomplete Muter outcome count.");
  for (const file of scope) {
    if (!files[file]) throw new Error("A requested file has no mutation outcomes.");
  }
  return { files };
}

function escapeHTML(value) {
  return String(value).replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;").replaceAll("'", "&#39;");
}

export function mutationHTML(report, result) {
  const rows = Object.entries(report.files).flatMap(([file, value]) => value.mutants.map(mutant =>
    `<tr><td>${escapeHTML(file)}</td><td>${mutant.line}</td><td>${escapeHTML(mutant.mutatorName)}</td><td>${escapeHTML(mutant.status)}</td></tr>`));
  return `<!doctype html><html lang="en"><meta charset="utf-8"><title>Mutation results</title>
<h1>Mutation results</h1><p>Score: ${result.score.toFixed(2)}%; required: 40%. Runtime crashes are infrastructure failures, not kills.</p>
<p>${escapeHTML(result.failures.join("; ") || "Passed for the listed scope only.")}</p>
<table><thead><tr><th>File</th><th>Line</th><th>Mutation</th><th>Outcome</th></tr></thead><tbody>${rows.join("\n")}</tbody></table></html>\n`;
}

function main() {
  const [input, output, ...scope] = process.argv.slice(2);
  if (!input || !output) throw new Error("Usage: adapt-muter-report.mjs input.json output-directory scope...");
  const report = adaptMuterReport(JSON.parse(fs.readFileSync(input, "utf8")), scope);
  const result = evaluateMutations(report);
  fs.mkdirSync(output, { recursive: true });
  fs.writeFileSync(path.join(output, "mutation-report.json"), `${JSON.stringify(report, null, 2)}\n`);
  fs.writeFileSync(path.join(output, "mutation-report.html"), mutationHTML(report, result));
  fs.writeFileSync(path.join(output, "mutation-survivors.md"), survivorMarkdown(result));
  console.log(`Mutation score: ${result.score.toFixed(2)}%; minimum 40%; counts: ${JSON.stringify(result.counts)}`);
  for (const failure of result.failures) console.error(failure);
  if (result.failures.length) process.exitCode = 1;
}

if (path.resolve(process.argv[1] ?? "") === fileURLToPath(import.meta.url)) {
  try { main(); } catch (error) { console.error(error.message); process.exitCode = 2; }
}
