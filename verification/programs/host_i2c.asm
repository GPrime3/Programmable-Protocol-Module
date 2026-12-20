; GPIO0=SCL, GPIO1=SDA. Both output latches stay low. OE controls release.
; 100 MHz simulation clock, 500 clocks per half-period before stretching.
; PULL one byte, MSB first. PUSH the masked ACK (0) or NACK (2) after STOP.
CLR 0x03
DIR 0x03, IN
PULL R0
WAIT 500
DIR 0x02, OUT
WAIT 499
DIR 0x01, OUT
NOP
LDI R1, 8
LDI R3, 0x80
bit_loop:
MOV R2, R0
AND R2, R3
BZ send_zero
DIR 0x02, IN
JMP bit_ready
send_zero:
DIR 0x02, OUT
NOP
bit_ready:
WAIT 491
DIR 0x01, IN
WAITPIN GPIO0, HIGH
WAIT 498
DIR 0x01, OUT
LSHIFT R0, 1
DEC R1
BNZ bit_loop
; Give ownership of SDA to the target during the ninth clock.
DIR 0x02, IN
WAIT 495
DIR 0x01, IN
WAITPIN GPIO0, HIGH
WAIT 249
IN R2, 0x02
WAIT 248
DIR 0x01, OUT
; STOP
DIR 0x02, OUT
WAIT 498
DIR 0x01, IN
WAITPIN GPIO0, HIGH
WAIT 498
DIR 0x02, IN
WAIT 500
PUSH R2
HALT
