; GPIO0 RX. Sample data at 1.5 bit times and then one bit time apart.
LDI R2, 8
WAITPIN GPIO0, LOW
WAIT 1301
rx_bit:
IN R1, 0x01
LSHIFT R1, 7
RSHIFT R0, 1
OR R0, R1
DEC R2
WAIT 862
BNZ rx_bit
IN R3, 0x01
HALT
