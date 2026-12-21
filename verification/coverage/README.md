# RTL coverage for the programmable engine

Run this from the repository root in WSL or Linux.

```bash
make -f verification/rtl.mk coverage
```

The target reuses the isolated Verilator 5.054 and UVM 1.2 environment from the engine tests. A fresh installation needs Python 3.11 or later with venv, pip, Linux wheels, a C++20 compiler, Make and an internet connection. The launcher also provides Z3 when needed. Build time is dominated by the UVM executable. On a memory-constrained machine try `UVM_JOBS=2 make -f verification/rtl.mk coverage`. The ordinary simulator installation stays unchanged.

## Reading the result

A successful run ends in `COVERAGE_PASS`. Open `obj_dir/rtl_coverage/report/rtl_coverage.html` in a browser. It works offline. Change the instance table between the two stages, select a suite to inspect individual runs, and expand the gap list for source locations. From WSL you can open the containing folder with the command below.

```bash
explorer.exe "$(wslpath -w "$PWD/obj_dir/rtl_coverage/report")"
```

The same directory holds `summary.json` and `points.csv`. Each CSV row records an instrumented point, summed hit count, first test to exercise it, and a hit bit for each suite. Filter on `hits=0` for remaining holes. Per-test transcripts and raw Verilator databases are under `obj_dir/rtl_coverage/engine` and `obj_dir/rtl_coverage/uvm`. Keep generated files out of Git.

## Scope

Both benches instantiate the same depth-four engine. The runner normalizes only the testbench prefix. The engine wrapper, CPU, TX FIFO and RX FIFO retain independent identities. A point counts when at least one checked run records a positive count. The total is a union across tests. It includes reset and initialization activity. Only the three files in `rtl/` contribute. Formal properties, simulator internals, UVM source, driver code and injected failures stay outside the denominator. No DUT points are waived.

| Workload | Runs | Check |
| --- | ---: | --- |
| Existing directed firmware | 23 | Load via the real host interface, compare the engine and CPU models per edge, check end states and serial pins |
| Randomized legal ALU programs | 8 | Use the existing seed 314159 generator and compare the full 256-word programs through the engine |
| Host integration | 11 | Replay the full depth-four host suite with seed 314159 |
| Engine UVM | 3 | Seeds 314159, 42 and 271828, each with 14 randomized plans and six directed recovery cases. Require both recovery masks, the observation marker and clean runtime reports |
| New directed tests | 3 | Check reserved instructions, individual GPIO pins and RAM replacement |

For the Python bench, the SystemVerilog monitor independently collects each accepted loader beat and compares every committed word against instruction RAM. This detects corruption even when the program never fetches the damaged address. It never writes the DUT. Checks also include the ordinary Python scoreboard and SystemVerilog assertions. The UVM bench keeps its independent port-level scoreboard and pin monitors.

## Reference run

The baseline is the first 45 runs. The final column includes three additional directed tests. The default configuration checked 448,257 observed clock edges over 48 runs, including loading and reset. This includes the three UVM seeds. Counts reflect instrumented points under the pinned compiler.

| Verilator metric | Baseline | Final | Total |
| --- | ---: | ---: | ---: |
| Line points | 53 | 53 | 53 |
| Branch outcomes | 56 | 56 | 56 |
| Expression points | 96 | 96 | 96 |
| Toggle directions outside instruction RAM | 2,073 | 2,096 | 2,096 |
| Instruction RAM toggle directions | 3,688 | 8,192 | 8,192 |

The GPIO recovery fix replaced two expression outcomes for `fault` with three for `load_error || !in_range`. That raises the inventory from 10,492 to 10,493 points. The UVM raw instruction tests now exercise the reserved decode paths before the three additional tests run.

A line point can span several source lines. The compiler assigns its own counters for branches and expressions. Expression hits do not establish MC/DC. The width limit is raised to 4,096 bits so the 256 × 16 instruction RAM is instrumented. Counting 0-to-1 and 1-to-0 separately gives 8,192 RAM points. Keep them separate when assessing control logic.

- `reserved_hold` issues 22 raw words representing the reserved primary opcodes, unsupported SYS and ALU functions, branch condition 3 and unsupported WAITPIN modes. It checks that state holds even as the input changes and that stopping and reloading recovers. This locks down the current RTL behavior. The standalone software simulator can still reject these words.
- `gpio_walk` reads one pin at a time, copies it into the output latch, drives and releases it, then checks a zero input and Z. It exercises all eight positions.
- `imem_replace` loads an address-dependent image, its complement and the original pattern with execution stopped. The test executes only a fourth image of NOPs through address wrap, then loads a single HALT.

## Regression policy

The collector reads the simulator's Coverage-3 files directly. It deletes the expected per-test database before launching each executable and processes only that invocation's output. It checks every run for a matching point inventory, rejects missing cases and malformed data, and fails on any remaining zero-hit point. If an RTL change alters the instrumented population, review the new inventory and adjust `TOTALS` in `report.py` only after confirming the scope and explaining the difference. A changed build should never silently shrink the denominator.

Coverage describes exercised code for this elaboration. Continue using the separate functional tests, the depth matrix and the formal proofs. Timing on hardware, asynchronous pad behavior and arbitrary firmware correctness remain outside this metric.
