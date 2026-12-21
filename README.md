# Programmable Protocol Emulator

A small SystemVerilog processor runs UART, SPI and I²C firmware on eight GPIO pins. The host can stop the engine, replace its program and change protocols without resetting the system. The same instruction decoder, registers and GPIO logic execute every program.

**V1 is a synthesizable digital design.** The timing examples use a 100 MHz simulation clock. FPGA bring-up, board I/O, timing closure and ASIC implementation remain outside this release.

[Host interface](verification/ENGINE.md) · [Write firmware](docs/FIRMWARE.md) · [ISA reference](docs/ISA_v0.1.md) · [Verification results](docs/VERIFICATION.md)

## Watch the engine change protocols

Use Linux or WSL with Python 3.11+, GNU Make, a C++20 compiler and Verilator 5.032 or 5.054. GTKWave is optional. Run from the repository root.

```bash
make engine-wave DEMO=swap
```

The test loads an I²C program, sends the same byte twice, then loads a UART transmitter into the same engine. The I²C target stretches the first transaction by five clocks and acknowledges it. It rejects the second. UART then sends the ASCII letter S.

| Phase | Host sends | Host receives | What to look for |
| --- | --- | --- | --- |
| I²C ACK | `0xA5` | `0x00` | SCL stays low after the engine releases it |
| I²C NACK | `0xA5` | `0x02` | SDA is high on clock nine |
| Reprogram | 18 instruction words on the loader | — | `run` goes low and `reset` stays low |
| UART TX | `0x53`, then `0x100` | — | Ten 8N1 bit slots, then idle high and HALT |

```bash
gtkwave obj_dir/engine_4/swap.vcd
```

Add `run`, `reset`, `load_valid`, `image_words`, `pc`, `gpio_oe`, `gpio_in` and `gpio_out`. GPIO0 changes roles from open-drain SCL to driven UART TX. The [engine guide](verification/ENGINE.md) explains the programming and FIFO handshakes.

## Architecture

```mermaid
flowchart LR
    H["Host"] -->|16-bit program| L["Loader and bounds check"]
    L --> M["256 × 16 instruction RAM"]
    M -->|instruction| C["CPU · 4 × 32-bit registers"]
    C -->|8-bit PC| M
    H -->|32-bit words| T["TX FIFO"]
    T -->|PULL| C
    C -->|PUSH| R["RX FIFO"]
    R --> H
    C -->|data and enables| G["8 GPIO channels"]
    G -->|sampled inputs| C
```

The [CPU](rtl/protocol_cpu.sv) executes one ordinary instruction per clock. Firmware budgets the cycles spent on branches, shifts and pin updates. A counted wait consumes a fixed number of edges. A pin wait or a blocked host transfer can stall indefinitely. The [engine](rtl/protocol_engine.sv) connects the CPU to instruction memory and two [FIFOs](rtl/word_fifo.sv), each four words deep by default.

## What a stalled clock looks like

![I²C timing trace showing five extra clocks at the same program counter](verification/i2c_stretch.png)

This standalone CPU trace shows why firmware reads the pin after releasing SCL. The target holds the line low during cycles 3504–3508. The PC stays at `0x12` until the sampled input rises at cycle 3509. [Reproduce the trace and inject a WAITPIN fault](verification/QUICKSTART.md).

## Run the checks

| Command | What it checks |
| --- | --- |
| `make python-tests` | Assembler and standalone firmware examples, no HDL tools needed |
| `make full-check` | Lint, Python checks, CPU smoke test, directed and randomized RTL tests, host integration |
| `make engine-matrix` | The host suite at FIFO depths 1, 3 and 4 |
| `bash verification/uvm/run_isolated.sh uvm-engine-matrix` | Three constrained-random UVM seeds with independent pin monitors |
| `make formal` | Six induction proofs, 71 cover goals and 15 injected mutations |
| `make coverage` | Combined line, branch, expression and toggle coverage at depth four |
| `python3 verification/release.py` | Qualify a clean committed checkout and archive results |

The isolated tools require Python venv, pip and internet access on first use. The [verification guide](docs/VERIFICATION.md) gives the results, assumptions and limits. A complete qualification includes generic synthesis and an XC7 resource estimate.

## Source guide

- [Assembler](assembler.py) and [instruction encoders](encoders.py) translate assembly into 16-bit words.
- [CPU model](cpu.py) and [engine model](verification/engine_model.py) predict state at each clock edge.
- [Host firmware](verification/programs/) contains regression workloads. [Original examples](firmware/) run in the standalone Python tests.
- [UVM](verification/uvm/ENGINE_UVM.md), [formal](verification/formal/README.md) and [coverage](verification/coverage/README.md) describe each verification method.

## License

License selection is pending. This repository currently includes no project license.
