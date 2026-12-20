// Strengthen integration induction with assertions about each ring. They
// must follow from the actual reset wiring and FIFO transitions.
reg f_ring_valid = 0;
always @(posedge clk) begin
    f_ring_valid <= 1;
    if (f_ring_valid) begin
        assert(level <= DEPTH);
        assert(head < DEPTH && tail < DEPTH);
        assert(tail == (int'(head) + int'(level)) % DEPTH);
    end
end
