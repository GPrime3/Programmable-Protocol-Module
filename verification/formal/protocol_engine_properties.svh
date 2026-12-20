// Full engine with the actual RAM, CPU and two depth-four FIFOs. The watched
// address is arbitrary and fixed, so the memory check applies to every slot.
reg f_valid = 0;
(* anyconst *) reg [7:0] f_addr;
wire [15:0] f_mem = imem[f_addr];
wire f_load = !reset && !run && !load_error && load_valid;
wire [8:0] f_position = image_valid ? 9'd0 : image_words;
wire f_write_here = f_load && f_position == {1'b0,f_addr};
wire f_running = run && !reset && image_valid;
wire f_bad_pc = {1'b0,pc} >= image_words;
wire f_overflow = f_load && !load_last && f_position == 9'd255;
wire f_blocked_push = push_valid && !push_ready;
wire f_blocked_pull = pull_ready && !pull_valid;


always @(posedge clk) begin
    f_valid <= 1;
    if (!f_valid) assume(reset);
    if (f_valid) begin
        assert(image_words <= 9'd256);
        assert(!image_valid || image_words > 0);
        assert(load_error == (!image_valid && image_words==9'd256));
        assert(load_ready == (!run && !reset && !load_error));
        assert(load_fire == f_load);
        if (run) assert(!load_ready && !load_fire);
        if (f_load) assert({1'b0, write_addr} == f_position);
        if ($past(f_write_here)) assert(f_mem == $past(load_data));
        else assert($stable(f_mem));
        if ($past(reset)) begin
            assert(!image_valid && image_words==0 && !load_error);
        end else begin
            assert(load_error == $past(load_error || f_overflow));
            if ($past(f_load)) begin
                assert(image_valid == $past(load_last));
                assert(image_words == $past(f_position)+9'd1);
            end else assert($stable({image_valid,image_words}));
        end

        assert(core_reset == !f_running);
        assert(fault == (load_error || (f_running && f_bad_pc)));
        if (fault) assert(gpio_oe==0 && !tx_ready);
        // A stop/reset request can clear fault before the CPU samples reset.
        // A stale output enable must stay masked even on that recovery edge.
        if (f_bad_pc) assert(gpio_oe==0);
        if (!f_running) assert(!tx_ready && !rx_valid);
        if ($past(!f_running))
            assert({pc,halted,tx_level,rx_level,gpio_oe,gpio_out} == 0);
        if (f_running && f_bad_pc) assert(instruction==16'h0200);
        if ($past(f_running && f_bad_pc)) assert(halted && $stable(pc));
        if (f_running && $past(f_running) && $stable(pc))
            assert($stable(instruction));

        // Check backpressure at the CPU/FIFO boundary and host RX pins.
        if (f_running && $past(f_running && (f_blocked_push || f_blocked_pull)))
            assert($stable({pc,instruction,gpio_out,gpio_oe}));
        if (f_running && $past(f_running && f_blocked_push))
            assert(push_valid && $stable(push_data));
        if (f_running && $past(f_running && rx_valid && !rx_ready))
            assert(rx_valid && $stable(rx_data));
        if (f_running && (halted || instruction[15:9]==7'd1)) assert(!tx_ready);

        cover(run && !reset && !image_valid && image_words==1 && !load_error);
        cover(f_running && load_valid && !load_ready && !f_bad_pc);
        cover(f_running && f_bad_pc && halted && fault);
        cover(image_valid && f_bad_pc && core_oe!=0 && !run && !reset);
        cover(image_valid && f_bad_pc && core_oe!=0 && run && reset);
        cover(image_valid && image_words==1 && $past(f_load && image_valid && image_words>1));
        cover(f_running && f_blocked_pull && tx_valid && tx_ready);
        cover(f_running && f_blocked_push && rx_level==4);
        cover(f_running && halted && rx_valid && rx_ready);
        cover(f_running && !halted && pc==0 && $past(!run && image_valid && !reset));
    end
end
