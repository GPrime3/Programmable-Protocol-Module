# V1 verification results

The release runner tests a local clone of a committed Git revision. These are reference results for the V1 implementation with seed 314159 for the Python suites and seeds 314159, 42 and 271828 for engine UVM. Different suites replay some of the same firmware, so their cycle totals should not be added.

## What detects a wrong result?

| Check | Reference result | What would fail |
| --- | --- | --- |
| [Core regression](../verification/run_regression.py) | 23 tests, 56,818 execution cycles | A mismatch in PC, registers, Z, GPIO, HALT or wait state on any edge |
| [Seeded ALU](../verification/random_alu.py) | 8 programs, 2,048 cycles, 1,469 ALU operations | Missing one of 248 operand bins or 22 operation/zero outcomes, or a model mismatch |
| [Engine regression](../verification/test_engine.py) | 14 tests per depth, 141,286 / 140,801 / 140,632 edges at depths 1 / 3 / 4 | Incorrect loading, PC bounds, FIFO order, stalled transfers, protocol timing or recovery |
| [Engine UVM](../verification/uvm/ENGINE_UVM.md) | 42 randomized plans and 18 directed interruptions over 3 seeds | A port prediction mismatch, malformed frame, missing cross bin or incomplete restart |
| [Formal](../verification/formal/README.md) | 6 induction proofs, 71 reached cover goals | A safety counterexample, inconclusive proof or unreachable required witness |
| [RTL coverage](../verification/coverage/README.md) | 51 runs, 527,050 sampled edges | Missing workload, changed counter inventory or uncovered instrumented point |
| [Synthesis](../verification/engine_xc7.ys) | Generic and XC7 structural checks passed | Yosys structural error or missing XC7 estimate |

The Python tests compare model and RTL state every clock. For I²C replay the Python model predicts when the external target should act. The RTL fixture resolves the line levels against DUT drive. The UVM target also responds to observed DUT pins, and its scoreboard reconstructs program memory from accepted loader words. These checks give complementary views of one execution.

## A failure worth reproducing

Run `make engine-wave DEMO=recovery`. Firmware drives GPIO, then fetches outside a short image. A stop or reset can clear the external fault indication before the synchronous clear reaches the CPU. If output enables depend only on that indication, a pin can briefly drive again. The engine masks the enables using the loader error and address range directly. The test checks release across the control transition. The formal `bounds_oe` mutation restores the faulty expression and must yield a counterexample.

| Negative suite | Required detections |
| --- | --- |
| `make faults` | 4 CPU faults covering compare writeback, shift signedness, wait length and premature pin-wait completion |
| `bash verification/uvm/run_isolated.sh uvm-engine-faults` | 3 one-clock timing errors, 3 recovery errors and 1 false GPIO coverage case |
| `make formal` | 15 targeted FIFO, loader and CPU mutations |

Each negative test requires the expected diagnostic. A failed compile is not a successful detection. The counts measure these selected faults only.

## Scope of the measurements

The depth-four coverage run uses Verilator 5.054 and counts the union of hits across the integrated RTL hierarchy. The distribution is 53 line points, 56 branch outcomes, 96 expression points, 2,096 non-RAM toggle directions and 8,192 instruction RAM toggle directions. All 10,493 were hit. Initialization contributes. This metric does not establish complete functional coverage, MC/DC, or correctness for arbitrary firmware.

Formal checks cover FIFO depths 1, 3 and 4, CPU control and timing, symbolic ISA transitions and the depth-four integrated loader. Safety proofs allow a pin wait to last forever if the peer never responds. See the [assumptions and exclusions](../verification/formal/README.md).

Yosys 0.72 estimated 665 XC7 logic cells, 195 FDRE, 24 RAM64M and 12 RAM32M for the fabric-only top. The primitive counts are separate measures. There are no physical timing, power or board measurements. Inputs must already be synchronized. Pad controls, pull-ups and a physical host link belong in a platform wrapper.

## Reproduce the qualification

Run `python3 verification/release.py` from a clean, committed checkout in Linux or WSL. See [setup and prerequisites](../verification/QUICKSTART.md). The first installation needs network access. For a memory-constrained machine use `UVM_JOBS=1 python3 verification/release.py` and leave RELEASE_JOBS at its default of one.

A successful run prints `RELEASE_PASS` followed by the tested SHA. The ZIP under `obj_dir/release/` contains a manifest with the commit, Git tree and SHA-256 checksums. Keep the original archive private because compiler logs can include machine paths. Use the manifest to identify the exact tested revision when reviewing a result.
