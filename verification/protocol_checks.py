"""Sampled stimulus and independent checks on the pin traces from Verilator."""

BIT = 868
START = 21

# Literal instruction words keep this trace checker independent of the assembler.
WAITPIN_SCL_HIGH = 0x6100  # WAITPIN GPIO0, HIGH
IN_R2_SDA = 0x3404         # IN R2, 0x02
# Zero-based SCL release index and extra cycles.
STRETCH = {"i2c_stretch": (2, 5), "i2c_ack_hold": (8, 17),
           "i2c_nack_hold": (8, 31), "i2c_stop_hold": (9, 1024)}
NACK = {"i2c_nack", "i2c_nack_hold"}


class InputDriver:
    """Create a deterministic replay of external levels for the model and RTL."""
    def __init__(self, name):
        self.name = name
        self.scl = 1
        self.rises = 0
        self.ack = False
        self.release, self.delay = STRETCH.get(name, (2, 0))

    def sample(self, cycle, oe):
        if self.name == "gpio":
            return 0xA5
        if self.name == "waitpin":
            return 0x80 if 4 <= cycle < 8 else 0
        if self.name == "uart_recv":
            slot = (cycle - START) // BIT
            if 1 <= slot <= 8:
                return (0x53 >> (slot - 1)) & 1
            return 0 if slot == 0 else 1
        if not self.name.startswith("i2c_"):
            return 0

        # Ideal pull-ups. Latches must stay low, verified on the observed trace.
        scl = int(not (oe & 1))
        if self.rises == self.release and not self.scl and scl and self.delay:
            scl = 0
            self.delay -= 1
        if not self.scl and scl:
            self.rises += 1
        if self.scl and not scl:
            self.ack = (self.rises == 8 and self.name not in NACK)
        self.scl = scl
        sda = int(not (oe & 2) and not self.ack)
        return scl | (sda << 1)


def require(condition, explanation):
    if not condition:
        raise ValueError(explanation)


