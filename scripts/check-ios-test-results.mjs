import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export function checkIOSTestResults(summary) {
  if (summary.result !== "Passed" || !Number.isInteger(summary.totalTestCount)
    || summary.totalTestCount < 1 || summary.passedTests !== summary.totalTestCount
    || summary.failedTests !== 0 || summary.skippedTests !== 0 || summary.expectedFailures !== 0) {
    throw new Error("iOS quality requires a nonempty, fully passing suite with no skipped or expected-failure tests.");
  }
  return `iOS quality: ${summary.passedTests} tests passed; none failed or skipped.`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    console.log(checkIOSTestResults(JSON.parse(readFileSync(0, "utf8"))));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
