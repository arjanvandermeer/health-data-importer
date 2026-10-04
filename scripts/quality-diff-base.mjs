import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

function git(root, args) {
  const result = spawnSync("git", args, { cwd: root, encoding: "utf8" });
  if (result.status !== 0) throw new Error(`Quality comparison unavailable: ${result.stderr?.trim() || result.stdout?.trim() || args.join(" ")}`);
  return result.stdout.trim();
}

export function resolveQualityDiffBase(root, env = process.env) {
  const names = ["QUALITY_DIFF_BASE", "COVERAGE_DIFF_BASE", "CORPUS_DIFF_BASE", "PARITY_DIFF_BASE"];
  const configured = names.filter(name => env[name] !== undefined).map(name => {
    if (!env[name]?.trim()) throw new Error(`${name} must name a reachable commit.`);
    return git(root, ["rev-parse", "--verify", "--end-of-options", `${env[name]}^{commit}`]);
  });
  if (new Set(configured).size > 1) throw new Error("Quality checks must use the same comparison base.");
  const head = git(root, ["rev-parse", "HEAD"]);
  const base = configured[0] ?? git(root, ["merge-base", "HEAD", "origin/main"]);
  if (!configured.length && base === head) {
    throw new Error("Set QUALITY_DIFF_BASE to the baseline commit when validating main; refusing a last-commit-only fallback.");
  }
  git(root, ["merge-base", "--is-ancestor", base, "HEAD"]);
  return base;
}

export function checkDiffHygiene(root, base) {
  // Inspect committed changes as well as both local layers, even if they cancel each other out.
  for (const args of [[base, "HEAD"], ["--cached"], []]) {
    git(root, ["diff", "--check", ...args, "--"]);
  }
}

if (path.resolve(process.argv[1] ?? "") === fileURLToPath(import.meta.url)) {
  try {
    const root = process.env.QUALITY_PROJECT_ROOT ?? process.cwd();
    const base = resolveQualityDiffBase(root);
    if (process.argv[2] === "--check") checkDiffHygiene(root, base);
    else console.log(base);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
