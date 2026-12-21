# Formal verification of the programmable protocol engine

Run from the repository root on Linux or WSL. No board, simulator, UVM library or firmware image is needed for this suite.

```bash
make -f verification/rtl.mk formal
```

The first run needs Python 3 with venv, pip, internet access and compatible Linux wheels. The launcher caches YoWASP Yosys 0.72 (including SymbiYosys and SMTBMC) and Z3 4.13.4 in a separate virtual environment. Preparing the WebAssembly runtime can take a while. The tests run in local temporary directories to keep SBY's working files off Windows network and mounted filesystems. Logs, status, VCDs and the final JSON report go to `obj_dir/formal/`.

For a prepared, recent native installation with `sby`, `yosys`, `yosys-smtbmc`, `yosys-witness` and `z3` on PATH, set `FORMAL_NATIVE=1`. The pinned launcher is the reference configuration.

| Command from the repository root | What runs |
| --- | --- |
| `bash verification/formal/run.sh fifo3` | Non-power-of-two FIFO proof and cover |
| `bash verification/formal/run.sh cpu` | CPU proof and cover |
| `bash verification/formal/run.sh isa` | One-edge instruction proof and 37 reset-started witness goals |
| `bash verification/formal/run.sh loader` | Integrated engine proof and cover |
| `make -f verification/rtl.mk formal-prove` | All six safety tasks |
| `make -f verification/rtl.mk formal-cover` | All six sets of example traces |
| `make -f verification/rtl.mk formal-faults` | Four baseline proofs followed by 15 negative tests |

## What is proved

All six proof tasks require the base case and temporal induction to succeed. The configured induction depth is three. Successful induction establishes the listed invariants for arbitrary execution lengths under the stated assumptions. A bounded check, an induction result of UNKNOWN or a timeout cannot satisfy the runner.

- **FIFO** at depths 1, 3 and 4. Check occupancy, reset, ready/valid, no underflow or overflow, same-cycle replacement in a full queue and stability while backpressured. A shift queue stores accepted 32-bit words independently of the ring pointers. A mapping assertion compares every occupied slot, including across wraparound. Simultaneous transfer removes the old head first. Reset discards outstanding data.
- **CPU**. Check reset, HALT entry and state retention, branch destinations, CMP flag and register preservation, masked IN destination and flag effects, WAIT, level-sensitive WAITPIN, HOST PULL/PUSH handshakes and register effects. The WAIT specification counts elapsed cycles upwards. The implementation counts remaining cycles downwards. The invariant relates both quantities for every 12-bit count, including 4095. With no intervening reset, WAIT N consumes max(1,N) rising edges.
- **ISA**. The separate [one-edge checker](protocol_isa_properties.svh) reads the raw 16-bit instruction, current architectural state and port inputs. It computes the next state independently of the CPU decoder and ALU wires. It checks PC, HALT, Z, wait count, GPIO data and enables, all four registers, HOST ready/valid and valid PUSH data. All 65,536 input words are symbolic, including nonzero padding and reserved encodings.
- **Integrated loader**. Use the full engine with two depth-four FIFOs and 256 × 16 instruction RAM. Check the load lock during run, write contents and address, descriptor updates, retention, length limit, sticky overflow until reset, incomplete image lockout, fetch fault, GPIO release through stop and reset, inactive flush and blocked host transfers. One arbitrary fixed address checks memory stability and permitted writes for any of the 256 locations.

Inside the integrated proof, each FIFO also asserts that its pointers and occupancy agree. During development the induction step considered an unreachable starting state with seven entries in a four-word RX FIFO. Adding these **assertions** makes the solver prove the missing invariant. The FIFO count is never constrained by an assumption.

## Environment and scope

- A single cycle is one rising edge. The FIFO, CPU timing and engine proofs start with synchronous reset. Later reset, controls, payloads, GPIO samples and backpressure are symbolic. RAM and unused FIFO cells need no initial value.
- The ISA safety task has no input assumptions. It checks the HOST outputs immediately and compares the predicted state against the following sample, including the transition from the arbitrary initial state. The checker does not restrict the instruction stream to assembler output.
- The CPU timing proof, ISA witnesses and ISA negative tests start with reset and require a stable instruction when PC holds across consecutive non-reset cycles. The full engine checks this fetch behavior against its real instruction RAM. Reset-started CPU traces model the fetch interface. They need not represent one fixed program on later revisits to an address.
- No fairness assumption forces a pin level, valid or ready to arrive. The safety obligations require correct stalling and correct release when the condition occurs. They do not promise that an external device will respond.
- The ISA result is a local CPU state-transition proof against an executable specification. It cannot establish the specification itself, equivalence to the Python model, firmware correctness, arbitrary FIFO depths, physical timing, asynchronous inputs or protocol compliance. The protocol monitors and randomized tests cover complementary behaviors.
- Guarded includes add the properties only when their verification defines are set. Ordinary simulation and synthesis exclude all formal state. The default `full-check` target stays separate.

