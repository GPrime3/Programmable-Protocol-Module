; Four complete periods of a 50% duty cycle train (6 high, 6 low).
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
