; Read the same register on both ports. Each doubling uses the old value.
LDI R3, 7
ADD R3, R3
ADD R3, R3
ADD R0, R3
HALT
