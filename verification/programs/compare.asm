; CMP must preserve both source registers.
LDI R0, 7
LDI R1, 7
CMP R0, R1
BZ equal
LDI R2, 99
equal:
BNZ wrong
INC R1
CMP R0, R1
BZ wrong
BNZ unequal
wrong:
LDI R3, 99
unequal:
JMP done
LDI R2, 99
done:
HALT
