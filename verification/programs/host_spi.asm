; Mode 0. GPIO0 clock, GPIO1 active-low CS, GPIO7 MOSI, GPIO2 MISO.
; Host sends bytes as 32-bit words. 0x100 ends the stream between frames.
; Host backpressure can only pause the engine while CS is inactive.
SET 0x02
DIR 0x83, OUT
next_byte:
PULL R0
LDI R1, 0x100
CMP R0, R1
BZ done
LDI R1, 8
LDI R3, 0
CLR 0x02
spi_bit:
OUT R0, 0x80
WAIT 5
SET 0x01
IN R2, 0x04
RSHIFT R2, 2
LSHIFT R3, 1
OR R3, R2
WAIT 5
CLR 0x01
LSHIFT R0, 1
DEC R1
BNZ spi_bit
WAIT 6
SET 0x02
PUSH R3
JMP next_byte
done:
HALT
