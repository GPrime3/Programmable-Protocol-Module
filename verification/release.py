"""Qualify committed HEAD in temporary Linux storage. Run with Python 3.11+."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]


def git(*args, cwd=ROOT):
    return subprocess.check_output(["git", *args], cwd=cwd, text=True).strip()


def main():
    if git("status", "--porcelain", "--untracked-files=all"):
        sys.exit("Commit the candidate first. The release runner requires a clean working tree.")
    sha = git("rev-parse", "HEAD")
    tree = git("rev-parse", "HEAD^{tree}")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    out = ROOT / "obj_dir" / "release" / f"{sha[:12]}-{stamp}"
    out.mkdir(parents=True)
    print(f"Testing {sha}\nLogs: {out}", flush=True)
    env = os.environ.copy()
    for key in ("MAKEFLAGS", "MAKEFILES", "MFLAGS", "PYTHONOPTIMIZE", "PYTHONPATH",
                "FORMAL_NATIVE", "VERILATOR", "PYTHON", "UVM_VERILATOR", "UVM_SRC"):
        env.pop(key, None)
    env.update(SEED="314159", DEPTH="4")
    cache = Path(env.get("XDG_CACHE_HOME") or Path.home()/".cache") / "protocol-emulator"
    yosys = cache / "formal-0.72-z3-4.13.4/bin/yowasp-yosys"
    uvm_python = cache / "vlt-5.54.0-uvmls-0.1.1/bin/python"
    with TemporaryDirectory(prefix="v1-check-") as tmp:
        work = Path(tmp) / "source"
        git("clone", "-q", "--no-local", str(ROOT), str(work))
        git("checkout", "-q", "--detach", sha, cwd=work)
        if git("rev-parse", "HEAD^{tree}", cwd=work) != tree:
            sys.exit("Clone tree mismatch")

        def run(name, cmd, *markers):
            print(f"[RUN] {name}", flush=True)
            path = out / (name + ".log")
            with path.open("w") as log:
                print("$", *cmd, file=log, flush=True)
                result = subprocess.run(cmd, cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT)
            text = path.read_text(errors="replace")
            if result.returncode or any(marker not in text for marker in markers):
                raise RuntimeError(f"{name} failed or missed a required result. Inspect {path}")
            print(f"[PASS] {name}", flush=True)
            return text

        def ordinary():
            run("full-check", ["make", "full-check"], "PASS: 23 tests", "PASS: 14 engine tests",
                "ALU ADD RTL TEST PASSED!", "PASS: seed 314159", "Square-wave program test passed!")
            matrix = run("engine-matrix", ["make", "engine-matrix"],
                         *(f"FIFO depth {d} | seed 314159" for d in (1, 3, 4)))
            if matrix.count("PASS: 14 engine tests") != 3:
                raise RuntimeError("Missing depth result")
            run("faults", ["make", "faults"], "PASS: detected all four injected faults")

        def proofs():
            run("formal", ["make", "formal"], "FORMAL_PASS 6 induction proofs, 71 cover goals, 15 mutations detected")
            for target in ("engine-synth", "engine-xc7"):
                run(target, ["make", target, f"YOSYS={yosys}"], "Found and reported 0 problems")

        launcher = ["bash", "verification/uvm/run_isolated.sh"]
        def uvm():
            run("uvm-engine-matrix", launcher + ["uvm-engine-matrix"],
                *(f"UVM_ENGINE_PASS seed={s}" for s in (314159, 42, 271828)))
            run("uvm-engine-faults", launcher + ["uvm-engine-faults"],
                "PASS: 3 timing faults, 3 recovery faults and 1 GPIO coverage fault detected")

        def coverage():
            run("coverage", ["make", "coverage"], "COVERAGE_PASS 51 runs", "10493/10493 RTL points")

        for cmd in (["python3", "--version"], ["make", "--version"], ["verilator", "--version"],
                    ["c++", "--version"], ["git", "--version"]):
            run(cmd[0], cmd)
        # Finish installing the shared isolated UVM tools before parallel builds.
        run("uvm-setup", launcher + ["uvm-engine-images"])
        run("uvm-versions", [str(uvm_python), "-m", "pip", "show", "verilator", "uvmls"])
        with ThreadPoolExecutor(max_workers=int(env.get("RELEASE_JOBS", "1"))) as pool:
            list(pool.map(lambda job: job(), (uvm, coverage, proofs, ordinary)))
        if git("status", "--porcelain", cwd=work):
            raise RuntimeError("Checks changed the clean clone")
        build = work / "obj_dir"
        for item in ["formal/all.json", "engine-synth.log", "engine-xc7.log",
                     "rtl_coverage/report/summary.json", "rtl_coverage/report/points.csv",
                     "rtl_coverage/report/rtl_coverage.html"]:
            dest = out / "reports" / item
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(build / item, dest)
        for pattern, count in [("uvm_engine/negative_*.log", 7), ("uvm_engine/seed_*.log", 3),
                               ("core_regression/fault_*.log", 4)]:
            logs = list(build.glob(pattern))
            if len(logs) != count:
                raise RuntimeError(f"Missing logs for {pattern}")
            for log in logs:
                shutil.copyfile(log, out / "reports" / log.name)
    manifest = dict(commit=sha, tree=tree, started_utc=stamp, status="PASS", sha256={
        str(p.relative_to(out)): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in sorted(out.rglob("*")) if p.is_file()})
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    archive = out.with_suffix(".zip")
    with ZipFile(archive, "x", ZIP_DEFLATED) as z:
        for path in sorted(out.rglob("*")):
            if path.is_file():
                z.write(path, path.relative_to(out))
    print(f"RELEASE_PASS {sha}\nEvidence: {archive}")


if __name__ == "__main__":
    main()
