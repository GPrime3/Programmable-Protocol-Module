"""Require the correct first diagnostic for timing, recovery and coverage faults."""
from argparse import ArgumentParser
import re
from pathlib import Path
from shutil import copyfile
from subprocess import PIPE, STDOUT, run
from tempfile import TemporaryDirectory

BUILD = Path("obj_dir/uvm_engine")
SIM = (BUILD / "Vtb_uvm_engine").resolve()
# Image name, zero-based instruction address, original WAIT, expected diagnosis
CASES = (
    ("spi", 16, 0x5005, "SPI half-period"),
    ("uart", 8, 0x5363, "UART 8N1 slot data, timing or drive"),
    ("i2c", 5, 0x51F3, "I2C START hold or SCL high time"),
)
RECOVERY = (
    ("spi_stop", "UNPLANNED_STOP", "Truncated frame or undelivered host data"),
    ("uart_start", "EARLY_UART", "UART interruption missed data bit 2"),
    ("i2c_reply", "WRONG_ACK", "I2C target response disagrees with plan"),
)


def check(name, reason, seed, *, pc=None, before=None, argument=None, report="PINS"):
    with TemporaryDirectory(prefix="protocol-uvm-") as tmp:
        target = Path(tmp) / BUILD
        target.mkdir(parents=True)
        for program, *_ in CASES:
            image = BUILD / f"host_{program}.hex"
            copyfile(image, target / image.name)
        cmd = [SIM, "+UVM_NO_RELNOTES", f"+verilator+seed+{seed}"]
        if argument:
            cmd.append("+" + argument)
        else:
            path = target / f"host_{name}.hex"
            words = path.read_text(encoding="ascii").splitlines()
            if int(words[pc], 16) != before:
                raise ValueError(f"{name} changed at {pc}. Review the timing injection address.")
            words[pc] = f"{before - 1:04X}"
            path.write_text("\n".join(words) + "\n", encoding="ascii")
        result = run(cmd, cwd=tmp, stdout=PIPE, stderr=STDOUT, text=True, timeout=120)
        log = BUILD / f"negative_{name}_{seed}.log"
        log.write_text(result.stdout, encoding="utf-8")
        # UVM 1.2 can call $finish with exit code zero on a fatal report.
        failures = [line for line in result.stdout.splitlines()
                    if line.startswith(("UVM_FATAL ", "UVM_ERROR ")) and " : " not in line]
        if (result.returncode < 0 or not failures or f"[{report}]" not in failures[0]
                or reason not in failures[0]):
            raise RuntimeError(f"Did not catch the expected {name} violation. See {log}")
        # A final check can emit the observation count after UVM calls $finish
        # in the same time slot. Require the exact fatal summary in this case.
        if report == "GPIO_CROSS":
            if (len(failures) != 1 or not failures[0].startswith("UVM_FATAL ")
                    or not re.search(r"(?m)^UVM_FATAL +: +1 *$", result.stdout)
                    or not re.search(r"(?m)^UVM_ERROR +: +0 *$", result.stdout)
                    or "GPIO(Z x register)=f7 " not in result.stdout):
                raise RuntimeError(f"Expected only the missing nonzero R3 bin. See {log}")
        elif "ENGINE_OBSERVED" in result.stdout:
            raise RuntimeError(f"Did not catch the expected {name} violation. See {log}")
        label = name if argument else f"{name} PC {pc}"
        print(f"[DETECTED] {label}: {reason}")


if __name__ == "__main__":
    parser = ArgumentParser()
    parser.add_argument("--seed", required=True, type=int)
    seed = parser.parse_args().seed
    for name, pc, before, reason in CASES:
        check(name, reason, seed, pc=pc, before=before)
    for name, argument, reason in RECOVERY:
        check(name, reason, seed, argument=argument)
    check("gpio_cross", "Missing timed GPIO branch/register combination", seed,
          argument="GPIO_LOOKALIKE", report="GPIO_CROSS")
    print("PASS: 3 timing faults, 3 recovery faults and 1 GPIO coverage fault detected by UVM")
