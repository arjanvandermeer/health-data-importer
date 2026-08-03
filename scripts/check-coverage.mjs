import fs from "node:fs";

const reportPath = process.argv[2];
if (!reportPath) {
  console.error("Usage: node scripts/check-coverage.mjs <Swift coverage JSON>");
  process.exit(2);
}

const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
const data = report.data?.[0];
if (!data) {
  console.error(`Coverage report has no data: ${reportPath}`);
  process.exit(2);
}

const overallMinimum = Number(process.env.COVERAGE_MINIMUM ?? "65");
const overall = data.totals.lines.percent;
const criticalMinimums = new Map([
  ["HealthDataImporterEngine.swift", 85],
  ["DocumentTokenizer.swift", 90],
  ["HealthKitValidation.swift", 75],
  ["PromptInjectionValidator.swift", 90],
  ["ImportedFileStore.swift", 70],
  ["DocumentReader.swift", 80],
  ["LLMClient.swift", 80],
  ["PatientIdentityValidation.swift", 80],
  ["CLI.swift", 80],
]);

const failures = [];
if (overall < overallMinimum) {
  failures.push(`overall line coverage ${overall.toFixed(2)}% is below ${overallMinimum}%`);
}

for (const [fileName, minimum] of criticalMinimums) {
  const file = data.files.find((candidate) => candidate.filename.endsWith(`/${fileName}`));
  if (!file) {
    failures.push(`${fileName} is missing from the coverage report`);
    continue;
  }
  const percent = file.summary.lines.percent;
  if (percent < minimum) {
    failures.push(`${fileName} line coverage ${percent.toFixed(2)}% is below ${minimum}%`);
  }
  console.log(`${fileName}: ${percent.toFixed(2)}% (minimum ${minimum}%)`);
}

console.log(`Overall line coverage: ${overall.toFixed(2)}% (minimum ${overallMinimum}%)`);
if (failures.length > 0) {
  for (const failure of failures) console.error(`Coverage failure: ${failure}`);
  process.exit(1);
}