def check_pins(name, rows):
    if name == "square":
        edges = [b.cycle for a, b in zip(rows, rows[1:]) if (a.gpio_out ^ b.gpio_out) & 1]
        require(edges == list(range(3, 58, 6)), f"Unexpected GPIO0 edge cycles {edges}")
        return "GPIO0 high and low each last 6 cycles"
    if name == "spi_mode0":
        return check_spi(rows)
    if name == "uart_send":
        return check_tx(rows)
    if name == "uart_recv":
        reads = [r.cycle for r in rows if (r.instruction >> 11) == 6]
        require(reads == [START + BIT + BIT // 2 + i * BIT for i in range(9)],
                f"UART sample cycles {reads}")
        require(all(not (r.gpio_oe & 1) for r in rows), "RX pin was driven")
        require(rows[-1].R0 == 0x53 and rows[-1].R3 == 1, "Bad UART RX frame")
        return "RX 0x53, 8 data samples and stop sampled at bit centers"
    if name.startswith("i2c_"):
        return check_i2c(name, rows)
    return ""


def check_spi(rows):
    selected = [r for r in rows if (r.gpio_oe & 2) and not (r.gpio_out & 2)]
    require(selected and selected[-1].cycle - selected[0].cycle + 1 == len(selected),
            "Expected one contiguous chip-select pulse")
    require(all((r.gpio_oe & 0x83) == 0x83 for r in selected), "Undriven SPI pin")
    require(not (selected[0].gpio_out & 1) and not (selected[-1].gpio_out & 1),
            "Mode 0 clock must idle low")
    edges, bits = [], []
    for a, b in zip(rows, rows[1:]):
        if (a.gpio_out ^ b.gpio_out) & 1:
            require(not ((a.gpio_out | b.gpio_out) & 2), "SCLK changed outside CS")
            edges.append(b.cycle)
            if b.gpio_out & 1:
                bits.append(b.gpio_out >> 7)
        if (a.gpio_out | b.gpio_out) & 1:
            require(not ((a.gpio_out ^ b.gpio_out) & 0x80), "MOSI changed near SCLK high")
    require(len(edges) == 16 and all(b-a == 10 for a, b in zip(edges, edges[1:])),
            f"Bad SCLK edge cycles {edges}")
    require(bits == [1, 0, 1, 0, 0, 1, 0, 1], f"SPI captured {bits}")
    return "SPI mode 0, 0xA5, 20 cycles/bit"


def check_tx(rows):
    levels = [r.gpio_out & 1 for r in rows]
    start = next((i for i in range(1, len(rows)) if levels[i-1] and not levels[i]), None)
    require(start is not None and start >= BIT, "Missing UART idle/start edge")
    require(all(levels[start-BIT:start]), "Idle must stay high for one bit")
    require(all(r.gpio_oe & 1 for r in rows[start-BIT:]), "TX was released")
    # 0x53 in wire order, with start and stop.
    for i, level in enumerate([0, 1, 1, 0, 0, 1, 0, 1, 0, 1]):
        window = levels[start+i*BIT:start+(i+1)*BIT]
        require(window == [level] * BIT, f"TX slot {i} timing or data mismatch")
    return "TX 0x53, all 10 slots checked at 868 cycles/bit"


def check_i2c(name, rows):
    # Each gpio_in sample corresponds to the PRE-edge bus. Look at the previous
    # state to check which device owned SDA while the CPU read the ACK.
    before = 3
    starts, stops, rises, falls, bits, stalls, samples = [], [], [], [], [], [], []
    for i, row in enumerate(rows):
        pins = row.gpio_in & 3
        scl, sda = pins & 1, pins >> 1
        old_scl, old_sda = before & 1, before >> 1
        require((row.gpio_oe & row.gpio_out & 3) == 0, "Active high drive on I2C")
        if old_scl and scl and sda != old_sda:
            (stops if sda else starts).append(row.cycle)
        if scl and not old_scl:
            rises.append(row.cycle)
            bits.append(sda)
        if old_scl and not scl:
            falls.append(row.cycle)
        if row.instruction == WAITPIN_SCL_HIGH and row.pc == row.fetch_pc:
            stalls.append(row.cycle)
            if len(rises) == 9:
                require(not sda and rows[i-1].gpio_oe & 2, "SDA released before STOP")
            if len(rises) == 8:
                require(not (rows[i-1].gpio_oe & 2), "SDA driven during stretched ACK")
            require(i and not scl and not (rows[i-1].gpio_oe & 1), "Invalid clock stretch")
        if row.instruction == IN_R2_SDA:
            require(i and scl and not (rows[i-1].gpio_oe & 2), "Master must release SDA for ACK")
            samples.append(row.cycle)
        before = pins

    nack = int(name in NACK)
    release, extra = STRETCH.get(name, (2, 0))
    low = [500]*10
    low[release] += extra
    require(len(starts) == len(stops) == 1 and len(falls) == len(rises) == 10,
            f"Invalid START/STOP or clock count {starts} {stops} {falls} {rises}")
    require(falls[0] - starts[0] == 500 and stops[0] - rises[9] == 500,
            "Bad framing around START or STOP")
    # The tenth SCL release is for STOP and carries no data.
    require(bits == [1, 0, 1, 0, 0, 1, 0, 1, nack, 0], f"Unexpected I2C samples {bits}")
    require([r-f for r, f in zip(rises, falls)] == low,
            "SCL low interval or stretch duration mismatch")
    require([f-r for f, r in zip(falls[1:], rises)] == [500]*9, "SCL high interval mismatch")
    require(stalls == list(range(rises[release]-extra, rises[release])), f"Unexpected stalled cycles {stalls}")
    require(samples == [rises[8]+250] and rows[-1].R2 == (nack << 1), "Bad ACK sample")
    require(rows[-1].gpio_in == 3 and rows[-1].gpio_oe == 0, "Bus not idle")
    return f"I2C 0xA5, {'NACK' if nack else 'ACK'}, {len(stalls)} stretch cycles, bus released"
