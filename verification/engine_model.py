"""Reference model for protocol_engine. Reuse cpu.py for the original opcodes."""
from collections import Counter, deque
from typing import NamedTuple

from cpu import ProtocolCPU


class Drive(NamedTuple):
    reset: int = 0
    run: int = 1
    load_valid: int = 0
    load_data: int = 0
    load_last: int = 0
    tx_valid: int = 0
    tx_data: int = 0
    rx_ready: int = 0
    pins: int = 0
    fixture: int = 0


class Edge(NamedTuple):
    # Handshakes use the values before the rising edge.
    load_ready: int
    tx_ready: int
    rx_valid: int
    rx_data: int
    gpio_in: int
    # Everything below is sampled after the edge.
    image_valid: int
    words: int
    fault: int
    tx_level: int
    rx_level: int
    pc: int
    halted: int
    r0: int
    r1: int
    r2: int
    r3: int
    z: int
    wait: int
    gpio_out: int
    gpio_oe: int
    instruction: int


def reserved(word):
    """The RTL holds state on an unsupported decode. The assembler rejects it."""
    op, sub = word >> 12, (word >> 8) & 15
    return (op > 8 or (op == 0 and sub >= 4)
            or (op == 2 and ((word >> 4) & 15) > 10)
            or (op == 6 and (word & 0xc0) != 0)
            or (op == 7 and sub >= 12))


class Engine:
    def __init__(self, depth):
        self.depth = depth
        self.tx, self.rx = deque(), deque()
        self.cpu = ProtocolCPU()
        self.completed = False
        self.load_error = False
        self.words = []
        self.events = Counter()

    def clock(self, d):
        cpu = self.cpu
        active = d.run and not d.reset and self.completed
        can_load = not (d.reset or d.run or self.load_error)
        inside = cpu.pc < len(self.words)
        word = self.words[cpu.pc] if inside else 0x0200
        executing = active and not cpu.halted
        pull = executing and (word >> 11) == 0x10
        push = executing and (word >> 11) == 0x11
        reg = (word >> 9) & 3
        pins = d.pins
        if d.fixture == 1:
            pins = 0 if cpu.gpio_out & 0x80 else 4
        elif d.fixture == 2 and inside and not self.load_error:
            # A bounds fault releases the pads even before stop/reset is sampled.
            pins &= ~cpu.gpio_oe | cpu.gpio_out
        valid = active and bool(self.rx)
        data = self.rx[0] if valid else 0
        ready = executing and (word >> 9) != 1 and (len(self.tx) < self.depth or pull)

        if d.reset:
            self.completed = self.load_error = False
            self.words.clear()
        elif can_load and d.load_valid:
            if self.completed:
                self.words.clear()
            self.words.append(d.load_data)
            cpu.instruction_memory[len(self.words)-1] = d.load_data
            self.completed = bool(d.load_last)
            self.load_error = len(self.words) == 256 and not self.completed

        if not active:
            self.tx.clear()
            self.rx.clear()
            # Keep the loaded image. The caller's CPU reset may clear IMEM.
            cpu = self.cpu = ProtocolCPU()
            cpu.instruction_memory[:len(self.words)] = self.words
        else:
            # Host can free RX space that a PUSH uses on this same edge.
            if valid and d.rx_ready:
                if push and len(self.rx) == self.depth:
                    self.events["replace_rx"] += 1
                self.rx.popleft()
            cpu.gpio_in = pins
            if pull:
                if self.tx:
                    if d.tx_valid and len(self.tx) == self.depth:
                        self.events["replace_tx"] += 1
                    cpu.registers[reg] = self.tx.popleft()
                    cpu.pc = (cpu.pc + 1) & 0xff
                    self.events["pull"] += 1
                else:
                    self.events["empty"] += 1
            elif push:
                if len(self.rx) < self.depth:
                    self.rx.append(cpu.registers[reg])
                    cpu.pc = (cpu.pc + 1) & 0xff
                    self.events["push"] += 1
                else:
                    self.events["full"] += 1
            elif not inside:
                cpu.halted = True
            elif executing and not reserved(word):
                cpu.step()
            # An ingress transfer is visible to PULL on the following edge.
            if ready and d.tx_valid:
                self.tx.append(d.tx_data)

        outside = cpu.pc >= len(self.words)
        fault = self.load_error or (active and outside)
        next_word = 0x0200 if outside else self.words[cpu.pc]
        return Edge(int(can_load), int(ready), int(valid), data, pins, int(self.completed),
                    len(self.words), int(fault), len(self.tx), len(self.rx), cpu.pc,
                    int(cpu.halted), *cpu.registers, int(cpu.z_flag), cpu.wait_counter,
                    cpu.gpio_out, 0 if fault else cpu.gpio_oe, next_word)
