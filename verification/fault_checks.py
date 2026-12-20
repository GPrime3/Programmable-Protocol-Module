"""Prove four specific injected faults are detected, using temporary design copies."""
from pathlib import Path
import resource
import shutil
import subprocess
import sys
import tempfile

# A compilation error or timeout never counts as a detected RTL fault.
FAULTS = [
    ("compare", "if (alu_func != ALU_CMP) registers[rd] <= alu_result;",
     "registers[rd] <= alu_result;", "CMP wrote a register"),
    ("shifts", "lhs >> instruction[3:0]", "$signed(lhs) >>> instruction[3:0]",
     "R0 expected 0x1FFFF, got 0xFFFFFFFF"),
    ("waits", "instruction[11:0] - 12'd1;", "instruction[11:0] - 12'd2;",
     "wait_counter expected 0x1, got 0x0"),
    ("i2c_stretch", "gpio_in[instruction[11:9]] == instruction[8]",
     "gpio_in[instruction[11:9]] == instruction[8] || instruction[8]",
     "WAITPIN changed state during a stall"),
]


def main():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    rtl = Path("rtl/protocol_cpu.sv")
    original = rtl.read_text()
    for case, correct, fault, marker in FAULTS:
        if original.count(correct) != 1:
            raise ValueError(f"Update the {case} mutation to match the current source")
        with tempfile.TemporaryDirectory(prefix="protocol-fault-") as tmp:
            root = Path(tmp)
            (root / "rtl").mkdir()
            (root / rtl).write_text(original.replace(correct, fault))
            for module in ("assembler", "cpu", "encoders", "isa", "parsing"):
                shutil.copyfile(f"{module}.py", root / f"{module}.py")
            shutil.copytree("verification", root / "verification",
                            ignore=shutil.ignore_patterns("__pycache__", "*.vcd", "*.png"))
            result = subprocess.run(["make", "-f", "verification/rtl.mk", case],
                                    cwd=root, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, timeout=300)
            log = root / f"obj_dir/core_regression/{case}.log"
            report = result.stdout + (log.read_text() if log.exists() else "")
            Path(f"obj_dir/core_regression/fault_{case}.log").write_text(report)
            if result.returncode == 0 or marker not in report or "[FAIL]" not in result.stdout:
                print(result.stdout[-1200:], file=sys.stderr)
                raise ValueError(f"{case} did not produce the expected failure")
            print("[DETECTED]", case, "-", marker, flush=True)
    print("PASS: detected all four injected faults")


if __name__ == "__main__":
    main()
