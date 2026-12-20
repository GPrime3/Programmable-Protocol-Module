"""Seeded, legal ALU programs with measured coverage and saved reproducers."""
import argparse
from collections import Counter
import json
import random
import subprocess
import sys

from .run_regression import BUILD, run_case

# Each tuple describes a valid ALU instruction. For shifts the final field is
# the immediate count, for binary instructions it is Rs.
OPS = ("ADD", "SUB", "AND", "OR", "XOR", "CMP", "MOV", "INC", "DEC", "LSHIFT", "RSHIFT")
BINS = [(f, rd, arg) for f in range(11) for rd in range(4)
        for arg in range(4 if f < 7 else 1 if f < 9 else 16)]
PROGRAM_COUNT = 8


def render(spec):
    f, rd, arg = spec
    suffix = f", R{arg}" if f < 7 else "" if f < 9 else f", {arg}"
    return f"{OPS[f]} R{rd}{suffix}"


def outcome_cases():
    # Give both possible post-instruction Z values a witness for every operation.
    lines = []
    for f in range(11):
        for value in (0, 1):
            lines += [f"LDI R0, {value}", f"LDI R1, {value if f in (2, 6) else 0}"]
            if f == 7 and value == 0:
                lines.append("DEC R0")
            lines.append(render((f, 0, 1 if f < 7 else 0)))
    return lines


def programs(seed):
    rng = random.Random(seed)
    scheduled = BINS.copy()
    rng.shuffle(scheduled)
    for i in range(PROGRAM_COUNT):
        lines = outcome_cases() if i == 0 else []
        # Stratify the legal combinations across all eight programs, then
        # mix in random loads and dependent operations without loops.
        for spec in scheduled[i::PROGRAM_COUNT]:
            lines.append(f"LDI R{rng.randrange(4)}, {rng.randrange(1024)}")
            lines.append(render(spec))
        while len(lines) < 255:
            if rng.randrange(5) == 0:
                val = rng.choice([0, 1, 511, 512, 1023, rng.randrange(1024)])
                lines.append(f"LDI R{rng.randrange(4)}, {val}")
            else:
                lines.append(render(rng.choice(BINS)))
        yield "\n".join(lines + ["HALT"]) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=314159)
    seed = parser.parse_args().seed
    seen, flags = Counter(), Counter()
    cycles = 0
    for i, source in enumerate(programs(seed)):
        name = f"seed_{seed}_{i}"
        path = BUILD / f"{name}.asm"
        path.write_text(source, encoding="ascii")
        try:
            rows = run_case(name, path, verbose=False)
        except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
            print(f"[FAIL] {path}: {exc}", file=sys.stderr)
            return 1
        if len(rows) != 256 or rows[-1].pc != 255:
            raise ValueError(f"{path} did not run through address 255")
        cycles += len(rows)
        # Count only observed instructions after model/RTL comparison succeeds.
        for row in rows:
            word = row.instruction
            if word >> 12 == 2:
                f, rd, rs = (word >> 4) & 15, (word >> 10) & 3, (word >> 8) & 3
                arg = rs if f < 7 else 0 if f < 9 else word & 15
                seen[f, rd, arg] += 1
                flags[f, row.Z] += 1
    coverage = {
        "seed": seed, "programs": PROGRAM_COUNT, "cycles": cycles, "alu_cycles": sum(seen.values()),
        "operands": {render(spec): seen[spec] for spec in BINS},
        "flags": {f"{op} Z={z}": flags[f, z] for f, op in enumerate(OPS) for z in (0, 1)}
    }
    report = BUILD / f"coverage_{seed}.json"
    report.write_text(json.dumps(coverage, indent=2) + "\n", encoding="ascii")
    missing = [label for group in ("operands", "flags") for label, hits in coverage[group].items() if not hits]
    if missing:
        raise ValueError(f"Missing coverage bins: {missing}")
    print(f"PASS: seed {seed}, {PROGRAM_COUNT} programs, {cycles} cycles, "
          f"{sum(seen.values())} ALU operations")
    print(f"Covered {len(BINS)}/{len(BINS)} ALU operand combinations and "
          f"{len(flags)}/22 operation/Z combinations. See {report}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
