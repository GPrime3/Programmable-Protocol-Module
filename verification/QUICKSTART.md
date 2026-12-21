# Programmable protocol CPU | RTL verification

For the host-programmable top level, start with [the engine tests](ENGINE.md) and run `make -f verification/rtl.mk full-check`. The sections below describe the individual CPU regression and the separate UVM tests.

Start at the repository root. The normal flow uses Python 3, GNU Make, Verilator with timing support, and a C++ compiler. The original six programs are still the baseline. All new firmware lives under `verification/programs` so the existing examples under `firmware` remain independent.

```bash
make -f verification/rtl.mk check
make -f verification/rtl.mk wave CASE=i2c_stretch
gtkwave obj_dir/core_regression/i2c_stretch.vcd
```

If your root Makefile includes `verification/rtl.mk`, the shorter `make check` also works.

`make check` includes `make python-tests` and `make smoke`. The Python examples assemble the checked-in sources directly and enforce a 20,000-step limit per protocol test. Generate a standalone image only when needed with e.g. `python3 assembler.py firmware/spi_tx.asm`. The short ADD smoke test writes its waveform to `obj_dir/smoke/protocol_cpu.vcd`.

## Inspect a passing trace and inject a failure

![Timing detail from the passing RTL trace](i2c_stretch.png)

The master releases GPIO0 at the end of cycle 3503. The target holds SCL low for five more clocks. During cycles 3504–3508, instruction 0x6100 reads the pin and PC stays at 0x12. At cycle 3509, SCL reads high and PC advances to 0x13. With a 10 ns simulation clock this delay adds 50 ns to the transaction.

In GTKWave choose `tb_core_regression` and view `clk`, `gpio_oe[0]`, `gpio_in[0]`, `gpio_in[1]`, `pc` and `instruction`. Zoom to 35.03–35.12 µs. A low OE releases the line. The sampled input reflects the resolved bus, including the target. The image above shows the input and OE sampled before each rising edge, alongside the resulting PC.

```bash
make -f verification/rtl.mk faults
```

The target first runs the positive regression. It then builds four temporary copies, each with one deliberate RTL bug. Compilation failures and unrelated errors do not count as detections. Each log is saved under `obj_dir/core_regression/fault_*.log`.

| Injected fault | Expected observation |
| --- | --- |
| CMP writes the XOR result into Rd | The PC 0x02 compare changes R0. The no-write assertion also fires. |
| Right shift fills with the sign bit | Cycle 2 gives 0xffffffff instead of 0x0001ffff. |
| WAIT preloads one count too few | WAIT 2 starts with a counter of zero. The expected counter is one. |
| WAITPIN advances on a high request before the pin rises | Cycle 3504 advances to 0x13 five cycles early. The stall assertion also fires. |

The fault target matches specific lines of RTL. If you refactor those lines, update the matching transformations in `fault_checks.py`.

## Test plan and expected results

Use `make -f verification/rtl.mk TARGET` with one of the following targets.

| Target | Tests | Execution cycles | Checks |
| --- | ---: | ---: | --- |
| baseline | 6 | 43 | NOP, HALT, LDI, ADD, Z, aliasing, wraparound |
| alu | 6 | 46 | SUB, logic, MOV, INC, DEC, logical shifts, CMP and branches |
| control | 5 | 4,213 | Counted loop, masks, pin direction, WAIT counts 0/1/2/4095, WAITPIN and square wave |
| protocols | 6 | 52,516 | SPI transmit, UART transmit/receive and three I²C target responses |
| regression | 23 | 56,818 | All directed tests above |
| random | 8 | 2,048 | Seeded, legal straight-line programs ending with HALT at address 255 |
| check | 31 core programs | 58,866 core cycles | Also runs lint, Python tests and the separate smoke bench |

Each test resets the core for two clocks and checks for state changes on two extra clocks after HALT. Those four clocks are excluded from the totals. The normal build uses assertions, timing and VCD trace support. The watchdog allows 20,000 execution cycles and 256 instruction words per program.

### What the checker sees

1. The runner assembles source into one image for the Python reference and the RTL. If a legacy assembler returns None for IN or OUT, the runner warns and calls the existing I/O encoder directly for just those words.
2. The reference advances one cycle at a time. Each directed test has a fixed final signature as a second check. GPIO stimulus is applied before the active clock edge. For I²C, the model and SystemVerilog bench each resolve their own master and target.
3. The bench fetches from a combinational instruction memory. It captures the old PC and instruction on the rising edge and samples the committed state 1 ns later.
4. The scoreboard checks each trace row, then the protocol monitor checks the waveform. Seven concurrent assertions cover reset, HALT, register preservation on CMP, ALU progress, WAITPIN stalls, WAIT countdown and branch side effects.

A STATE record contains the decimal cycle followed by hexadecimal fields in this order.

```text
fetch_pc instruction next_pc R0 R1 R2 R3 Z gpio_out gpio_oe halted wait_counter gpio_in
```

To reproduce a specific assembly program, use `make -f verification/rtl.mk program FILE=verification/programs/compare.asm`. This custom mode ties external inputs low. Use the named protocol cases for their stimulus.

### Protocol limits

