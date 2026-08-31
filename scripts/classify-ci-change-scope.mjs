import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const applePrefixes = ["Sources/", "Tests/", "iOS/"];
const appleFiles = new Set(["Package.swift", "Package.resolved"]);
const knownPortablePrefixes = ["Backend/", "Tools/", "Docs/", "Documentation/"];
const knownPortableFiles = new Set([
  ".gitattributes",
  ".gitignore",
  "LICENSE",
  "README.md",
  "TODO.md",
]);

export function requiresAppleValidation(files) {
  if (!Array.isArray(files) || files.length === 0) {
    return true;
  }

  return files.some((file) => {
    if (typeof file !== "string" || file.length === 0) {
      return true;
    }
    if (appleFiles.has(file) || applePrefixes.some((prefix) => file.startsWith(prefix))) {
      return true;
    }
    if (knownPortableFiles.has(file)
      || knownPortablePrefixes.some((prefix) => file.startsWith(prefix))) {
      return false;
    }

    // Workflow, quality-script, dependency, and unfamiliar changes stay on the
    // conservative path so a new file category cannot silently bypass Apple CI.
    return true;
  });
}

export function changedFilesFromPayload(payload) {
  return Array.isArray(payload) && payload.every(Array.isArray)
    ? payload.flat().map((item) => item?.filename)
    : payload;
}

async function main() {
  const inputPath = process.argv[2];
  if (!inputPath) {
    throw new Error("Usage: node scripts/classify-ci-change-scope.mjs <changed-files.json>");
  }
  const payload = JSON.parse(await readFile(inputPath, "utf8"));
  const files = changedFilesFromPayload(payload);
  process.stdout.write(`${requiresAppleValidation(files)}\n`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await main();
}
