# Programmable Protocol Emulator v1.0.0

This first digital release implements a host-programmable, 16-bit processor with eight GPIO channels. The host can replace the 256-word program while stopped. Run `make engine-wave DEMO=swap` to watch one engine switch from I²C to UART without a global reset.

## Included

- Synthesizable SystemVerilog CPU, instruction loader and configurable TX/RX FIFOs.
- Python assembler, cycle-level reference models and firmware for SPI mode 0, UART 8N1 transmit and receive, and single-byte I²C with ACK, NACK and clock stretching.
- Differential simulation, UVM protocol monitors, formal safety checks, mutation tests and a reproducible coverage report.
- Clean-clone qualification through `python3 verification/release.py`. Read [verification results](VERIFICATION.md) for scope and measurements.

## Limits

The examples implement specific transfers. UART RX takes one frame per run. I²C addressing, arbitration and multi-byte transactions are outside the example. Protocol timing assumes a 100 MHz simulation clock. FPGA operation, physical timing and ASIC fabrication remain unverified. License selection is pending.
