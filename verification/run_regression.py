"""Assemble once per program, then compare the CPU model and RTL on every edge."""
import argparse
from pathlib import Path
import subprocess
import sys
import warnings
from typing import NamedTuple

from assembler import assemble
from cpu import ProtocolCPU
from .protocol_checks import InputDriver, check_pins


BUILD = Path("obj_dir/core_regression")
PROGRAMS = Path("verification/programs")
SIM = BUILD / "Vtb_core_regression"
LIMIT = 20000

# Explicit signatures give a second check in addition to the cycle comparison.
#             R0, R1, R2, R3, PC, Z, execution cycles incl. HALT, OUT, OE
BASE = {
    "basic": (5, 8, 0, 0, 2, 0, 3, 0, 0),
    "add":   (8, 3, 0, 0, 3, 0, 4, 0, 0),
    "zero":  (0, 0, 1023, 1023, 4, 0, 5, 0, 0),
    "alias": (28, 0, 0, 28, 4, 0, 5, 0, 0),
    "halt":  (0, 0, 0, 0, 0, 0, 1, 0, 0),
    "wrap":  (0, 0, 0, 0, 24, 1, 25, 0, 0),
}
ALU = {
    "sub":      (0xfffffffe, 5, 0, 0, 3, 0, 4, 0, 0),
    "sub_zero": (0, 0, 0, 1023, 3, 1, 4, 0, 0),
    "logic":    (10, 0, 0xaf, 0xa5, 8, 1, 9, 0, 0),
    "inc_dec":  (0, 0xffffffff, 0, 1, 6, 0, 7, 0, 0),
    "shifts":   (0x1ffff, 0, 0x40000000, 0, 10, 1, 11, 0, 0),
    "compare":  (7, 8, 0, 0, 13, 0, 11, 0, 0),
}
CONTROL = {
    "loop":     (8, 0, 0, 0, 4, 1, 26, 0, 0),
    "gpio":     (0, 0x80, 0x3c, 5, 14, 0, 13, 0x4d, 0xf0),
    "waits":    (1, 0, 0, 0, 5, 0, 4101, 0, 0),
    "waitpin":  (0, 0, 0, 0, 3, 0, 10, 0, 0),
    "square":   (0, 0, 0, 0, 8, 1, 63, 0, 1),
}
PROTOCOLS = {
    "spi_mode0":   (0xa500, 0, 0, 0, 16, 1, 178, 0x82, 0x83),
    "uart_send":   (0, 0, 0, 0, 14, 1, 9553, 1, 1),
    "uart_recv":   (0x53, 0, 0, 1, 11, 0, 8268, 0, 0),
    "i2c_ack":     (0xa500, 0, 0, 0x80, 39, 1, 11504, 0, 0),
    "i2c_nack":    (0xa500, 0, 2, 0x80, 39, 0, 11504, 0, 0),
    "i2c_stretch": (0xa500, 0, 0, 0x80, 39, 1, 11509, 0, 0),
}
SUITES = {"baseline": BASE, "alu": ALU, "control": CONTROL, "protocols": PROTOCOLS}
END = {name: state for group in SUITES.values() for name, state in group.items()}


class State(NamedTuple):
    cycle: int
    fetch_pc: int
    instruction: int
    pc: int
    R0: int
    R1: int
    R2: int
    R3: int
    Z: int
    gpio_out: int
    gpio_oe: int
    halted: int
    wait_counter: int
    gpio_in: int


def assemble_image(source, image):
    text = source.read_text(encoding="utf-8-sig")
    words = list(assemble(text))
    if any(w is None for w in words):
        # One earlier assembler had encode_io but omitted its dispatcher.
        # Only fill that exact gap. Never substitute for a wrong encoded word.
        from encoders import encode_io
        from parsing import is_label, parse_instruction_line, remove_comment

        lines = [remove_comment(line) for line in text.splitlines()]
        lines = [line for line in lines if line and not is_label(line)]
        if len(lines) != len(words):
            raise ValueError("Assembler returned an incomplete image")
        for index, word in enumerate(words):
            if word is not None:
                continue
            op, values = parse_instruction_line(lines[index])
            if op not in ("IN", "OUT") or len(values) != 2:
                raise ValueError(f"Unencoded instruction: {lines[index]}")
            warnings.warn("Legacy assembler returned None for I/O. Using encoders.encode_io directly.")
            words[index] = encode_io(op, *values)
    if not 1 <= len(words) <= 256 or any(not 0 <= w <= 0xffff for w in words):
        raise ValueError("Expected 1 to 256 unsigned 16-bit instructions")
    image.write_text("".join(f"{word:04X}\n" for word in words), encoding="ascii")
    return len(words)


