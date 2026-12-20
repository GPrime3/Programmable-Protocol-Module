; Four PULLs and PUSHes in reverse order. Host transfers must preserve Z=1.
CMP R0, R0
PULL R0
PULL R1
PULL R2
PULL R3
PUSH R3
PUSH R2
PUSH R1
PUSH R0
BZ done
LDI R0, 99
done:
HALT