| Case | Simulation contract at a 100 MHz testbench clock |
| --- | --- |
| spi_mode0 | GPIO0 SCLK, GPIO1 active-low CS, GPIO7 MOSI. One 0xA5 byte, 8 rising edges, 10 clocks per half-period, 5 MHz. |
| uart_send / uart_recv | GPIO0, 8N1, one 0x53 byte, 868 clocks per bit. TX checks each level for the full slot. RX checks sample times and stop bit. |
| i2c_ack / i2c_nack / i2c_stretch | GPIO0 SCL, GPIO1 SDA, ideal pull-ups, nominal 500 cycles per half-period. One raw 0xA5 byte, ninth-clock ACK or NACK, START and STOP. R2 contains 0 for ACK and 2 for NACK. |

Protocol timing is implemented in assembly. For example, the two I²C data paths take equal time because one executes a JMP and the other a NOP. These tests cover selected byte transfers. The engine suite also checks full-duplex SPI Mode 0. Multi-byte I²C transactions, full addressing, real pad behavior, CDC and physical timing closure remain open.

### ALU design and coverage

Read `rtl/protocol_cpu.sv` in two passes. The combinational logic selects a 32-bit result. The clocked process writes the result and updates Z once. CMP uses XOR for equality and suppresses writeback. The independent UVM scoreboard checks equality directly.

The core implements classes 0 through 8. HOST transfers use ready/valid ports. The standalone CPU bench ties them inactive. Use the engine bench for PULL and PUSH. Reserved primary opcodes hold state. WAIT 0 and 1 each take one cycle. WAIT N counts its issue edge. The chip wrapper must provide synchronized GPIO samples. Reset and HALT preserve the original interface.

**Architectural checks.** IN sets Z when the masked input is zero, as specified in ISA sections 7 and 13. The gpio test exercises both branch directions. Run `make -f verification/rtl.mk architecture` for standalone PC wrap, masked IN followed by BZ, and integrated HOST flag preservation. These Python checks also run under `check` and `full-check` and add no RTL cycles to the table.

```bash
make -f verification/rtl.mk random SEED=42
make -f verification/rtl.mk program FILE=obj_dir/core_regression/seed_42_0.asm
```

The default seed is 314159. The generator shuffles valid operand choices and mixes in random data, instruction dependencies and directed Z outcomes. The JSON report counts observed instructions after a successful cycle comparison.

- Seven binary operations × 16 ordered register pairs give 112 bins.
- INC and DEC × four destinations give 8 bins.
- Two shifts × four destinations × 16 shift counts give 128 bins.
- The separate 22 bins check both Z outcomes for every ALU operation.

These are operand selection and flag bins. They do not measure all possible 32-bit values, code coverage or complete ISA coverage.

## Optional UVM tests

For the full engine, see [System-level UVM verification](uvm/ENGINE_UVM.md). The commands below target the standalone CPU.

```bash
bash verification/uvm/run_isolated.sh uvm-alu
bash verification/uvm/run_isolated.sh uvm-add
```

The launcher needs Python 3.11+ with venv, compatible Linux wheels, a C++20 compiler and internet on the first run. It caches the Verilator 5.54.0 and uvmls 0.1.1 wheels in an isolated user environment for their simulator binary and bundled UVM 1.2 SV sources. The system Verilator stays unchanged. To use your own installation, set UVM_SRC to the directory containing uvm_pkg.sv and use `make -f verification/rtl.mk uvm-alu UVM_VERILATOR=/path/to/verilator`.

The existing add_test checks 49 observations. The extended alu_test reuses the driver and monitor for all 11 functions. It requires 609 observations and all 248 operand bins, with no UVM errors or fatals. The driver streams instructions directly, allowing two 8-bit PC wraps. This test bypasses instruction memory. The scoreboard predicts from the observed words and checks all registers, PC, Z and HALT. These standalone UVM tests use directed sequences. The standalone seeded ALU generator is in Python.

The optional build uses UVM_NO_DPI and allows nonfatal library warnings. The UVM macros can produce width warnings, and the UVM library can warn about an unsigned comparison. The normal regression retains strict lint. See `obj_dir/uvm_add/alu.log` and `obj_dir/uvm_add/run.log`.

## Formal verification

Run `bash verification/formal/run.sh isa` for the standalone instruction proof and its 37 witness goals. Run `make -f verification/rtl.mk formal` for the complete FIFO, CPU, ISA and loader checks, including 15 injected faults. See [Formal verification](formal/README.md) for setup, assumptions, scope and waveform commands.

## RTL code coverage

Run `make -f verification/rtl.mk coverage` to replay the integrated depth-four engine workloads under Verilator coverage. Open `obj_dir/rtl_coverage/report/rtl_coverage.html` for the results. See [RTL coverage](coverage/README.md) for per-suite metrics, new tests and scope.

## Qualify a committed V1 candidate

From a clean Git checkout on Linux or WSL, run `python3 verification/release.py`. Commit all intended changes first. The runner clones HEAD locally into temporary storage and never pushes. Set TMPDIR to a Linux filesystem with room for two UVM builds. Use Python 3.11+ with venv and pip, Git, Make, a C++20 compiler and Verilator for ordinary tests. The first run needs network access for the isolated UVM and formal tools. Synthesis uses the formal installation of YoWASP Yosys. The normal build and coverage have separate directories.

By default the suites run sequentially. With enough RAM and CPU, `RELEASE_JOBS=2 UVM_JOBS=2 python3 verification/release.py` runs two suites concurrently. The runner saves logs under `obj_dir/release/`. Only a successful run prints `RELEASE_PASS` and creates a ZIP containing the tested commit, tree, checksums, logs, formal results and coverage report. Preserve that ZIP outside the build directory. A new commit requires a new run for evidence tied to that commit. An XC7 estimate does not establish board timing.
