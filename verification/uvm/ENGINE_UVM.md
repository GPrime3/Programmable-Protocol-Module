# System-level UVM verification

The engine test runs the actual `protocol_engine` top with four-entry TX and RX FIFOs. Its only DUT connections are the programming interface, host streams, status and GPIO ports. The existing standalone CPU and Python regressions remain available.

## Run from the project root in Linux or WSL

```bash
bash verification/uvm/run_isolated.sh uvm-engine
bash verification/uvm/run_isolated.sh uvm-engine-matrix
bash verification/uvm/run_isolated.sh uvm-engine-faults
```

The first command runs seed 314159. The matrix runs 314159, 42 and 271828 in separate simulator processes. To reproduce one run, use `SEED=42 bash verification/uvm/run_isolated.sh uvm-engine`. Use a nonzero positive seed. The fault target first requires a successful run with the original images.

The launcher uses Python 3.11+ with venv, make, a C++20 compiler and compatible Linux wheels. It caches Verilator 5.54.0 and UVM 1.2 sources from uvmls 0.1.1 in a user virtual environment. If Z3 is unavailable on PATH it installs the z3-solver 4.13.4.0 wheel there. The initial setup needs internet access. Set `UVM_JOBS=2` to reduce parallel compiler jobs. The ordinary Verilator installation remains unchanged. With a prepared toolchain, set `UVM_SRC`, put z3 on PATH and use `make -f verification/rtl.mk uvm-engine UVM_VERILATOR=/path/to/verilator`.

Look for `UVM_ENGINE_PASS` in the make output. The runner checks the observation marker and the UVM report's error and fatal counts even when the simulator exits successfully. Per-seed logs and firmware images are in `obj_dir/uvm_engine`. Keep generated objects, logs and the UVM transaction database out of Git.

## What the bench checks

- **Sequence and driver** — 14 constrained plans per seed cover burst lengths, stall durations, interruption points, payloads, register selection and WAIT counts. Random loader gaps and RX readiness stress backpressure. The driver holds pending TX data and drives at the falling edge.
- **Monitor** — samples handshakes and input pins at the rising edge, then committed state 1 ns later. Two independent subscribers receive the same observation.
- **Engine scoreboard** — reconstructs the program from accepted loads and models the PC, registers, Z, waits, GPIO and queues. It predicts port handshakes, read data, levels, image status, fault, GPIO, PC and HALT every cycle. Internal architectural state is inferred from observable behavior. The existing Python regression provides direct internal-state comparisons.
- **Pin checker** — compares the actual serial pins with accepted host bytes. It does not consume the ISA predictor's expected data. The SPI fixture inverts MOSI on MISO. I²C uses an ideal resolved bus with target-controlled ACK and stretching.

The sequence checks NOP and HALT with nonzero padding and five unsupported decode classes. It also exercises partial loads, blocked writes, a 256-word image, overflow, a fetch outside the image, stop/restart, synchronous reset during full queues and draining RX after HALT. The timed GPIO program uses WAIT, WAITPIN, masked I/O, BZ and conditional INC. The protocol programs come from `verification/programs/host_{spi,uart,i2c}.asm` through the existing assembler.

| Gate per seed | Required observations |
| --- | --- |
| Decoder and control | All nine opcode classes, BZ and BNZ both taken and untaken, WAIT and WAITPIN held |
| Host data | All four source and destination registers, both branch outcomes crossed with the four return registers |
| FIFOs | Both levels 0 through 4, stalls on empty and full, same-edge replacement in both full queues, stop and reset with both queues full |
| SPI mode 0 | Eight full-duplex bytes, 16 edges per select and 10 clocks per half period |
| I²C | Two raw bytes, START, ninth-clock response and STOP. One ACK with a five-clock stretch and one NACK without stretching |
| UART TX | Three 8N1 frames, each level checked over 868 clocks per bit |

Coverage gates use explicit SystemVerilog bit masks and counters. They measure these scenarios only. The test does not claim exhaustive ISA coverage, RTL code coverage, formal proof, board timing or full protocol compliance. UART RX and FIFO depth variation remain in the separate regressions.

## Demonstrate a failing test

`uvm-engine-faults` uses temporary copies of the assembled images. It shortens one WAIT by one clock per image. The instruction model sees the same mutated program as the DUT, so these checks exercise the independent wire-level expectations. Only the corresponding first UVM pin-checker failure counts as a detection.

| Program | Word address (decimal) | Expected diagnosis |
| --- | ---: | --- |
| SPI | 16 | SPI half-period |
| UART | 8 | UART 8N1 slot data, timing or drive |
| I²C | 5 | I2C START hold or SCL high time |

The three `negative_*.log` files intentionally contain a UVM fatal report. Normal `seed_*.log` runs must have no errors or fatals. If firmware moves a WAIT, review the guarded instruction addresses in `engine_faults.py`.

## Recorded simulation results

Verilator 5.54.0, UVM 1.2, Z3 4.13.4 and FIFO depth 4. Each positive run passed all coverage gates with zero UVM errors and fatals. The initial synchronous reset edge is included. TX and RX counts intentionally differ because programs can transmit without returning data and reset/stop tests discard queued words.

| Seed | Clock edges | Host TX accepted | Host RX consumed | Random plans |
| ---: | ---: | ---: | ---: | ---: |
| 314159 | 53,223 | 259 | 236 | 14 |
| 42 | 53,220 | 264 | 241 | 14 |
| 271828 | 53,253 | 270 | 247 | 14 |
| Total | 159,696 | 793 | 724 | 42 |

Seed 314159 detected all three timing mutations. The extra baseline run for those mutations is excluded from the table. Counts can differ with another toolchain. The bundled UVM macros and library produce nonfatal width and unsigned-comparison warnings at compilation. The UVM report counts refer to simulation.
