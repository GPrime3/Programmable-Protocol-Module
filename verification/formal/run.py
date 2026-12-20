"""Run SymbiYosys on this checkout. Keep traces and reject inconclusive runs."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

CFG = Path("verification/formal/engine.sby")
OUT = Path("obj_dir/formal")
COVERS = {"fifo1": 4, "fifo3": 4, "fifo4": 4, "cpu": 12, "isa": 37, "loader": 10}
# Test name, proof block, source module, old and new RTL, allowed failures.
MUTATIONS = [
    ("fifo4", "fifo4", "word_fifo", "out_valid ? storage[head]", "out_valid ? (storage[head] ^ 32'd1)",
     ("assert(out_data == f_queue[0])",)),
    ("cpu", "cpu", "protocol_cpu", "instruction[11:0] - 12'd1", "instruction[11:0] - 12'd2",
     ("assert({1'b0,wait_counter} +",)),
    ("loader", "loader", "protocol_engine", "if (load_fire) imem[write_addr]",
     "if (load_fire || (active && load_valid)) imem[write_addr]",
     # An illegal write can change a fetched instruction even when the
     # independently watched address in this witness points elsewhere.
     ("assert($stable(f_mem))", "assert($stable(instruction))")),
    ("bounds_oe", "loader", "protocol_engine", "(load_error || !in_range) ? 8'd0 : core_oe",
     "fault ? 8'd0 : core_oe", ("if (f_bad_pc) assert(gpio_oe==0)",)),
    ("in_flag", "cpu", "protocol_cpu", "z_flag <= (masked_input == 8'd0);",
     "z_flag <= z_flag;", ("assert(z_flag == ($past(f_sample) == 0))",)),
    ("ldi_sign", "isa", "protocol_cpu", "{22'd0, instruction[9:0]}",
     "{{22{instruction[9]}}, instruction[9:0]}", ("assert(current == $past(expected))",)),
    ("add_width", "isa", "protocol_cpu", "alu_result = lhs + rhs;",
     "alu_result = (lhs + rhs) & 32'h7fffffff;", ("assert(current == $past(expected))",)),
    ("signed_shift", "isa", "protocol_cpu", "lhs >> instruction[3:0]",
     "$signed(lhs) >>> instruction[3:0]", ("assert(current == $past(expected))",)),
    ("cmp_write", "isa", "protocol_cpu", "if (alu_func != ALU_CMP) registers[rd]",
     "registers[rd]", ("assert(current == $past(expected))",)),
    ("alu_flag", "isa", "protocol_cpu", "alu_result == 32'd0",
     "alu_result[0] == 1'b0", ("assert(z_flag == $past(s_z))",)),
    ("out_mask", "isa", "protocol_cpu", "(gpio_out & ~mask) | (registers[io_reg][7:0] & mask)",
     "(registers[io_reg][7:0] & mask)", ("assert(gpio_out == $past(s_out))",)),
    ("dir_mask", "isa", "protocol_cpu", "instruction[9] ? gpio_oe | mask",
     "instruction[9] ? mask", ("assert(gpio_oe == $past(s_oe))",)),
    ("bz_invert", "isa", "protocol_cpu", "BR_BZ:  pc <= z_flag ?",
     "BR_BZ:  pc <= !z_flag ?", ("assert(pc == $past(s_pc))",)),
    ("halt_padding", "isa", "protocol_cpu", "SYS_HALT: halted <= 1'b1;",
     "SYS_HALT: halted <= (instruction[8:0] == 0);", ("assert(halted == $past(s_halt))",)),
    ("reserved_sys", "isa", "protocol_cpu", "SYS_NOP:  pc <=",
     "SYS_NOP, 3'd2: pc <=", ("assert(pc == $past(s_pc))",)),
]


def tools():
    native = os.getenv("FORMAL_NATIVE") == "1"
    prefix = "" if native else "yowasp-"
    names = [prefix + n for n in ("sby", "yosys", "yosys-smtbmc", "yosys-witness")]
    for name in names + ["z3"]:
        if not shutil.which(name):
            raise SystemExit(f"Missing {name}. Run bash verification/formal/run.sh")
    sby, yosys, smtbmc, witness = names
    # Warm the YoWASP JIT cache before starting any child processes.
    subprocess.run([yosys, "-V"], check=True)
    subprocess.run(["z3", "-version"], check=True)
    return [sby, "--yosys", yosys, "--smtbmc", smtbmc, "--witness", witness]


def run_task(cmd, task, name, cwd):
    # Work on local temporary storage, including SBY's SQLite status database.
    # Store the tool transcript, proof summary and traces under obj_dir.
    target = OUT / name
    target.mkdir(parents=True, exist_ok=True)
    for item in ("PASS", "FAIL", "UNKNOWN", "ERROR", "status", "logfile.txt"):
        (target / item).unlink(missing_ok=True)
    for item in target.glob("trace*.vcd"):
        item.unlink()
    with (target / "console.log").open("w") as log:
        result = subprocess.run([*cmd, "-f", "-d", "job", str(CFG), task],
                                cwd=cwd, stdout=log, stderr=subprocess.STDOUT)
    job = cwd / "job"
    for item in ("PASS", "FAIL", "UNKNOWN", "ERROR", "status", "logfile.txt"):
        if (job / item).is_file():
            shutil.copyfile(job / item, target / item)
    for trace in (job / "engine_0").glob("trace*.vcd"):
        shutil.copyfile(trace, target / trace.name)
    if not (target / "status").exists():
        raise RuntimeError(f"{name} did not produce a status. See {target}/console.log")
    return target, result.returncode, (target / "status").read_text().split()[0]


def check(cmd, block, mode, cwd):
    name = f"{block}_{mode}"
    print(f"[RUN] {name}", flush=True)
    folder, rc, status = run_task(cmd, name, name, cwd)
    if rc or status != "PASS":
        raise RuntimeError(f"{name}: {status}. Inspect {folder}/console.log and any VCD.")
    result = (folder / "PASS").read_text().lower()
    if mode == "prove":
        if "successful proof by k-induction" not in result:
            raise RuntimeError(f"Missing induction confirmation in {folder}/PASS")
        print(f"[PASS] {name} by induction", flush=True)
        return {"task": name, "status": status, "method": "k-induction"}
    hits = result.count("reached cover statement")
    if hits != COVERS[block] or not any(folder.glob("trace*.vcd")):
        raise RuntimeError(f"{name}: reached {hits}/{COVERS[block]} or missing VCD")
    print(f"[PASS] {name} {hits}/{COVERS[block]} goals reached", flush=True)
    return {"task": name, "status": status, "reached": hits}


def negative(cmd, case, cwd):
    label, block, module, old, new, expected = case
    name = label + "_mutant"
    src = cwd / "rtl" / (module + ".sv")
    original = src.read_text()
    if original.count(old) != 1:
        raise RuntimeError(f"{name}: mutation pattern changed")
    prop = ("protocol_isa" if block == "isa" else module) + "_properties.svh"
    lines = (cwd / CFG.parent / prop).read_text().splitlines()
    allowed = []
    for pattern in expected:
        hits = [i for i, text in enumerate(lines, 1) if pattern in text]
        if len(hits) != 1:
            raise RuntimeError(f"{name}: review the expected assertion {pattern}")
        allowed.append(f"{prop}:{hits[0]}")
    src.write_text(original.replace(old, new))
    try:
        folder, rc, status = run_task(cmd, block + "_fault", name, cwd)
    finally:
        src.write_text(original)
    log = (folder / "console.log").read_text()
    failures = [line for line in log.splitlines() if "Assert failed in " in line]
    matched = [loc for loc in allowed if any(loc + "." in line for line in failures)]
    if rc != 2 or status != "FAIL" or not matched or not (folder / "trace.vcd").is_file():
        raise RuntimeError(f"{name}: expected counterexample at one of {allowed}. See {folder}/console.log")
    print(f"[DETECTED] {name} at {', '.join(matched)} -> {folder}/trace.vcd", flush=True)
    return {"task": name, "status": "DETECTED", "properties": matched}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", nargs="?", default="all",
                        choices=["all", "prove", "cover", "faults", *COVERS])
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    report = OUT / (args.suite + ".json")
    report.unlink(missing_ok=True)
    cmd = tools()
    results = []
    with tempfile.TemporaryDirectory(prefix="protocol-formal-") as tmp:
        cwd = Path(tmp)
        (cwd / "rtl").mkdir()
        (cwd / CFG.parent).mkdir(parents=True)
        sources = ("word_fifo.sv", "protocol_cpu.sv", "protocol_engine.sv")
        for path in [CFG, *CFG.parent.glob("*.svh"), *(Path("rtl") / src for src in sources)]:
            shutil.copyfile(path, cwd / path)
        for mode in ("prove", "cover"):
            for block in COVERS:
                baseline = (args.suite == "faults" and mode == "prove"
                            and any(case[1] == block for case in MUTATIONS))
                if args.suite in ("all", mode, block) or baseline:
                    results.append(check(cmd, block, mode, cwd))
        if args.suite in ("all", "faults"):
            for case in MUTATIONS:
                results.append(negative(cmd, case, cwd))
    report.write_text(json.dumps(results, indent=2) + "\n")
    proofs = sum("method" in row for row in results)
    covers = sum(row.get("reached", 0) for row in results)
    caught = sum(row["status"] == "DETECTED" for row in results)
    print(f"FORMAL_PASS {proofs} induction proofs, {covers} cover goals, {caught} mutations detected")
    print(f"Report: {report}")


if __name__ == "__main__":
    main()
