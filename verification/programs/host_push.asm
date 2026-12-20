; Produce a continuous counter stream. Hold the PUSH when host RX is full.
again:
PUSH R1
INC R1
JMP again
