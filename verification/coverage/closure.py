"""Directed checks for gaps found after replaying the legal firmware suites."""
from ..test_engine import check


def reserved_hold(b):
    # Each reserved encoding must hold the PC and preserve nontrivial state.
    # Raw words are intentional. These are not legal assembler instructions.
    words = ([fn << 9 for fn in range(2, 8)]                      # SYS
             + [0x2100 | (fn << 4) for fn in range(11, 16)]   # ALU
             + [0x6100 | (mode << 6) for mode in (1, 2, 3)]   # WAITPIN
             + [0x7c5a]                                       # BRANCH
             + [op << 12 for op in range(9, 16)])             # opcode
    # LDI R0,90 / LDI R1,3 / CMP R0,R0 / SET 2 / DIR 2,OUT
    prefix = [0x105a, 0x1403, 0x2050, 0x4004, 0x4e04]
    holds = []
    for word in words:
        b.load(prefix + [word, 0x0200])
        for _ in prefix:
            b.tick()
        for pins in (3, 2, 3):
            holds.append((len(b.stimulus), word))
            b.tick(pins=pins)
        b.tick(run=0)
    b.load([0x0200])
    b.tick()
    rows = b.simulate("reserved_hold", False)
    for i, word in holds:
        r = rows[i]
        check((r.instruction, r.pc, r.r0, r.r1, r.r2, r.r3, r.z, r.wait,
               r.gpio_out, r.gpio_oe, r.halted, r.fault, r.rx_valid)
              == (word, len(prefix), 90, 3, 0, 0, 1, 0, 2, 2, 0, 0, 0),
              f"Reserved word {word:04x} changed state on edge {i}")
    check(rows[-1].halted and not rows[-1].fault, "Stop/reload recovery failed")


def gpio_walk(b):
    # Sample a single high input, copy it to the output latch and drive just
    # that wire. Release it before clearing. Read all zeros and verify Z.
    words = []
    for i in range(8):
        mask = 1 << (i + 1)  # mask field occupies bits 8:1
        words.extend([0x31fe, 0x39fe, 0x4e00 | mask, 0x4c00 | mask, 0x45fe, 0x33fe])
    b.load(words + [0x0200])
    first = len(b.stimulus)
    for i in range(8):
        for value in (1 << i, 0, 0, 1 << i, 0, 0):
            b.tick(pins=value)
    b.tick()
    rows = b.simulate("gpio_walk", False)
    for i in range(8):
        pin = 1 << i
        sample, latch, drive, release, clear, zero = rows[first+6*i:first+6*i+6]
        check((sample.r0, sample.z, latch.gpio_out, latch.gpio_oe) == (pin, 0, pin, 0),
              f"Bad input or output mask on GPIO{i}")
        check((drive.gpio_oe, drive.gpio_out, release.gpio_oe, release.gpio_out,
               clear.gpio_out, zero.r1, zero.z) == (pin, pin, 0, pin, 0, 0, 1),
              f"Bad drive or release on GPIO{i}")
    check(rows[-1].halted, "GPIO walk did not complete")


def imem_replace(b):
    # Every address has a different word. Test both bit directions regardless
    # of the RAM's initial contents. The testbench checks the entire image at
    # each commit. Only the final all-NOP image is executed.
    pattern = [(addr * 0x0101) ^ 0xa55a for addr in range(256)]
    commits = []
    for image in (pattern, [w ^ 0xffff for w in pattern], pattern, [0] * 256):
        b.load(image)
        commits.append(len(b.stimulus) - 1)
    first = len(b.stimulus)
    for _ in range(257):
        b.tick()
    b.tick(run=0)
    b.load([0x0200])
    b.tick()
    rows = b.simulate("imem_replace", False)
    for i in commits:
        check(rows[i].image_valid and rows[i].words == 256 and not rows[i].fault,
              "Bad full image descriptor")
    for i, r in enumerate(rows[first:first+257]):
        check(r.pc == (i+1) % 256 and r.instruction == 0 and not r.fault and not r.halted,
              f"Bad NOP fetch or PC wrap after {i+1} edges")
    check(rows[-1].halted and rows[-1].words == 1 and not rows[-1].fault,
          "Short replacement after a full image failed")


def cases():
    for test in (reserved_hold, gpio_walk, imem_replace):
        yield "closure", test.__name__, test
