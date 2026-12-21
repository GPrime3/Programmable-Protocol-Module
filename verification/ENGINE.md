# Host-programmable protocol engine

Run from the existing repository root in WSL. The default flow needs the same Python, GNU Make, C++ compiler and Verilator used for the standalone CPU regression.

```bash
make -f verification/rtl.mk full-check
make -f verification/rtl.mk engine-wave DEMO=swap
gtkwave obj_dir/engine_4/swap.vcd
```

The default run checks 23 directed CPU tests, eight seeded programs and fourteen integration tests. The final line for seed 314159 and FIFO depth four is `PASS: 14 engine tests, 140632 clock edges checked`. The host suite includes reset and image transfer edges. If the old assembler reports a missing I/O dispatcher, the existing image builder uses its I/O encoder directly.

## Demo

Use `DEMO=swap` to see the same RTL instance execute I²C twice, then UART, with no global reset between them. The first raw byte gets an ACK following a five-cycle stretch. The second gets a NACK. After both replies have left RX, the testbench stops execution, writes UART firmware through the programming port, then sends 0x53. The UART demo consumes 0x100 as an end marker. The marker is a firmware convention.

| Host stream | Observed words |
| --- | --- |
| TX | 0xA5, 0xA5, 0x53, 0x100 |
| RX | 0x00, 0x02 |

In GTKWave select `tb_protocol_engine` and add `run`, `load_valid`, `load_last`, `image_valid`, `image_words`, `pc`, `halted`, `gpio_in`, `gpio_oe`, `gpio_out`, `tx_data`, `tx_ready`, `tx_valid`, `rx_data`, `rx_ready` and `rx_valid`. Transfers happen at rising edges with both ready and valid high. The I²C example covers one byte per transaction. It does not implement a complete addressing or multi-byte stack.

For the shorter SPI recording use `make -f verification/rtl.mk engine-wave DEMO=spi` and open `obj_dir/engine_4/spi.vcd`. The test fixture connects MISO to inverted MOSI. It checks the transmitted bytes and actual RX words independently. Eight frames use GPIO0 SCLK, GPIO1 active-low chip select, GPIO2 MISO and GPIO7 MOSI. Firmware waits for host data only between frames. RX backpressure can delay the next frame. Every SCLK period inside a frame stays at 20 core clocks.

## Interface

The synthesis top is `protocol_engine`. Compile `rtl/word_fifo.sv`, `rtl/protocol_cpu.sv` and `rtl/protocol_engine.sv`. Instruction storage is 256 × 16 with a combinational read, preserving single-cycle fetch. All ports share one clock. Inputs must already be synchronized. A board-specific wrapper must implement pad direction, reset conditioning and the link to an external host.

1. Pulse synchronous active-high `reset`. This invalidates the image, clears both FIFOs and resets execution.
2. Keep `run=0`. Present one 16-bit instruction per accepted `load_valid && load_ready` handshake, starting at address zero. Mark the final word with `load_last=1`. Hold pending data and last stable until acceptance.
3. Check `image_valid` and `image_words`. Raise `run` to start. An incomplete image cannot execute. While running the loader is locked.
4. Enqueue a 32-bit word with `tx_valid && tx_ready`. Consume a 32-bit result with `rx_valid && rx_ready`. The levels count stored words. There is no empty FIFO bypass. A full queue can replace its head in the same cycle the head is removed.
5. Keep `run` high to drain any final RX words after HALT. TX acceptance closes on the HALT instruction. A rising edge with `run=0` clears the CPU and both queues, discarding pending data and retaining the program.
6. Raise `run` to restart the same image or send a replacement while stopped. The first accepted word of a replacement invalidates the previous image. Reset to abandon a partial load.

If word 256 arrives without `load_last`, `fault` stays high until reset. A PC outside the committed image releases GPIO output enables, raises fault and substitutes HALT. Stop execution to recover. The pins stay released even if stop or reset deasserts `fault` before the synchronous clear. The eight-bit PC wraps at address 255. Unsupported instructions hold the CPU state, including output enables, until the host stops or resets the engine.

