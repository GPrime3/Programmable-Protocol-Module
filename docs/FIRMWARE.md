# Writing firmware for the V1 engine

## Start with a measured waveform

The [square-wave program](../verification/programs/square.asm) produces four complete periods followed by a final high pulse. Run it through the assembler and the standalone RTL bench.

```bash
python3 assembler.py verification/programs/square.asm
make wave CASE=square
gtkwave obj_dir/core_regression/square.vcd
```

The assembler writes a sibling `.hex` file with one 16-bit instruction per line. The regression assembles its own image. The waveform test checks transitions on cycles 3, 9, 15 and every six clocks through cycle 57.

```asm
DIR 0x01, OUT
LDI R1, 5
again:
SET 0x01
WAIT 5
CLR 0x01
WAIT 3
DEC R1
BNZ again
HALT
```

From SET to CLR there are five wait cycles and the CLR edge. From CLR to the next SET there are three wait cycles, DEC, BNZ and the SET edge. That yields six clocks per half-period, or about 8.33 MHz at 100 MHz. Using WAIT 5 on both paths would leave the pin low for two extra clocks.

For your own terminating program, use `make program FILE=path/to/example.asm`. This bench holds external inputs low, disables HOST traffic and limits execution to 20,000 cycles. For programs that need a live peer or host queues, add a case to the [engine bench](../verification/test_engine.py).

## Host examples

The table assumes a 100 MHz clock. Rates follow directly from the loop timing. They are specific to these programs.

| Image | Words | GPIO assignment | Timing | Host contract |
| --- | ---: | --- | --- | --- |
| [SPI mode 0](../verification/programs/host_spi.asm) | 26 | 0 SCLK, 1 active-low CS, 2 MISO, 7 MOSI | 20 clocks/bit, 5 MHz | Send one byte per word, receive one byte per frame. End with 0x100. |
| [UART TX](../verification/programs/host_uart.asm) | 18 | 0 TX | 868 clocks/bit, about 115,207 baud | Send bytes then 0x100. No reply. |
| [UART RX](../verification/programs/host_uart_rx.asm) | 14 | 0 RX | 8N1, same bit period | One frame per run. Read byte then raw stop sample. Zero indicates a framing error. |
| [I²C byte](../verification/programs/host_i2c.asm) | 42 | 0 SCL, 1 SDA | 500 clocks/half-period, 100 kHz before stretching | Send one byte. Read masked SDA, 0 for ACK or 2 for NACK. |
| [Echo](../verification/programs/host_echo.asm) | 3 | None | Host paced | Return each 32-bit word. Lower run to stop. |

The 0x100 sentinel belongs to the SPI and UART TX examples. The complete 32-bit host word is compared. Use zero-extended data bytes. The UART RX sample starts 1.5 bit periods after the observed low start and repeats every 868 cycles. It does not oversample or queue consecutive frames. With FIFO depth one, the host must consume the byte to make room for the stop sample before HALT.

## Timing and pin ownership

1. Preload output latches before enabling drive. DIR uses a mask, so `DIR 0x03, IN` releases GPIO0 and GPIO1 together.
2. For open-drain signals keep the latch at zero. Select OUT to pull low and IN to release. The external pull-up and other devices determine the sampled level. Wait for physical SCL high before counting the high interval.
3. Balance branch paths. The I²C bit loop adds a NOP on the zero path to match the jump on the one path. Place potentially blocking host transfers outside timed frames.
4. A masked IN updates Z and keeps selected bits in their original positions. Reading SDA with mask 0x02 returns 0 or 2. CMP updates Z without writing a register.
5. HALT freezes execution and preserves pin settings. Drain RX while run is high. A clock with run low clears execution and both FIFOs and retains the image. Reset also invalidates the image.

WAIT 0 and WAIT 1 each consume one edge. WAITPIN tests a level. There is no implicit timeout. Unsupported instructions hold state, including output enables. The host can stop execution to recover. See the [ISA](ISA_v0.1.md) and [loader contract](../verification/ENGINE.md).
