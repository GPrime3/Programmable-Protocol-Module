; The last BNZ must fall through after DEC sets Z.
LDI R1, 8
again:
INC R0
DEC R1
BNZ again
HALT