| HOST instruction | Direction | Behavior |
| --- | --- | --- |
| PULL Rd | Host TX into CPU | Pop into Rd. Stall on empty. |
| PUSH Rs | CPU into host RX | Enqueue Rs. Stall on full. |

Both use opcode 8, direction in bit 11, the register in bits 10 through 9, and nine zero low bits. Neither changes Z. The core now exposes six additional ports. Standalone benches should tie `pull_valid`, `pull_data` and `push_ready` low and connect unused wires to `pull_ready`, `push_valid` and `push_data`. The packaged regression and UVM benches include those connections.

## Verification and synthesis

| Make target | Purpose |
| --- | --- |
| `check` | Original CPU regression and seeded ALU programs |
| `engine` | Fourteen host tests with the selected DEPTH and SEED |
| `full-check` | Both suites and lint |
| `engine-matrix` | Repeat all host tests with FIFO depths 1, 3 and 4 |
| `engine-wave DEMO=echo` | Trace the 256-word randomized backpressure test |
| `engine-wave DEMO=recovery` | Inspect GPIO release before and after a stop or reset edge during a bounds fault |
| `engine-wave DEMO=decode` | Trace NOP and HALT padding variants with pending TX traffic |
| `engine-synth` | Optional generic Yosys synthesis and structural check |
| `engine-xc7` | Optional Xilinx 7-series fabric estimate without board I/O |

The engine harness drives only external ports. The Python model reuses `cpu.py` for existing operations and adds independent loader, queue and HOST behavior. The SystemVerilog bench observes internal state for checking. Each trace compares pre-edge handshakes and sampled GPIO, then post-edge registers, Z, PC, wait count, both levels, instruction, outputs and status. Assertions cover TX and RX stability, blocked and committed HOST instructions, write protection and pending PUSH data. The optional [system-level UVM suite](uvm/ENGINE_UVM.md) adds constrained traffic and independent pin checks. Its targets run separately from this Python regression and the ALU UVM tests.

The default seed returned all 256 echo words in order, with both empty PULL and full PUSH stalls. Loader tests cover a partial image, a pending write held across stop until acceptance, a shorter replacement, out-of-bounds fetch, address 255, five blocked cycles after overflow and reset on the prospective 256th beat. Other tests cover all four registers, queue flush, counter backpressure, SPI, UART and I²C-to-UART replacement.

Yosys 0.72 with the default four-word FIFOs reported no structural problems. The fabric-only XC7 estimate was 665 logic cells, 195 FDRE, 24 RAM64M and 12 RAM32M. The two memory primitive counts are separate from the logic cell estimate. These results do not establish achievable frequency or physical board operation. To use the tested WebAssembly build, pass `YOSYS=yowasp-yosys` to either synthesis target. The output logs are in `obj_dir`.

## Release checks

- `make engine-wave DEMO=uart_rx` loads `host_uart_rx.asm` for a single 8N1 frame on GPIO0. Read two 32-bit RX words in order, the zero-extended byte and the stop sample (1 valid, 0 framing error). Drain before stopping. Restart for another frame. This example does not buffer continuous traffic. The Python-driven RTL tests cover reception at depths 1, 3 and 4. Engine UVM covers transmit.
- `make engine-wave DEMO=i2c_late` stretches the ACK, NACK and STOP clock releases by 17, 31 and 1024 clocks respectively. The Python replay schedules target inputs using predicted OE. The SV fixture combines these inputs with actual DUT drive. Independent UVM pin feedback covers stretching during data only.
- `make engine-wave DEMO=wait_recovery` checks stop and reset during both WAIT 4095 and a blocked WAITPIN. The initialized TX and RX queues must flush. Stop retains the image and reset requires a reload.

The original examples in `firmware/` exercise the Python simulator. Use `verification/programs/` for cycle-checked RTL tests and host examples. Their timing and host conventions can differ.
