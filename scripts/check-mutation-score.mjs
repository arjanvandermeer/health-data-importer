import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export function evaluateMutations(report, minimum = 40) {
  if (!Number.isFinite(minimum) || minimum < 40 || minimum > 100) {
    throw new Error("Mutation minimum must be a number from 40 to 100.");
  }
  if (!report?.files || Array.isArray(report.files) || typeof report.files !== "object") {
    throw new Error("Mutation report must contain a files object.");
  }
  const mutants = Object.entries(report.files).flatMap(([file, value]) => {
    if (!Array.isArray(value?.mutants)) throw new Error("Mutation report must contain mutants arrays.");
    return value.mutants.map(mutant => ({ ...mutant, file }));
  });
  const counts = { Killed: 0, Survived: 0, Timeout: 0, NoCoverage: 0, CompileError: 0, InfrastructureCrash: 0 };
  const survivors = [];
  for (const mutant of mutants) {
    const status = ["Killed", "TestFailure", "AssertionFailure"].includes(mutant.status)
      ? "Killed"
      : mutant.status === "Crash" ? "InfrastructureCrash" : mutant.status;
    if (!Object.hasOwn(counts, status)) throw new Error("Mutation report contains an unknown status.");
    counts[status] += 1;
    if (status === "Survived") survivors.push(mutant);
  }
  const denominator = counts.Killed + counts.Survived + counts.Timeout + counts.NoCoverage;
  if (denominator === 0) throw new Error("Mutation report contains no scored mutants.");
  const score = counts.Killed / denominator * 100;
  const failures = [];
  if (counts.InfrastructureCrash > 0) failures.push(`${counts.InfrastructureCrash} infrastructure crash(es) cannot be counted as killed mutants`);
  if (score < minimum) failures.push(`mutation score ${score.toFixed(2)}% is below ${minimum}%`);
  return { counts, score, survivors, failures };
}

export function survivorMarkdown(result) {
  const rows = result.survivors.map(mutant => {
    const location = mutant.location?.start?.line ?? mutant.line ?? "?";
    const mutation = mutant.mutatorName ?? mutant.mutator ?? mutant.replacement ?? "unknown mutation";
    return `| \`${mutant.file}\` | ${location} | ${String(mutation).replaceAll("|", "\\|")} |`;
  });
  return ["# Surviving mutants", "", "Review each survivor for a missing assertion, uncovered behavior, or an equivalent mutation.", "",
    "| File | Line | Mutation |", "| --- | ---: | --- |", ...(rows.length ? rows : ["| — | — | None |"]), ""].join("\n");
}

function main() {
  const reportPath = process.argv[2] ?? "mutation-report.json";
  const outputPath = process.argv[3] ?? "mutation-survivors.md";
  const minimum = Number(process.env.MUTATION_SCORE_MINIMUM ?? "40");
  const result = evaluateMutations(JSON.parse(fs.readFileSync(reportPath, "utf8")), minimum);
  fs.writeFileSync(outputPath, survivorMarkdown(result));
  console.log(`Mutation score: ${result.score.toFixed(2)}% (killed ${result.counts.Killed}, survived ${result.counts.Survived}, timeouts ${result.counts.Timeout}, no coverage ${result.counts.NoCoverage}, infrastructure crashes ${result.counts.InfrastructureCrash})`);
  console.log(`Actionable survivors: ${result.survivors.length}; report: ${outputPath}`);
  for (const failure of result.failures) console.error(`Mutation failure: ${failure}`);
  if (result.failures.length > 0) process.exitCode = 1;
}

if (path.resolve(process.argv[1] ?? "") === fileURLToPath(import.meta.url)) {
  try { main(); } catch (error) { console.error(error.message); process.exitCode = 2; }
}
