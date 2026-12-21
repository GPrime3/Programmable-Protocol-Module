"""Collect checked runs of the depth-four protocol engine using two benches."""
from pathlib import Path
import re
import subprocess

from ..protocol_checks import check_pins
from ..random_alu import programs
from ..run_regression import PROGRAMS, PROTOCOLS, SUITES, State, assemble_image, reference_trace
from ..test_engine import Bench, TESTS, check

OUT = Path("obj_dir/rtl_coverage")
ENGINE = OUT / "engine"
UVM = OUT / "uvm"
SEED = 314159
UVM_SEEDS = (314159, 42, 271828)


def replay(b, name, source):
    """Replay a CPU program through real ready/valid loader and instruction RAM."""
    image = ENGINE / f"{name}.hex"
    size = assemble_image(source, image)
    expected = reference_trace(name, image, size)
    b.load([int(word, 16) for word in image.read_text().splitlines()])
    start = len(b.stimulus)
    for ref in expected:
        if name.startswith("i2c_"):
            # Release only the master's drive contribution. In the SV bench
            # fixture 2 resolves the external pins against the DUT outputs.
            b.tick(pins=ref.gpio_in | (b.ref.cpu.gpio_oe & 3), fixture=2)
        else:
            b.tick(pins=ref.gpio_in)
    for _ in range(3):
        b.tick()
    rows = b.simulate(name, False)
    observed = []
    for i, ref in enumerate(expected, start):
        prev, r = rows[i-1], rows[i]
        sample = State(i-start+1, prev.pc, prev.instruction, r.pc, r.r0, r.r1, r.r2, r.r3,
                       r.z, r.gpio_out, r.gpio_oe, r.halted, r.wait, r.gpio_in)
        check(not r.fault and sample == ref, f"{name} cycle {sample.cycle}: {sample} != {ref}")
        observed.append(sample)
    check(rows[-1].halted and not rows[-1].fault, f"{name} did not halt cleanly")
    check_pins(name, observed)


def baseline():
    for group, cases in SUITES.items():
        for name in cases:
            base = "i2c_byte" if name in PROTOCOLS and name.startswith("i2c_") else name
            yield group, name, replay, name, PROGRAMS / (base + ".asm")
    for i, text in enumerate(programs(SEED)):
        name = f"random_{SEED}_{i}"
        source = ENGINE / (name + ".asm")
        source.write_text(text, encoding="ascii")
        yield "random", name, replay, name, source
    for name, case in TESTS.items():
        yield "host", name, case, False


def run_python(jobs):
    for group, name, test, *args in jobs:
        dat = ENGINE / (name + ".dat")
        dat.unlink(missing_ok=True)
        b = Bench(ENGINE, 4, SEED, coverage=True)
        test(b, *args)
        check(dat.is_file(), f"No coverage for {name}")
        print(f"[PASS] {group:10} {name:20} {len(b.rows):6} edges", flush=True)
        yield group, name, dat, len(b.rows)


def run_uvm():
    # The UVM agent expects obj_dir/uvm_engine under its working directory.
    # Give it private images and transaction logs, separate from normal runs.
    images = UVM / "obj_dir/uvm_engine"
    images.mkdir(parents=True, exist_ok=True)
    for name in ("host_spi", "host_uart", "host_i2c"):
        assemble_image(PROGRAMS / f"{name}.asm", images / f"{name}.hex")
    for seed in UVM_SEEDS:
        name = f"uvm_{seed}"
        dat = UVM / (name + ".dat")
        dat.unlink(missing_ok=True)
        cmd = ["./Vtb_uvm_engine", "+UVM_NO_RELNOTES", f"+verilator+seed+{seed}",
               f"+verilator+coverage+file+{dat.name}"]
        log = dat.with_suffix(".log")
        with log.open("w") as f:
            result = subprocess.run(cmd, cwd=UVM, stdout=f, stderr=subprocess.STDOUT, timeout=180)
        text = log.read_text()
        observed = re.search(r"ENGINE_OBSERVED (\d+) edges, .*?, 14 randomized plans", text)
        clean = all(re.search(rf"^UVM_{key} +: +0 *$", text, re.M)
                    for key in ("WARNING", "ERROR", "FATAL"))
        bad = re.search(r"^%Warning|[Ff]ailed to (start|find).*solver", text, re.M)
        recovery = "[RECOVERY] cancelled=3f recovered=3f" in text
        check(result.returncode == 0 and observed and recovery and clean and not bad and dat.is_file(),
              f"UVM seed {seed} failed. Inspect {log}")
        edges = int(observed[1])
        print(f"[PASS] uvm        {name:20} {edges:6} edges", flush=True)
        yield "uvm", name, dat, edges


def main():
    from .closure import cases
    from .report import Coverage

    out = OUT / "report"
    for filename in ("summary.json", "points.csv", "rtl_coverage.html"):
        (out / filename).unlink(missing_ok=True)
    coverage = Coverage()
    for stream in (run_python(baseline()), run_uvm(), run_python(cases())):
        for row in stream:
            coverage.record(*row)
    coverage.report(out)


if __name__ == "__main__":
    main()
