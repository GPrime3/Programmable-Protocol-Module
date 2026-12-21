"""Host-level regression with port-only stimulus, per-edge comparison and pin checks."""
import argparse
from pathlib import Path
import random
import subprocess
import sys

from .engine_model import Drive, Edge, Engine
from .run_regression import PROGRAMS, assemble_image, State
from .protocol_checks import BIT, InputDriver, check_i2c


def check(ok, why):
    if not ok:
        raise ValueError(why)


class Bench:
    def __init__(self, folder, depth, seed, *, coverage=False):
        self.coverage = coverage
        self.folder = folder
        self.depth = depth
        self.rng = random.Random(seed)
        self.ref = Engine(depth)
        self.stimulus, self.expected = [], []
        self.tick(reset=1, run=0)
        self.tick(reset=1, run=0)

    def tick(self, **pins):
        drive = Drive(**pins)
        expected = self.ref.clock(drive)
        self.stimulus.append(drive)
        self.expected.append(expected)
        return expected

    def load(self, program):
        if isinstance(program, str):
            image = self.folder / f"{program}.hex"
            assemble_image(PROGRAMS / f"{program}.asm", image)
            words = [int(w, 16) for w in image.read_text().splitlines()]
        else:
            words = program
        for i, word in enumerate(words):
            e = self.tick(run=0, load_valid=1, load_data=word, load_last=int(i+1 == len(words)))
            check(e.load_ready and e.words == i+1, "Load handshake failed")
        check(e.image_valid and not e.fault, "Image was not committed")

    def stream(self, words, count, *, invert=0, stop=True, block=0, randomize=False):
        """Emit legal ready/valid traffic. A pending producer must never change its word."""
        sent = received = pending = 0
        for cycle in range(50000):
            if sent < len(words) and (not randomize or self.rng.randrange(4)):
                pending = 1
            ready = cycle >= block and (not randomize or self.rng.randrange(5) == 0)
            e = self.tick(tx_valid=pending, tx_data=words[sent] if pending else 0,
                          rx_ready=int(ready), fixture=invert)
            if pending and e.tx_ready:
                sent += 1
                pending = 0
            if ready and e.rx_valid:
                received += 1
            check(not e.fault, "Engine fault while streaming")
            if sent == len(words) and received == count and (e.halted or not stop):
                return
        raise ValueError(f"Host timeout after sending {sent}, receiving {received}")

    def simulate(self, name, wave):
        path = self.folder / name
        stimulus = path.with_suffix(".stim")
        stimulus.write_text(str(len(self.stimulus)) + "\n" + "".join(
            " ".join(f"{x:x}" for x in drive) + "\n" for drive in self.stimulus))
        cmd = [str(self.folder / "Vtb_protocol_engine"), f"+vectors={stimulus}"]
        if self.coverage:
            cmd.append(f"+verilator+coverage+file+{path}.dat")
        if wave:
            cmd.append(f"+wave={path}.vcd")
        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=45, text=True)
        path.with_suffix(".log").write_text(result.stdout)
        rows = []
        for line in result.stdout.splitlines():
            if not line.startswith("EDGE "):
                continue
            _, index, *values = line.split()
            n = len(rows)
            check(n < len(self.expected) and int(index) == n, "Trace misalignment")
            check(len(values) == len(Edge._fields), f"Invalid trace record: {line}")
            obs = Edge(*(int(v, 16) for v in values))
            for field, want, got in zip(Edge._fields, self.expected[n], obs):
                if want != got:
                    raise ValueError(f"edge {n} {field} expected 0x{want:X}, got 0x{got:X}, "
                                     f"drive={self.stimulus[n]}. See {path}.log")
            rows.append(obs)
        check(result.returncode == 0 and len(rows) == len(self.expected) and
              "ENGINE_DONE" in result.stdout.splitlines(), "Incomplete simulation\n" + result.stdout[-800:])
        self.rows = rows
        self.received = [row.rx_data for d, row in zip(self.stimulus, rows) if d.rx_ready and row.rx_valid]
        self.sent = [d.tx_data for d, row in zip(self.stimulus, rows) if d.tx_valid and row.tx_ready]
        return rows