## Instruction checks

| Group | One-edge obligations | ISA witness goals |
| --- | --- | ---: |
| SYS and LDI | Ignore SYS padding, hold on HALT, increment NOP across 255, zero-extend the 10-bit immediate and preserve Z | 3 |
| ALU | Check all 11 functions including source and destination aliasing, 32-bit wrap, logical shifts and both CMP outcomes without writeback | 12 |
| IO and GPIO | Update Z on masked reads. Apply writes per pin and preserve unselected bits, other latches and Z | 8 |
| WAIT and WAITPIN | Advance only on completion or a matching level. The CPU timing proof separately counts elapsed cycles | 2 |
| BRANCH | JMP and both outcomes of BZ and BNZ with distinct target and fallthrough addresses | 5 |
| HOST | PULL and PUSH with high data bits and nonzero padding. Check stall and acceptance effects | 2 |
| Reserved | Unsupported SYS, ALU, WAITPIN mode, branch condition and primary opcode hold state, including active GPIO enables | 5 |

## Inspect witnesses

Cover mode has a 14-step search limit. It checks that example states can actually be reached under the witness contracts above. The traces do not by themselves prove any safety property. For the integrated and ISA cover searches and the ISA negative tests, SMTBMC maps memories to registers to accelerate witness generation. This changes only the solver representation.

| Block | Goals | Examples |
| --- | ---: | --- |
| FIFO | 4 per depth × 3 | Full replacement, empty no-bypass, release after backpressure, reset from full |
| CPU | 12 | Both IN flag transitions, HALT retention, delays 0/1/3, maximum-delay entry, pin and HOST releases, branch to 255 and PC wrap |
| ISA | 37 | See the instruction checks above |
| Engine | 10 | Stop and reset with nonzero internal enables outside the image, incomplete image, blocked live write, fetch trap, shorter replacement, PULL stall, full RX, post-HALT drain, execution from PC zero |

Look up which source property produced each trace in the task's PASS file. Trace numbering can differ between runs. The runner copies the VCDs beside the summary. To inspect the first integrated trace, run

```bash
cat obj_dir/formal/loader_cover/PASS
gtkwave obj_dir/formal/loader_cover/trace0.vcd
```

## Negative tests

Each mutation is made in a temporary RTL copy. A six-step bounded search must find a counterexample to an assertion tied to that fault. The live write can violate either RAM stability at the watched address or fetch stability at a held PC. The runner checks the assertion location in the solver log. Compiler errors, unrelated failures, an unknown result or a missing waveform fail the test. Original RTL is never changed.

| Test directory | Injected bug | What to inspect in trace.vcd |
| --- | --- | --- |
| `bounds_oe_mutant` | Restore the old fault-only enable mask | `run`, `reset`, `pc`, `image_words`, `core_oe`, `gpio_oe` |
| `in_flag_mutant` | Preserve Z on IN | `instruction`, `gpio_in`, `z_flag` |
| `fifo4_mutant` | Invert bit 0 of a valid output | `in_data`, `out_data`, `out_valid`, `level` |
| `cpu_mutant` | Preload WAIT with N−2 | `instruction`, `pc`, `f_age`, `wait_counter` |
| `loader_mutant` | Allow RAM writes while running | `run`, `load_valid`, `load_ready`, `pc`, `instruction`, `f_addr`, `f_mem` |
| `ldi_sign_mutant` | Sign-extend the immediate | `s_word`, `s_result`, destination register |
| `add_width_mutant` | Discard bit 31 of ADD | `s_a`, `s_b`, `s_result`, destination register |
| `signed_shift_mutant` | Shift in the sign bit on RSHIFT | `s_a`, `s_word`, `s_result`, destination register |
| `cmp_write_mutant` | Write back a comparison | `s_write`, `s_a`, destination register |
| `alu_flag_mutant` | Test only bit zero for Z | `s_result`, `s_z`, `z_flag` |
| `out_mask_mutant` | Clear unselected OUT pins | `s_mask`, `s_out`, `gpio_out` |
| `dir_mask_mutant` | Drop existing enables on DIR OUT | `s_mask`, `s_oe`, `gpio_oe` |
| `bz_invert_mutant` | Reverse BZ polarity | `z_flag`, `s_pc`, `pc` |
| `halt_padding_mutant` | Require zero HALT padding | `s_word`, `s_halt`, `halted` |
| `reserved_sys_mutant` | Advance on unsupported SYS function 2 | `s_word`, `s_pc`, `pc` |

```bash
gtkwave obj_dir/formal/cpu_mutant/trace.vcd
```

A FAIL in a mutant directory is intentional only when the launcher reports DETECTED. A clean regression must end with `FORMAL_PASS 6 induction proofs, 71 cover goals, 15 mutations detected`. Generated results are summarized in `obj_dir/formal/all.json`.
