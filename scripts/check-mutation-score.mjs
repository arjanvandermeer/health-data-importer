import fs from "node:fs";

const reportPath = process.argv[2] ?? "mutation-report.json";
const minimum = Number(process.env.MUTATION_SCORE_MINIMUM ?? "40");
const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
const mutants = Object.values(report.files ?? {}).flatMap((file) => file.mutants ?? []);
const counts = {
  Killed: 0,
  Survived: 0,
  Timeout: 0,
  NoCoverage: 0,
  CompileError: 0,
};

for (const mutant of mutants) {
  // swift-mutation-testing reports a test-process failure as "Crash"; that is
  // the mechanism by which a mutant is killed.
  const status = mutant.status === "Crash" ? "Killed" : mutant.status;
  counts[status] = (counts[status] ?? 0) + 1;
}

const denominator =
  counts.Killed + counts.Survived + counts.Timeout + counts.NoCoverage;
if (denominator === 0) {
  console.error("Mutation report contains no scored mutants.");
  process.exit(1);
}

const score = (counts.Killed / denominator) * 100;
console.log(
  `Mutation score: ${score.toFixed(2)}% ` +
    `(killed ${counts.Killed}, survived ${counts.Survived}, ` +
    `timeouts ${counts.Timeout}, no coverage ${counts.NoCoverage})`,
);
console.log(`Required mutation score: ${minimum}%`);

if (score < minimum) {
  console.error(`Mutation score ${score.toFixed(2)}% is below ${minimum}%.`);
  process.exit(1);
}