def registers(b, wave):
    words = [0x00000000, 0x89abcdef, 0xffffffff, 0x80000001]
    b.load("host_registers")
    for _ in range(5):
        b.tick()
    b.stream(words, 4, block=20)
    for _ in range(4):
        b.tick(rx_ready=1)
    rows = b.simulate("registers", wave)
    check(b.sent == words and b.received == words[::-1], "Wrong register routing or order")
    check(rows[-1].halted and rows[-1].z and not rows[-1].rx_level, "HALT or flag error")
    return "32-bit transfers through R0-R3, flags preserved, RX drains after HALT"


def echo(b, wave):
    data = [b.rng.getrandbits(32) for _ in range(256)]
    b.load("host_echo")
    for _ in range(9):
        b.tick()
    b.stream(data, len(data), stop=False, block=64, randomize=True)
    for _ in range(5):
        b.tick(rx_ready=1)
    rows = b.simulate("echo", wave)
    check(b.sent == data == b.received, "Lost, duplicated or reordered data")
    ev = b.ref.events
    check(ev["empty"] and ev["full"] and ev["replace_tx"] and ev["replace_rx"],
          f"Missing boundary coverage: {ev}")
    check(rows[-1].tx_level == rows[-1].rx_level == 0, "Residual words")
    return f"256 words in order, stalls PULL={ev['empty']} PUSH={ev['full']}, both full replacements"


def push(b, wave):
    b.load("host_push")
    for _ in range(3*b.depth + 15):
        b.tick()
    for _ in range(4*b.depth + 25):
        b.tick(rx_ready=1)
    rows = b.simulate("push", wave)
    check(b.received == list(range(len(b.received))) and len(b.received) > b.depth,
          "Unexpected or missing counter values")
    check(max(r.rx_level for r in rows) == b.depth and b.ref.events["full"] >= 10, "No full stall")
    return "counter held at full RX and resumed without gaps"


def restart(b, wave):
    b.load("host_echo")
    for i in range(2*b.depth+1):
        for _ in range(16):
            if b.tick(tx_valid=1, tx_data=0xcafe0000+i).tx_ready:
                break
        else:
            raise ValueError("Could not fill both queues")
    for _ in range(4):
        b.tick()
    mark = len(b.stimulus)
    b.tick(run=0)
    b.stream([0x12345678], 1, stop=False)
    b.tick(reset=1, run=1, tx_valid=1, tx_data=99)
    b.tick()
    b.load([0x0200])
    b.tick()
    rows = b.simulate("restart", wave)
    check(rows[mark-1].rx_level == rows[mark-1].tx_level == b.depth, "Both queues must be full")
    check(rows[mark].image_valid and rows[mark].tx_level == rows[mark].rx_level == 0, "Bad stop")
    check(b.received == [0x12345678] and rows[-1].halted and not rows[-3].image_valid,
          "Stale word or firmware after reset")
    return "stop flushes data, restart retains firmware, reset invalidates firmware"


def loader(b, wave):
    b.tick(run=0, load_valid=1, load_data=0x1015)
    b.tick(run=0)
    # Keep every pending word stable until accepted, including across stop.
    partial = len(b.stimulus)
    b.tick(run=1, load_valid=1, load_data=0x0200, load_last=1)
    b.tick(run=0, load_valid=1, load_data=0x0200, load_last=1)
    live = len(b.stimulus)
    for _ in range(3):
        b.tick(run=1, load_valid=1, load_data=0x1042)
    b.tick(run=0, load_valid=1, load_data=0x1042)
    b.tick(run=0, load_valid=1, load_data=0x0200, load_last=1)
    b.tick()
    b.tick()
    b.load([0x7001])  # Address 1 belonged to the previous, longer program.
    b.tick()
    b.tick()
    b.load([0x0200])
    b.tick()
    rows = b.simulate("loader", wave)
    r = rows[partial]
    check(r.pc == 0 and not r.image_valid and not r.load_ready, "Incomplete load")
    check(all(not r.load_ready and r.r0 == 21 for r in rows[live:live+3])
          and rows[live+1].halted, "Live write disturbed the old program")
    check(rows[live+3].load_ready and rows[live+3].words == 1 and not rows[live+3].image_valid
          and rows[live+6].halted and rows[live+6].r0 == 0x42, "Lost delayed replacement")
    check(rows[-3].fault and rows[-3].halted and not rows[-3].gpio_oe, "Missing range fault")
    check(rows[-1].halted and not rows[-1].fault, "Failed to recover")
    return "partial load, live write rejection, shorter image, bounds fault and recovery"


