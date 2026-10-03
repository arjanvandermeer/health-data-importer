import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import test from "node:test";

// Exercise the real Python wrapper helpers without downloading or running third-party code.
test("mutation wrapper verifies digests, confines archive extraction, clears credentials and propagates failures", () => {
  const result = spawnSync("python3", ["-c", String.raw`
import hashlib, importlib.util, io, os, pathlib, subprocess, sys, tarfile, tempfile
spec = importlib.util.spec_from_file_location("runner", "scripts/run-mutation-tests.py")
runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
def rejected(operation):
    try: operation()
    except (ValueError, RuntimeError): return
    raise AssertionError("Unsafe operation was accepted")
def smoke(outcomes):
    return {"fileReports": [{"appliedOperators": [
        {"mutationPoint": {"position": {"line": [1, 2, 3, 3, 4, 4, 4][index]},
         "mutationOperatorId": "RemoveSideEffects" if index == 3 else "SwapTernary" if index == 6 else "RelationalOperatorReplacement"},
         "testSuiteOutcome": outcome}
        for index,outcome in enumerate(outcomes)]}]}
runner.check_smoke_report(smoke(["failed", "passed", "failed", "failed", "failed", "failed", "failed"]))
rejected(lambda: runner.check_smoke_report(smoke(["failed", "passed", "failed", "passed"])))
rejected(lambda: runner.check_smoke_report(smoke(["passed", "passed"])))
rejected(lambda: runner.check_smoke_report(smoke(["runtimeError", "passed"])))
rejected(lambda: runner.check_smoke_report(smoke([])))
rejected(lambda: runner.check_smoke_report(smoke(["failed", "passed", "failed", "failed", "failed", "failed", "passed"])))
runner.verify_digest(b"reviewed", hashlib.sha256(b"reviewed").hexdigest())
rejected(lambda: runner.verify_digest(b"changed", hashlib.sha256(b"reviewed").hexdigest()))
with tempfile.TemporaryDirectory() as directory:
    root = pathlib.Path(directory)
    stale = root / "mutation-report.html"; stale.write_text("old passing report")
    attempt = subprocess.run([sys.executable, "scripts/run-mutation-tests.py", "--file",
        "PromptInjectionValidator.swift", "--artifacts", str(root)], capture_output=True, text=True)
    assert attempt.returncode == 1 and "new artifact directory" in attempt.stderr
    assert stale.read_text() == "old passing report"
    os.environ["OPENROUTER_API_KEY"] = "synthetic-secret"
    os.environ["GITHUB_TOKEN"] = "synthetic-secret"
    os.environ["LIVE_MODEL_REGRESSION_TESTS"] = "1"
    environment = runner.clean_environment(root)
    assert "synthetic-secret" not in str(environment)
    assert "LIVE_MODEL_REGRESSION_TESTS" not in environment
    for name, kind in [("../escape", "file"), ("/absolute", "file"), ("safe/link", "symlink")]:
        archive = root / "unsafe.tar"
        with tarfile.open(archive, "w") as output:
            info = tarfile.TarInfo(name)
            if kind == "symlink": info.type = tarfile.SYMTYPE; info.linkname = "../../escape"
            output.addfile(info)
        rejected(lambda: runner.unpack(archive, root / "unpack"))
    archive = root / "good.tar"
    with tarfile.open(archive, "w") as output:
        info = tarfile.TarInfo("tool/Package.swift"); info.size = 2
        output.addfile(info, io.BytesIO(b"ok"))
    extracted = runner.unpack(archive, root / "good")
    assert (extracted / "Package.swift").read_text() == "ok"
    log = root / "command.log"
    runner.run([sys.executable, "-c", "print('success')"], root, environment, log, 10)
    assert "success" in log.read_text()
    rejected(lambda: runner.run([sys.executable, "-c", "print('failure'); exit(7)"], root, environment, log, 10))
    assert "failure" in log.read_text()
    rejected(lambda: runner.run([sys.executable, "-c", "import time; time.sleep(30)"], root, environment, log, 0.1))
`], { encoding: "utf8" });
  assert.equal(result.status, 0, result.stderr || result.stdout);
});
