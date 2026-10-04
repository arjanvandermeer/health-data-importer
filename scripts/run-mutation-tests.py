"""Run the reviewed Muter source in a disposable copy with no inherited credentials."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
SCOPE = ["HealthDataImporterEngine.swift", "DocumentTokenizer.swift", "HealthKitValidation.swift",
         "PromptInjectionValidator.swift", "ImportedFileStore.swift"]


def verify_digest(data, expected):
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("Pinned mutation artifact checksum mismatch")


def unpack(archive, destination):
    with tarfile.open(archive) as source:
        for member in source.getmembers():
            target = (destination / member.name).resolve()
            if not target.is_relative_to(destination.resolve()) or not (member.isfile() or member.isdir()):
                raise ValueError("Unsafe mutation archive entry")
        source.extractall(destination)
    roots = list(destination.iterdir())
    if len(roots) != 1 or not roots[0].is_dir():
        raise ValueError("Unexpected mutation archive layout")
    return roots[0]


def clean_environment(scratch):
    result = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": str(scratch),
              "CLANG_MODULE_CACHE_PATH": str(scratch / "module-cache")}
    if os.environ.get("DEVELOPER_DIR"):
        result["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
    return result


def run(command, cwd, environment, log, timeout):
    with log.open("wb") as output:
        process = subprocess.Popen(command, cwd=cwd, env=environment, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            raise RuntimeError("Mutation command timed out; log retained")
    if code:
        raise RuntimeError("Mutation command failed (exit %s); log retained" % code)


def check_smoke_report(report):
    outcomes = [(entry["mutationPoint"]["position"]["line"], entry["mutationPoint"]["mutationOperatorId"], entry["testSuiteOutcome"])
                for file in report.get("fileReports", []) for entry in file.get("appliedOperators", [])]
    expected = [(1, "RelationalOperatorReplacement", "failed"),
                (2, "RelationalOperatorReplacement", "passed"),
                (3, "RelationalOperatorReplacement", "failed"),
                (3, "RemoveSideEffects", "failed"),
                (4, "RelationalOperatorReplacement", "failed"),
                (4, "RelationalOperatorReplacement", "failed"),
                (4, "SwapTernary", "failed")]
    if sorted(outcomes) != expected:
        raise ValueError("Mutation tool activation self-test failed; no project score is trustworthy")


def copy_project(destination):
    files = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
    for name in filter(None, files):
        source = ROOT / name
        if source.is_symlink() or not source.resolve().is_relative_to(ROOT):
            raise ValueError("Cannot copy symlink or escaping project path")
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True, choices=SCOPE)
    parser.add_argument("--artifacts", required=True, type=Path)
    args = parser.parse_args()
    output = args.artifacts.resolve()
    if output.exists():
        raise ValueError("Use a new artifact directory to prevent stale results")
    output.mkdir(parents=True)
    pin = json.loads((ROOT / "scripts/muter-pin.json").read_text())
    node = shutil.which("node")
    if not node:
        raise RuntimeError("Node is required for mutation scoring")
    with tempfile.TemporaryDirectory(prefix="hdi-mutation-") as temporary:
        scratch = Path(temporary)
        environment = clean_environment(scratch)
        archive = scratch / "muter.tar.gz"
        url = "https://api.github.com/repos/muter-mutation-testing/muter/tarball/" + pin["revision"]
        with urllib.request.urlopen(url, timeout=60) as response:
            archive.write_bytes(response.read())
        verify_digest(archive.read_bytes(), pin["archiveSHA256"])
        source_directory = scratch / "tool-source"
        source_directory.mkdir()
        source = unpack(archive, source_directory)
        verify_digest((source / "Package.resolved").read_bytes(), pin["resolvedSHA256"])
        # Reviewed assertion-log, nested-activation and complete ternary-branch fixes; no change to crash handling.
        patch = ROOT / "scripts/muter-compatibility.patch"
        run(["/usr/bin/patch", "--fuzz=0", "--forward", "-p1", "-i", str(patch)],
            source, environment, output / "tool-patch.log", 30)
        swift_paths = ["--cache-path", str(scratch / "cache"), "--config-path", str(scratch / "config"),
                       "--security-path", str(scratch / "security"), "--force-resolved-versions"]
        run(["/usr/bin/xcrun", "swift", "build", *swift_paths, "--product", "muter", "-c", "release"],
            source, environment, output / "tool-build.log", 1800)
        verify_digest((source / "Package.resolved").read_bytes(), pin["resolvedSHA256"])
        config = scratch / "muter.conf.yml"
        config.write_text(json.dumps({"executable": "/usr/bin/swift",
            "arguments": ["test", *swift_paths], "mutationTestTimeout": 120}))
        binary = str(source / ".build/release/muter")
        smoke = scratch / "smoke"
        shutil.copytree(ROOT / "scripts/fixtures/mutation-smoke", smoke)
        run([binary, "run", "--skip-update-check", "--skip-coverage", "--configuration", str(config),
             "--files-to-mutate", "Sources/Probe/Probe.swift", "--format", "json", "--output",
             str(output / "smoke.json")], smoke, environment, output / "smoke.log", 300)
        check_smoke_report(json.loads((output / "smoke.json").read_text()))
        project = scratch / "project"
        project.mkdir()
        copy_project(project)
        scope = "Sources/HealthDataImporterCore/" + args.file
        (output / "provenance.json").write_text(json.dumps({"tool": pin, "patchSHA256": hashlib.sha256(patch.read_bytes()).hexdigest(), "scope": [scope],
            "operators": ["RelationalOperatorReplacement", "RemoveSideEffects", "ChangeLogicalConnector", "SwapTernary"],
            "sourceCommit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT).decode().strip(),
            "workingTreeDiffSHA256": hashlib.sha256(subprocess.check_output(
                ["git", "diff", "--binary", "HEAD"], cwd=ROOT)).hexdigest()}, indent=2))
        # --skip-coverage mutates every point in the requested file, including uncovered points.
        # It does not skip tests. All offline package tests run for each mutation.
        run([binary, "run", "--skip-update-check", "--skip-coverage",
             "--configuration", str(config), "--files-to-mutate", scope, "--format", "json",
             "--output", str(output / "muter-raw.json")], project, environment, output / "mutation.log", 5400)
        run([node, str(ROOT / "scripts/adapt-muter-report.mjs"), str(output / "muter-raw.json"),
             str(output), scope], ROOT, environment, output / "score.log", 60)
    print("Mutation results retained in", output)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
