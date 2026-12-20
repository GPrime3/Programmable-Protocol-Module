; Input stimulus is 0xA5. Check that OUT leaves the upper nibble alone.
DIR 0xFF, OUT
SET 0xF0
LDI R2, 0x3C
OUT R2, 0x0F
CLR 0x30
TOGGLE 0x81
DIR 0x0F, IN
IN R3, 0x0F
IN R0, 0x00
BZ zero_read
LDI R1, 99
zero_read:
IN R1, 0x80
BNZ high_read
LDI R1, 99
high_read:
HALT
