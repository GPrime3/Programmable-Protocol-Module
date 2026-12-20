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
| `bash verification/formal/run.sh loader` | Integrated engine proof and cover |
| `make -f verification/rtl.mk formal-prove` | All five safety tasks |
| `make -f verification/rtl.mk formal-cover` | All five sets of example traces |
| `make -f verification/rtl.mk formal-faults` | Three baseline proofs followed by five negative tests |

## What is proved

All five proof tasks require the base case and temporal induction to succeed. The configured induction depth is three. Successful induction establishes the listed invariants for arbitrary execution lengths under the stated assumptions. A bounded check, an induction result of UNKNOWN or a timeout cannot satisfy the runner.

- **FIFO** at depths 1, 3 and 4. Check occupancy, reset, ready/valid, no underflow or overflow, same-cycle replacement in a full queue and stability while backpressured. A shift queue stores accepted 32-bit words independently of the ring pointers. A mapping assertion compares every occupied slot, including across wraparound. Simultaneous transfer removes the old head first. Reset discards outstanding data.
- **CPU**. Check reset, HALT entry and state retention, branch destinations, CMP flag and register preservation, masked IN destination and flag effects, WAIT, level-sensitive WAITPIN, HOST PULL/PUSH handshakes and register effects. The WAIT specification counts elapsed cycles upwards. The implementation counts remaining cycles downwards. The invariant relates both quantities for every 12-bit count, including 4095. With no intervening reset, WAIT N consumes max(1,N) rising edges.
- **Integrated loader**. Use the full engine with two depth-four FIFOs and 256 × 16 instruction RAM. Check the load lock during run, write contents and address, descriptor updates, retention, length limit, sticky overflow until reset, incomplete image lockout, fetch fault, GPIO release through stop and reset, inactive flush and blocked host transfers. One arbitrary fixed address checks memory stability and permitted writes for any of the 256 locations.

Inside the integrated proof, each FIFO also asserts that its pointers and occupancy agree. During development the induction step considered an unreachable starting state with seven entries in a four-word RX FIFO. Adding these **assertions** makes the solver prove the missing invariant. The FIFO count is never constrained by an assumption.

## Environment and scope

- A single cycle is one rising edge. The first edge samples synchronous reset. Later resets, control inputs, payloads, GPIO samples and backpressure are symbolic. RAM and unused FIFO cells need no initial value.
- While running the standalone CPU, the environment must supply the same instruction on consecutive non-reset cycles when PC is unchanged. The full engine checks this fetch behavior against its real instruction RAM. Neither the engine proof nor the standalone FIFO assumes a particular firmware program or data stream.
- No fairness assumption forces a pin level, valid or ready to arrive. The safety obligations require correct stalling and correct release when the condition occurs. They do not promise that an external device will respond.
- This is a selected control and data-integrity proof set. It does not prove the entire ISA, arbitrary FIFO depths, physical timing, asynchronous inputs or protocol compliance. The existing protocol monitors and randomized tests cover complementary behaviors.
- Guarded includes add the properties only when their verification defines are set. Ordinary simulation and synthesis exclude all formal state. The default `full-check` target stays separate.

## Inspect witnesses

Cover mode has a 14-step search limit and uses the same reset and fetch contracts. It checks that example states can actually be reached. Its traces do not by themselves prove any safety property. For the integrated cover search, SMTBMC maps memories to registers to accelerate witness generation. The original RAM is still present in the design.

| Block | Goals | Examples |
| --- | ---: | --- |
| FIFO | 4 per depth × 3 | Full replacement, empty no-bypass, release after backpressure, reset from full |
| CPU | 12 | Both IN flag transitions, HALT retention, delays 0/1/3, maximum-delay entry, pin and HOST releases, branch to 255 and PC wrap |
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

```bash
gtkwave obj_dir/formal/cpu_mutant/trace.vcd
```

A FAIL in a mutant directory is intentional only when the launcher reports DETECTED. A clean regression must end with `FORMAL_PASS 5 induction proofs, 34 cover goals, 5 mutations detected`. Generated results are summarized in `obj_dir/formal/all.json`.
