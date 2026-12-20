`ifdef VERIFY_ISA
    `include "protocol_isa_properties.svh"
`else
// Standalone CPU. The environment supplies a combinational read from program
// memory. A held address must return the same instruction until reset.
// Different addresses, pins and both HOST handshake partners remain symbolic.
reg f_valid = 0;
wire [127:0] f_regs = {registers[3], registers[2], registers[1], registers[0]};
wire [16:0] f_ioz = {gpio_oe, gpio_out, z_flag};
wire f_live = !reset && !halted;
wire f_halt = instruction[15:9] == 7'b0000001;
wire f_in = instruction[15:11] == 5'b00110;
wire [7:0] f_sample = gpio_in & instruction[8:1];
wire f_wait = instruction[15:12] == 4'h5;
wire f_pin = instruction[15:12] == 4'h6;
wire f_pin_ready = instruction[7:6] == 0 && gpio_in[instruction[11:9]] == instruction[8];
wire f_pull = instruction[15:11] == 5'b10000;
wire f_push = instruction[15:11] == 5'b10001;
wire f_accept = (f_pull && pull_valid) || (f_push && push_ready);
wire f_branch = instruction[15:12] == 4'h7;
wire f_take = instruction[11:10] == 0 ||
              (instruction[11:10] == 1 && z_flag) ||
              (instruction[11:10] == 2 && !z_flag);
wire [7:0] f_next = pc + 8'd1;

// Count UP in the specification and DOWN in the RTL. Age is the number of
// clocks already consumed by a WAIT. Issue is the first edge, even for WAIT 0.
reg [11:0] f_age;
wire [12:0] f_elapsed = {1'b0, f_age} + 13'd1;
wire f_done = f_elapsed >= {1'b0, instruction[11:0]};
always @(posedge clk) begin
    f_valid <= 1;
    if (!f_valid) assume(reset);
    if (f_valid && !$past(reset) && !reset && $stable(pc))
        assume($stable(instruction));
    if (!f_live || !f_wait || f_done) f_age <= 0;
    else f_age <= f_age + 1'b1;

    if (f_valid) begin
        assert(pull_ready == (f_live && f_pull));
        assert(push_valid == (f_live && f_push));
        if (push_valid) assert(push_data == registers[instruction[10:9]]);

        if (f_age == 0) assert(wait_counter == 0);
        if (f_age != 0 && !reset) begin
            assert(f_live && f_wait && f_age < instruction[11:0]);
            assert({1'b0,wait_counter} + {1'b0,f_age} == {1'b0,instruction[11:0]});
        end
        if ($past(reset)) begin
            assert({halted, pc, f_ioz, wait_counter, f_regs} == 0);
        end else if ($past(halted || f_halt)) begin
            assert(halted);
            assert($stable({pc, f_regs, f_ioz, wait_counter}));
        end else begin
            assert(!halted);
            if ($past(f_in)) begin
                assert(pc == $past(f_next));
                assert(z_flag == ($past(f_sample) == 0));
                assert($stable({gpio_out, gpio_oe, wait_counter}));
            end
            if ($past(f_wait)) begin
                assert(pc == ($past(f_done) ? $past(f_next) : $past(pc)));
                assert($stable({f_regs, f_ioz}));
            end
            if ($past(f_pin)) begin
                assert(pc == ($past(f_pin_ready) ? $past(f_next) : $past(pc)));
                assert($stable({f_regs, f_ioz, wait_counter}));
            end
            if ($past(f_pull || f_push)) begin
                assert(pc == ($past(f_accept) ? $past(f_next) : $past(pc)));
                assert($stable({f_ioz, wait_counter}));
                if ($past(f_push || !f_accept)) assert($stable(f_regs));
                if ($past(f_push && !push_ready) && !reset)
                    assert(push_valid && $stable(push_data));
            end
            if ($past(f_branch)) begin
                if ($past(f_take)) assert(pc == $past(instruction[7:0]));
                else if ($past(instruction[11:10]) != 3) assert(pc == $past(f_next));
                else assert($stable(pc));
                assert($stable({f_regs, f_ioz}));
            end
            if ($past(instruction[15:12]==4'h2 && instruction[7:4]==4'h5)) begin
                assert($stable(f_regs));
                assert(z_flag == $past(registers[instruction[11:10]] == registers[instruction[9:8]]));
            end
        end

        cover(!reset && halted && $past(halted && !reset));
        cover(f_live && $past(f_live && f_in && !z_flag && gpio_in!=0) && z_flag);
        cover(f_live && $past(f_live && f_in && z_flag) && !z_flag);
        cover(!reset && $past(f_live && f_wait && instruction[11:0]==0) && pc==$past(f_next));
        cover(!reset && $past(f_live && f_wait && instruction[11:0]==1) && pc==$past(f_next));
        cover(!reset && $past(f_live && f_wait && f_age==2 && f_done) && pc==$past(f_next));
        cover(!reset && f_age==1 && wait_counter==4094);
        cover(f_live && f_pin_ready && $past(f_live && f_pin && !f_pin_ready));
        cover(f_live && pull_valid && $past(f_live && f_pull && !pull_valid));
        cover(f_live && push_ready && $past(f_live && f_push && !push_ready));
        cover(!reset && $past(f_live && f_branch && f_take) && pc==255);
        cover(!reset && $past(f_live && f_push && push_ready && pc==255) && pc==0);
    end
end

for (genvar f_r=0; f_r<4; f_r=f_r+1) begin: f_input_registers
    wire [31:0] f_value = registers[f_r];
    always @(posedge clk)
        if (f_valid && $past(f_live && (f_in || (f_pull && pull_valid)))) begin
            if ($past(instruction[10:9]) == f_r)
                assert(f_value == $past(f_in ? {24'd0, f_sample} : pull_data));
            else assert($stable(f_value));
        end
end
`endif
