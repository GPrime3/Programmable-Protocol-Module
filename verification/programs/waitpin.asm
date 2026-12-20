; GPIO7 rises on cycle 4 and falls on cycle 8. GPIO0 stays low.
WAITPIN GPIO7, HIGH
WAITPIN GPIO7, LOW
WAITPIN GPIO0, LOW
HALT
