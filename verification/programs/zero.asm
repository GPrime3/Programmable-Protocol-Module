; Z must be set on zero, preserved by LDI and NOP, then cleared.
ADD R2, R3
LDI R3, 1023
NOP
ADD R2, R3
HALT
