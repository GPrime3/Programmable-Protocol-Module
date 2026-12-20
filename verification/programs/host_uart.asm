; GPIO0 TX, 8N1, 868 cycles per bit. Host sends data bytes followed by 0x100.
SET 0x01
DIR 0x01, OUT
next_frame:
PULL R0
LDI R1, 0x100
CMP R0, R1
BZ done
LDI R1, 8
CLR 0x01
WAIT 867
tx_bit:
OUT R0, 0x01
RSHIFT R0, 1
DEC R1
WAIT 864
BNZ tx_bit
SET 0x01
WAIT 867
JMP next_frame
done:
HALT
