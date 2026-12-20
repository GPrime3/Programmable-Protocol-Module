// One-edge V1 contract. Decode the raw word independently of the DUT's
// opcode constants, decoded fields, ALU result and handshake outputs.
// In prove mode even the initial CPU state and instruction are arbitrary.
reg s_valid = 0;
wire [15:0] s_word = instruction;
wire [31:0] s_a = registers[s_word[11:10]];
wire [31:0] s_b = registers[s_word[9:8]];
wire [31:0] s_port = registers[s_word[10:9]];
wire [7:0] s_mask = s_word[8:1];
wire [7:0] s_inc = pc + 8'd1;
wire s_run = !reset && !halted;
wire s_pull = s_run && s_word[15:11] == 5'b10000;
wire s_push = s_run && s_word[15:11] == 5'b10001;

reg [7:0] s_pc, s_out, s_oe;
reg [11:0] s_count;
reg s_halt, s_z, s_write;
reg [1:0] s_dst;
reg [31:0] s_result;
integer s_pin;

// Default to preserving every field. Instructions have to opt in to each
// side effect. Reset and the four register comparisons are handled below.
always @* begin
    s_pc = pc;
    s_halt = halted;
    s_z = z_flag;
    s_count = wait_counter;
    s_out = gpio_out;
    s_oe = gpio_oe;
    s_write = 0;
    s_dst = s_word[11:10];
    s_result = 0;
    s_pin = 0;
    if (reset) begin
        s_pc = 0;
        s_halt = 0;
        s_z = 0;
        s_count = 0;
        s_out = 0;
        s_oe = 0;
    end else if (!halted) begin
        case (s_word[15:12])
            0: begin
                if (s_word[11:9] == 0) s_pc = s_inc;
                if (s_word[11:9] == 1) s_halt = 1;
            end
            1: begin
                s_pc = s_inc;
                s_write = 1;
                s_result = s_word[9:0];
            end
            2: if (s_word[7:4] <= 10) begin
                s_pc = s_inc;
                s_write = s_word[7:4] != 5;
                case (s_word[7:4])
                    0: s_result = s_a + s_b;
                    1: s_result = s_a - s_b;
                    2: s_result = s_a & s_b;
                    3: s_result = s_a | s_b;
                    4: s_result = s_a ^ s_b;
                    5: s_result = (s_a != s_b); // Only Z changes for CMP.
                    6: s_result = s_b;
                    7: s_result = s_a + 1;
                    8: s_result = s_a - 1;
                    9: s_result = s_a << s_word[3:0];
                   10: s_result = s_a >> s_word[3:0];
                endcase
                s_z = !s_result;
            end
            3, 4: begin
                s_pc = s_inc;
                if (s_word[15:11] == 5'b00110) begin
                    s_write = 1;
                    s_dst = s_word[10:9];
                    s_result = gpio_in & s_mask;
                    s_z = !s_result;
                end
                // Express the write contract per pin, including preservation
                // of the other latch and all unselected bits.
                for (s_pin=0; s_pin<8; s_pin=s_pin+1)
                    if (s_mask[s_pin]) begin
                        if (s_word[15:11] == 5'b00111)
                            s_out[s_pin] = s_port[s_pin];
                        if (s_word[15:12] == 4)
                            case (s_word[11:10])
                                0: s_out[s_pin] = 1;
                                1: s_out[s_pin] = 0;
                                2: s_out[s_pin] = !gpio_out[s_pin];
                                3: s_oe[s_pin] = s_word[9];
                            endcase
                    end
            end
            5: begin
                // Decide completion from the remaining duration. The separate
                // CPU proof checks total elapsed time with an up-counter.
                if (wait_counter == 0) s_count = s_word[11:0];
                if (s_count <= 1) s_pc = s_inc;
                if (s_count != 0) s_count = s_count - 1;
            end
            6: if (s_word[7:6] == 0 && gpio_in[s_word[11:9]] == s_word[8])
                s_pc = s_inc;
            7: if (s_word[11:10] != 3) begin
                s_pc = s_inc;
                if (s_word[11:10] == 0 || s_word[10] == z_flag)
                    s_pc = s_word[7:0];
            end
            8: begin
                if (s_pull && pull_valid) begin
                    s_pc = s_inc;
                    s_write = 1;
                    s_dst = s_word[10:9];
                    s_result = pull_data;
                end
                if (s_push && push_ready) s_pc = s_inc;
            end
            default: begin end // Reserved words hold the entire CPU state.
        endcase
    end
end

always @(posedge clk) begin
    s_valid <= 1;
    assert(pull_ready == s_pull);
    assert(push_valid == s_push);
    if (s_push) assert(push_data == s_port);
    if (s_valid) begin
        assert(pc == $past(s_pc));
        assert(halted == $past(s_halt));
        assert(z_flag == $past(s_z));
        assert(wait_counter == $past(s_count));
        assert(gpio_out == $past(s_out));
        assert(gpio_oe == $past(s_oe));
    end
end

for (genvar s_i=0; s_i<4; s_i=s_i+1) begin: isa_writeback
    wire [31:0] current = registers[s_i];
    wire [31:0] expected = reset ? 0 : (s_write && s_dst == s_i) ? s_result : current;
    always @(posedge clk)
        if (s_valid) assert(current == $past(expected));
end

`ifdef ISA_REACHABLE
// Only witnesses and negative tests require a reset-started trace and
// stable fetch while stalled. Neither assumption is in the safety proof.
wire s_alu = s_word[15:12] == 2;
wire s_partial = s_mask != 0 && s_mask != 8'hff;
wire s_distinct = s_word[7:0] != s_inc && s_word[7:0] != pc;
always @(posedge clk) begin
    if (!s_valid) assume(reset);
    if (s_valid && !$past(reset) && !reset && $stable(pc))
        assume($stable(instruction));

    // Observe the result one edge after a live issue. Reach every ALU
    // operation and make the two possible branch destinations distinguishable.
    if (s_valid && !reset && $past(s_run)) begin
        cover($past(s_word == 16'h01ff && pc == 255) && pc == 0);
        cover($past(s_word == 16'h0201) && halted);
        cover($past(s_word == 16'h1fff && z_flag) && registers[3] == 1023 && z_flag);

        cover($past(s_alu && s_word[7:4] == 0 && s_a != 0) && z_flag);
        cover($past(s_alu && s_word[7:4] == 1 && s_a < s_b) && !z_flag);
        cover($past(s_alu && s_word[7:4] == 2 && s_a != 0 && s_b != 0) && z_flag);
        cover($past(s_alu && s_word[7:4] == 3 && s_a != s_b) && !z_flag);
        cover($past(s_alu && s_word[7:4] == 4 && s_a != 0 && s_word[11:10] == s_word[9:8]) && z_flag);
        cover($past(s_alu && s_word[7:4] == 5 && s_a != 0 && !z_flag) && z_flag);
        cover($past(s_alu && s_word[7:4] == 5 && z_flag) && !z_flag);
        cover($past(s_alu && s_word[7:4] == 6 && s_a != s_b && s_b[31]) && !z_flag);
        cover($past(s_alu && s_word[7:4] == 7 && s_a == 32'hffffffff) && z_flag);
        cover($past(s_alu && s_word[7:4] == 8 && s_a == 0) && !z_flag);
        cover($past(s_alu && s_word[7:0] == 8'h9f && s_a != 0) && z_flag);
        cover($past(s_alu && s_word[7:0] == 8'haf && s_a[31]) && !z_flag);

        cover($past(s_word[15:11] == 6 && s_mask == 0 && gpio_in != 0 && !z_flag) && z_flag);
        cover($past(s_word[15:11] == 7 && s_partial && (gpio_out & ~s_mask) != 0) && !$stable(gpio_out));
        cover($past(s_word[15:11] == 7 && s_mask == 0 && gpio_out != s_port[7:0]) && $stable(gpio_out));
        cover($past(s_word[15:9] == 7'b0100001 && s_partial) && !$stable(gpio_out));
        cover($past(s_word[15:10] == 6'b010001 && s_partial) && !$stable(gpio_out));
        cover($past(s_word[15:10] == 6'b010010 && s_partial) && !$stable(gpio_out));
        cover($past(s_word[15:9] == 7'b0100111 && s_partial) && !$stable(gpio_oe));
        cover($past(s_word[15:9] == 7'b0100110 && s_partial) && !$stable(gpio_oe));

        cover($past(s_word == 16'h5002 && wait_counter == 1 && pc == 255) && pc == 0);
        cover($past(s_word == 16'h6f3f && gpio_in[7]) && !$stable(pc));
        cover($past(s_word[15:10] == 6'b011100 && s_distinct) && pc == $past(s_word[7:0]));
        cover($past(s_word[15:10] == 6'b011101 && s_distinct && z_flag) && pc == $past(s_word[7:0]));
        cover($past(s_word[15:10] == 6'b011101 && s_distinct && !z_flag) && pc == $past(s_inc));
        cover($past(s_word[15:10] == 6'b011110 && s_distinct && !z_flag) && pc == $past(s_word[7:0]));
        cover($past(s_word[15:10] == 6'b011110 && s_distinct && z_flag) && pc == $past(s_inc));
        cover($past(s_pull && pull_valid && s_word[8:0] != 0 && pull_data[31]) && !$stable(pc));
        cover($past(s_push && push_ready && s_word[8:0] != 0 && push_data[31]) && !$stable(pc));

        // A nonzero drive must survive even an unsupported instruction.
        if (gpio_oe != 0 && $stable(pc) && !halted) begin
            cover($past(s_word == 16'h0400));
            cover($past(s_word == 16'h20b0));
            cover($past(s_word == 16'h6140 && gpio_in[0]));
            cover($past(s_word == 16'h7c00));
            cover($past(s_word == 16'h9000));
        end
    end
end
`endif
