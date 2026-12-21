# System-level UVM verification

The engine test runs the actual `protocol_engine` top with four-entry TX and RX FIFOs. Its only DUT connections are the programming interface, host streams, status and GPIO ports. The existing standalone CPU and Python regressions remain available.

## Run from the project root in Linux or WSL

```bash
bash verification/uvm/run_isolated.sh uvm-engine
bash verification/uvm/run_isolated.sh uvm-engine-matrix
bash verification/uvm/run_isolated.sh uvm-engine-faults
bash verification/uvm/run_isolated.sh uvm-engine-wave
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
| SPI mode 0 | Ten complete full-duplex bytes, 16 edges per select and 10 clocks per half period |
| I²C | Four complete raw bytes with START, ninth-clock response and STOP. Require stretched ACK, stretched NACK and unstretched NACK |
| UART TX | Five complete 8N1 frames, each level checked over 868 clocks per bit |
| Recovery | Six planned interruptions, each followed by a separately checked fresh frame. Partial frames never count toward completed traffic |

Coverage gates use explicit SystemVerilog bit masks and counters. They measure these scenarios only. The test does not claim exhaustive ISA coverage, RTL code coverage, formal proof, board timing or full protocol compliance. UART RX and FIFO depth variation remain in the separate regressions.

## Interrupt and restart a transfer

The sequence exercises two controls for each protocol. A synchronous stop (`run=0, reset=0`) retains the firmware. Restart must work without another load. A synchronous reset (`run=1, reset=1`) invalidates it. Two subsequent run requests check that the engine stays inactive before reprogramming. Both paths must release all GPIO enables, clear the output latch, PC and queues, and prevent a transfer on the cancellation edge.

| Protocol | Interruption point | First completed transaction after recovery |
| --- | --- | --- |
| SPI | CS active immediately after SCLK rise 3, one extra byte queued | New full-duplex frame and exactly one inverted response |
| UART TX | Midway through data bit 2, one extra byte queued | New 8N1 frame, no host response |
| I²C | Third low period, three cycles into target stretching | New START through STOP, one response. Stop recovery uses NACK with seven stretch cycles. Reset recovery uses ACK with two |

Each cancelled byte is `0xA5`. SPI and UART also have `0xEE` waiting in TX. The first new payload is `0x53` after stop or `0x3C` after reset. The pin checker validates the observed phase before discarding incomplete state. An undeclared truncation still fails. I²C request data stays valid until accepted. The checker samples expected ACK and stretch with that handshake and compares them against the resolved pins. Verification metadata never reaches the RTL.

Look for six `[ABORT]` and six `[RESUME]` events and `[RECOVERY] cancelled=3f recovered=3f` per seed. From bit 0 through bit 5 the two masks encode SPI stop/reset, UART stop/reset and I²C stop/reset. A recovery bit requires a complete frame and the expected reply count.

The wave target records the actual UVM run. From the project root use

```bash
grep -E '\[(ABORT|RESUME)\] edge=' obj_dir/uvm_engine/seed_314159.log
gtkwave obj_dir/uvm_engine/recovery_314159.vcd
```

Inspect `run`, `reset`, `pc`, `image_valid`, `tx_level`, `rx_level`, `gpio_oe`, `gpio_in` and `gpio_out` under `tb_uvm_engine.dut`. Log edges are one-based. Edge N occurs at 10N − 5 ns. The monitor records settled state 1 ns later.

These tests verify local cancellation and subsequent execution with simulated peers. A released output is high impedance. The engine does not promise to finish an interrupted byte, issue an I²C STOP during reset or recover an external target that keeps holding the bus low.

## Demonstrate a failing test

`uvm-engine-faults` uses temporary copies of the assembled images. It shortens one WAIT by one clock per image. The instruction model sees the same mutated program as the DUT, so these checks exercise the independent wire-level expectations. Only the corresponding first UVM pin-checker failure counts as a detection.

| Program | Word address (decimal) | Expected diagnosis |
| --- | ---: | --- |
| SPI | 16 | SPI half-period |
| UART | 8 | UART 8N1 slot data, timing or drive |
| I²C | 5 | I2C START hold or SCL high time |

Three more runs keep firmware unchanged and perturb the test stimulus. An undeclared SPI stop must fail the idle check, a UART abort in the start bit must fail the phase check, and an inverted I²C target response must fail the ACK check. Only the matching first pin-checker error counts.

The scoreboard credits a GPIO cross bin on an accepted PUSH after matching the timed program in the observed loader words. The saved BZ result selects one of two rows and the PUSH register selects one of four columns. The seventh negative test replaces DIR with NOP in one case while preserving the image length and PUSH. The expected failure is `[GPIO_CROSS]` with mask `f7` instead of `ff`.

The seven `negative_*.log` files intentionally contain a UVM fatal report. Normal `seed_*.log` runs must have no warnings, errors or fatals. If firmware moves a WAIT, review the guarded instruction addresses in `engine_faults.py`.

## Recorded simulation results

Verilator 5.54.0, UVM 1.2, Z3 4.13.4 and FIFO depth 4. Each positive run passed all coverage gates with zero UVM errors and fatals. The initial synchronous reset edge is included. TX and RX counts intentionally differ because programs can transmit without returning data and reset/stop tests discard queued words.

| Seed | Clock edges | Host TX accepted | Host RX consumed | Random plans |
| ---: | ---: | ---: | ---: | ---: |
| 314159 | 107,761 | 279 | 240 | 14 |
| 42 | 107,758 | 284 | 245 | 14 |
| 271828 | 107,792 | 290 | 251 | 14 |
| Total | 323,311 | 853 | 736 | 42 |

Seed 314159 detected all three timing mutations, three recovery faults and the GPIO lookalike. The table counts each positive seed once. The 18 recovery cases are directed and are separate from the 42 randomized traffic plans. Counts can differ with another toolchain. The bundled UVM macros and library produce nonfatal width and unsigned-comparison warnings at compilation. The UVM report counts refer to simulation.