def reference_trace(name, image, size):
    cpu = ProtocolCPU()
    cpu.load_hex(str(image))
    drive = InputDriver(name)
    trace = []
    for cycle in range(1, LIMIT + 1):
        if not 0 <= cpu.pc < size:
            raise ValueError(f"Model left the program at PC={cpu.pc}. Missing HALT?")
        cpu.gpio_in = drive.sample(cycle, cpu.gpio_oe)
        pc, word = cpu.pc, cpu.fetch()
        cpu.step()
        trace.append(State(cpu.cycle_count, pc, word, cpu.pc, *cpu.registers,
                           int(cpu.z_flag), cpu.gpio_out, cpu.gpio_oe, int(cpu.halted),
                           cpu.wait_counter, cpu.gpio_in))
        if cpu.halted:
            break
    else:
        raise ValueError(f"Model did not halt within {LIMIT} cycles")

    final = (*cpu.registers, cpu.pc, int(cpu.z_flag), cpu.cycle_count, cpu.gpio_out, cpu.gpio_oe)
    if name in END and final != END[name]:
        raise ValueError(f"Model end state {final} differs from test signature {END[name]}")
    return trace


def compare_cycle(expected, line):
    tokens = line.split()[1:]
    if len(tokens) != len(State._fields):
        raise ValueError(f"Incomplete STATE record: {line}")
    observed = State(int(tokens[0]), *(int(value, 16) for value in tokens[1:]))
    for field, want, got in zip(State._fields, expected, observed):
        if want != got:
            raise ValueError(f"cycle {expected.cycle}, PC=0x{expected.fetch_pc:02X}, "
                             f"instruction=0x{expected.instruction:04X}, "
                             f"{field} expected 0x{want:X}, got 0x{got:X}")
    return observed


def run_case(name, source, wave=False, verbose=True):
    image = BUILD / f"{name}.hex"
    inputs = BUILD / f"{name}.inputs"
    size = assemble_image(source, image)
    expected = reference_trace(name, image, size)
    cmd = [str(SIM), f"+program={image}", f"+words={size}", f"+limit={LIMIT}"]
    if name.startswith("i2c_"):
        # The SV target resolves the DUT's own pins, independent of model outputs.
        cmd.append("+i2c")
        if name == "i2c_nack":
            cmd.append("+nack")
        if name == "i2c_stretch":
            cmd.append("+stretch")
    else:
        inputs.write_text("".join(f"{row.gpio_in:02X}\n" for row in expected), encoding="ascii")
        cmd.append(f"+inputs={inputs}")
    if wave:
        cmd.append(f"+wave={BUILD / (name + '.vcd')}")
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=30)
    log = BUILD / f"{name}.log"
    log.write_text(result.stdout, encoding="utf-8")
    lines = result.stdout.splitlines()
    records = [line for line in lines if line.startswith("STATE ")]
    observed = [compare_cycle(row, line) for row, line in zip(expected, records)]
    if result.returncode != 0 or "HALT_STABLE" not in lines:
        raise ValueError(f"Simulation failed. See {log}\n" + "\n".join(lines[-5:]))
    if len(records) != len(expected):
        raise ValueError(f"Expected {len(expected)} cycles, got {len(records)}")
    summary = check_pins(name, observed)
    last = observed[-1]
    if verbose:
        print(f"[PASS] {name:<12} {len(records):5d} cycles  "
              + (summary or f"PC={last.pc} R0=0x{last.R0:08X} R1=0x{last.R1:08X} Z={last.Z}"))
    if wave:
        print(f"Waveform saved to {BUILD / (name + '.vcd')}")
    return observed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--case", choices=END)
    group.add_argument("--suite", choices=SUITES)
    group.add_argument("--program", type=Path, help="Custom terminating .asm, inputs tied low")
    parser.add_argument("--wave", action="store_true")
    args = parser.parse_args()
    cases = SUITES[args.suite] if args.suite else END
    if args.program:
        cases = ["custom"]
    elif args.case:
        cases = [args.case]

    total = 0
    for name in cases:
        base = "i2c_byte" if name in PROTOCOLS and name.startswith("i2c_") else name
        source = args.program or PROGRAMS / f"{base}.asm"
        try:
            total += len(run_case(name, source, args.wave))
        except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
            print(f"[FAIL] {name}: {exc}", file=sys.stderr)
            return 1
    print(f"PASS: {len(cases)} tests, {total} execution cycles checked")
    return 0


if __name__ == "__main__":
    sys.exit(main())