def capacity(b, wave):
    b.load([0x70ff] + [0]*254 + [0x0200])
    b.tick()
    b.tick()
    last = len(b.stimulus)-1
    for _ in range(256):
        b.tick(run=0, load_valid=1)
    blocked = len(b.stimulus)
    for run in (0, 0, 0, 0, 1):
        b.tick(run=run, load_valid=1, load_data=0x0200, load_last=1)
    b.tick(reset=1, run=0)
    # Reset wins even on the prospective overflow edge. No beat is accepted.
    for _ in range(255):
        b.tick(run=0, load_valid=1)
    collision = len(b.stimulus)
    b.tick(reset=1, run=0, load_valid=1)
    b.load([0x0200])
    b.tick()
    rows = b.simulate("capacity", wave)
    check(rows[last].words == 256 and rows[last].pc == 255 and rows[last].halted, "Address 255")
    check(all(r.fault and not r.load_ready and not r.image_valid and r.words == 256
              for r in rows[blocked:blocked+5]), "Overflow lock failed")
    r = rows[collision]
    check(rows[collision-1].words == 255 and not r.load_ready and not r.words
          and not r.image_valid and not r.fault, "Reset lost priority at word 256")
    check(rows[-1].halted and not rows[-1].fault, "Reset recovery")
    return "address 255 executed, overlong image rejected until reset"


def recovery(b, wave):
    # SET GPIO1, drive both pins, then fall off the end. The low GPIO0
    # must stay released even before the synchronous stop/reset is sampled.
    points = []
    for reset in (0, 1):
        for hold in (0, 2):
            b.load([0x4004, 0x4e06, 0x0000])
            for _ in range(3 + hold):
                b.tick()
            points.append((len(b.stimulus), reset, hold))
            b.tick(run=reset, reset=reset, fixture=2, pins=3)
            b.tick()
    rows = b.simulate("recovery", wave)
    for i, reset, hold in points:
        driven, trap = rows[i-hold-2], rows[i-1]
        check((driven.gpio_out, driven.gpio_oe) == (2, 3) and trap.fault
              and trap.gpio_oe == 0 and trap.halted == bool(hold), "Invalid fault setup")
        r = rows[i]
        check(r.gpio_in == 3 and not r.gpio_oe and not r.fault and not r.pc
              and not r.halted, "Drive reappeared during recovery")
        check(r.image_valid == (not reset) and rows[i+1].pc == (not reset),
              "Incorrect restart or reset invalidation")
    return "GPIO stays released on immediate and delayed stop/reset after bounds fault"


def decode(b, wave):
    points = []
    for nop, halt in ((0, 0x0200), (1, 0x0201), (0x01ff, 0x03ff)):
        b.load([nop, halt])
        points.append(len(b.stimulus))
        b.tick()
        b.tick(tx_valid=1, tx_data=0x55)
        b.tick(tx_valid=1, tx_data=0x55)
        b.tick(run=0)
    rows = b.simulate("decode", wave)
    for i in points:
        check(rows[i].pc == 1 and not rows[i].halted and rows[i].tx_ready,
              "NOP changed execution or blocked TX")
        check(all(r.halted and r.pc == 1 and not r.tx_ready and not r.tx_level and not r.fault
                  for r in rows[i+1:i+3]), "HALT alias changed PC or accepted TX")
    return "SYS padding ignored, TX closed on HALT issue and while halted"


def spi(b, wave):
    payload = [0xa5, 0x00, 0xff, 0x53, 0x81, 0x42, 0x7e, 0x18]
    b.load("host_spi")
    b.stream(payload+[256], len(payload), invert=1, block=1030)
    for _ in range(3):
        b.tick(rx_ready=1, fixture=1)
    rows = b.simulate("spi", wave)
    frames, edges, bits = [], [], []
    prev = rows[0]
    for cycle, row in enumerate(rows[1:], 1):
        selected = (row.gpio_oe & 2) and not (row.gpio_out & 2)
        changed = row.gpio_out ^ prev.gpio_out
        if selected:
            check(row.gpio_oe == 0x83, "Incorrect SPI direction")
        if changed & 1:
            check(selected and not (prev.gpio_out & 2), "Clock outside CS")
            edges.append(cycle)
            if row.gpio_out & 1:
                bits.append(row.gpio_out >> 7)
        if (row.gpio_out | prev.gpio_out) & 1:
            check(not (changed & 0x80), "MOSI changed during high clock")
        if changed & 2 and row.gpio_out & 2 and row.gpio_oe:
            check(len(edges) == 16 and len(bits) == 8, "Wrong SCLK count")
            check(all(v-u == 10 for u, v in zip(edges, edges[1:])), "Stretched SPI clock")
            frames.append(sum(bit << (7-k) for k, bit in enumerate(bits)))
            edges, bits = [], []
        prev = row
    check(frames == payload and b.received == [x ^ 255 for x in payload], "Bad SPI data")
    check(rows[-1].halted and rows[-1].gpio_out & 3 == 2, "SPI did not finish idle")
    return "8 full-duplex bytes, 20 clocks/bit, MISO = inverted MOSI"


