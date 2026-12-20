// Same clock as the FIFO. Force one synchronously sampled reset at power-up.
// Thereafter even hostile or changing data is allowed on unaccepted cycles.
reg f_valid = 0;
wire f_add = in_valid && in_ready;
wire f_remove = out_valid && out_ready;
wire f_full = level == DEPTH;
wire f_empty = level == 0;

// A shift queue is independent of the DUT ring pointers. At the active edge
// the old head leaves first. A simultaneous write takes the newly freed slot.
reg [31:0] f_queue [0:DEPTH-1];
integer f_i;
always @(posedge clk) begin
    f_valid <= 1;
    if (!f_valid) assume(reset);
    if (!reset) begin
        for (f_i=0; f_i<DEPTH-1; f_i=f_i+1)
            if (f_remove) f_queue[f_i] <= f_queue[f_i+1];
        if (f_add) f_queue[level - f_remove] <= in_data;
    end

    if (f_valid) begin
        assert(level <= DEPTH);
        assert(head < DEPTH && tail < DEPTH);
        assert(tail == (int'(head) + int'(level)) % DEPTH);
        assert(out_valid == (!reset && !f_empty));
        assert(in_ready == (!reset && (!f_full || out_ready)));
        if (f_empty) assert(!f_remove);
        if (f_full && !f_remove) assert(!f_add);
        if (out_valid) assert(out_data == f_queue[0]);
        if ($past(reset)) begin
            assert(level == 0 && head == 0 && tail == 0);
        end else begin
            case ($past({f_add, f_remove}))
                2'b10: assert(level == $past(level) + 1);
                2'b01: assert(level + 1 == $past(level));
                default: assert(level == $past(level));
            endcase
            if ($past(out_valid && !out_ready) && !reset)
                assert(out_valid && $stable(out_data));
        end
        cover(!reset && f_full && f_add && f_remove);
        cover(!reset && f_empty && in_valid && out_ready && !out_valid);
        cover(!reset && $past(!reset && f_full && !out_ready) && f_remove);
        cover(!reset && $past(f_valid && reset && f_full) && f_empty);
    end
end

// Strengthening invariant for induction. All live words must agree, including
// those behind the head and those straddling the end of a non-power-of-two RAM.
for (genvar f_slot=0; f_slot<DEPTH; f_slot=f_slot+1) begin: f_mapping
    wire [PTR_BITS-1:0] f_index = (int'(head) + f_slot) % DEPTH;
    always @(posedge clk)
        if (f_valid && level > f_slot)
            assert(storage[f_index] == f_queue[f_slot]);
end
