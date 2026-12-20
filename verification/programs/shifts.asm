; Logical shift of 0xffffffff and left shift past bit 31.
DEC R0
RSHIFT R0, 15
LDI R1, 2
LSHIFT R1, 15
LSHIFT R1, 15
MOV R2, R1
RSHIFT R2, 1
RSHIFT R2, 0
LSHIFT R1, 0
LSHIFT R1, 1
HALT