def uart(b, wave):
    payload = [0x53, 0x00, 0xff]
    b.load("host_uart")
    b.stream(payload+[256], 0)
    rows = b.simulate("uart", wave)
    check_uart(rows, payload)
    return "3 host-selected UART frames, 868 cycles/bit"


def check_uart(rows, payload):
    levels = [r.gpio_out & 1 for r in rows]
    cursor = 1
    for value in payload:
        start = next((i for i in range(cursor, len(rows)) if levels[i-1] and not levels[i]), None)
        check(start is not None, "No UART start")
        frame = [0] + [(value >> i) & 1 for i in range(8)] + [1]
        cursor = start + 8680
        check(levels[start:cursor] == [bit for bit in frame for _ in range(868)], "UART timing")
        check(all(r.gpio_oe & 1 for r in rows[start:cursor]), "UART TX released")
    check(all(levels[cursor:]) and rows[-1].halted, "UART final idle")


def uart_rx(b, wave):
    b.load("host_uart_rx")
    frames = [(0x53, 1), (0x00, 1), (0xff, 1), (0xa6, 0)]
    starts = []
    for byte, stop in frames:
        b.tick(run=0, pins=1)
        for _ in range(20):
            b.tick(pins=1)
        starts.append(len(b.stimulus))
        for level in [0] + [(byte >> i) & 1 for i in range(8)] + [stop]:
            for _ in range(BIT):
                b.tick(pins=level)
        # Hold off the host past the end of the stop bit. At depth one the
        # second PUSH must stall without corrupting the byte in the FIFO.
        for _ in range(6):
            b.tick(pins=1, rx_ready=1)
    rows = b.simulate("uart_rx", wave)
    check(b.received == [x for pair in frames for x in pair], "Byte or stop sample lost")
    check(not any(r.gpio_oe or r.fault for r in rows), "RX drove a pin or faulted")
    for start in starts:
        end = start + 10*BIT
        reads = [i-start for i in range(start-20, end) if rows[i-1].instruction >> 11 == 6]
        check(reads == [BIT + BIT//2 + i*BIT for i in range(9)], "RX off center")
        check(rows[end-1].rx_level == min(2, b.depth) and rows[end-1].halted == (b.depth > 1),
              "RX backpressure failure")
        check(rows[end+5].halted and not rows[end+5].rx_level, "RX drain failure")
    return "four UART frames including low stop, center sampling and stalled host"


def wait_recovery(b, wave):
    checkpoints = []
    for word, reset in [(0x5fff, 1), (0x6100, 1), (0x5fff, 0), (0x6100, 0)]:
        # Drive GPIO1 and leave one word in each queue before interrupting.
        b.load([0x4004, 0x4e04, 0x8800, word, 0x0200])
        b.tick(tx_valid=1, tx_data=0x55)
        b.tick()
        b.tick()
        for _ in range(2048 if word == 0x5fff else 32):
            b.tick()
        cut = len(b.stimulus)
        b.tick(reset=reset, run=reset)
        if reset:
            b.tick()
            b.load([0x102a, 0x0200])
            b.tick()
            b.tick()
        else:
            for _ in range(3 + (4095 if word == 0x5fff else 1) + 1):
                b.tick(pins=1, rx_ready=1)
        checkpoints.append((cut, word, reset, len(b.stimulus)-1))
    rows = b.simulate("wait_recovery", wave)
    for cut, word, reset, end in checkpoints:
        old, cleared, done = rows[cut-1], rows[cut], rows[end]
        check((old.pc, old.instruction, old.gpio_oe, old.tx_level, old.rx_level, old.wait)
              == (3, word, 2, 1, 1, 2047 if word == 0x5fff else 0), "Incorrect stall setup")
        check(cleared.image_valid == 1-reset and not any((cleared.wait, cleared.pc,
              cleared.halted, cleared.gpio_out, cleared.gpio_oe, cleared.tx_level,
              cleared.rx_level, cleared.fault)), "State survived interruption")
        if reset:
            check(not rows[cut+1].image_valid and not rows[cut+1].pc and done.r0 == 42,
                  "Reset did not require a clean reload")
        else:
            check(rows[cut+1].pc == 1 and not rows[end-1].halted and rows[end-1].pc == 4,
                  "Restart timing changed")
        check(done.halted and not done.fault, "Failed to recover")
    return "reset and stop during WAIT 4095 and blocked WAITPIN"


def i2c_segments(b, names):
    # Open-loop replay uses predicted OE to schedule the target. The SV
    # fixture resolves actual DUT drive and UVM independently reacts to pins.
    b.load("host_i2c")
    segments = []
    for name in names:
        b.tick(run=0)
        drive = InputDriver(name)
        start = len(b.stimulus)
        for i in range(14000):
            oe = b.ref.cpu.gpio_oe
            external = drive.sample(i+1, oe) | (oe & 3)
            row = b.tick(pins=external, fixture=2, rx_ready=1, tx_valid=int(i == 0), tx_data=0xa5)
            if row.halted:
                break
        check(row.halted and not row.fault, "I2C timeout or trap")
        segments.append((name, start, len(b.stimulus)))
    return segments


def check_segments(rows, segments):
    for name, start, end in segments:
        # Convert fetched word and committed state to the core pin monitor format.
        trace = []
        for i in range(start, end):
            r, prev = rows[i], rows[i-1]
            trace.append(State(i-start+1, prev.pc, prev.instruction, r.pc, r.r0, r.r1,
                               r.r2, r.r3, r.z, r.gpio_out, r.gpio_oe, r.halted, r.wait, r.gpio_in))
        check_i2c(name, trace)


def i2c_late(b, wave):
    segments = i2c_segments(b, ("i2c_ack_hold", "i2c_nack_hold", "i2c_stop_hold"))
    rows = b.simulate("i2c_late", wave)
    check(b.sent == [0xa5]*3 and b.received == [0, 2, 0], "Incorrect stretched reply")
    check_segments(rows, segments)
    return "stretch ACK 17, NACK 31 and STOP 1024 clocks"


def swap(b, wave):
    segments = i2c_segments(b, ("i2c_stretch", "i2c_nack"))
    b.load("host_uart")
    first_tx = len(b.stimulus)
    b.stream([0x53, 0x100], 0)
    rows = b.simulate("swap", wave)
    check(b.sent == [0xa5, 0xa5, 0x53, 0x100] and b.received == [0, 2], "Bad ACK or NACK feedback")
    check_segments(rows, segments)
    check_uart(rows[first_tx:], [0x53])
    return "I2C stretch/ACK and NACK, then UART without a global reset"


TESTS = {f.__name__: f for f in (loader, capacity, registers, push, echo, restart, spi, uart, swap,
                                recovery, decode, uart_rx, wait_recovery, i2c_late)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--depth", type=int, default=4)
    parser.add_argument("--seed", type=int, default=314159)
    parser.add_argument("--case", choices=TESTS)
    parser.add_argument("--wave", action="store_true")
    args = parser.parse_args()
    folder = Path(f"obj_dir/engine_{args.depth}")
    tests = [args.case] if args.case else TESTS
    print(f"Host integration | FIFO depth {args.depth} | seed {args.seed}", flush=True)
    total = 0
    for name in tests:
        bench = Bench(folder, args.depth, args.seed)
        try:
            report = TESTS[name](bench, args.wave)
        except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
            print(f"[FAIL] {name} {exc}", file=sys.stderr)
            return 1
        print(f"[PASS] {name:<10} {report}")
        if args.wave and name in ("spi", "swap", "uart", "uart_rx", "i2c_late"):
            print("Host TX", " ".join(f"0x{x:02X}" for x in bench.sent))
            print("Host RX", " ".join(f"0x{x:02X}" for x in bench.received) or "(none)")
        total += len(bench.rows)
    print(f"PASS: {len(tests)} engine tests, {total} clock edges checked")
    if args.wave:
        print(f"Waveforms saved in {folder}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
