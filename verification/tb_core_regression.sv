`timescale 1ns/1ps

// Drive the same combinational instruction port as tb_protocol_cpu.
// Cycle 1 is the first rising edge after reset. STATE is a post-edge record.
module tb_core_regression;
    logic clk;
    logic reset;
    logic [15:0] instruction;
    logic [7:0] gpio_in;
    logic [7:0] gpio_out, gpio_oe, pc;
    logic halted;
    logic [15:0] imem [0:255];
    logic probe_halt;
    string image, wave, inputs;
    int unsigned words, timeout_cycles, cycles;
    int fd, stimulus;
    logic [127:0] all_regs;
    assign all_regs = {dut.registers[3], dut.registers[2], dut.registers[1], dut.registers[0]};

    // The standalone CPU tests exercise non-HOST opcodes.
    logic unused_pull_ready, unused_push_valid;
    logic [31:0] unused_push_data;
    protocol_cpu dut (
        .pull_valid(1'b0), .pull_data(32'd0), .pull_ready(unused_pull_ready),
        .push_valid(unused_push_valid), .push_data(unused_push_data), .push_ready(1'b0),
        .clk(clk), .reset(reset), .instruction(instruction),
        .gpio_in(gpio_in), .gpio_out(gpio_out), .gpio_oe(gpio_oe),
        .pc(pc), .halted(halted)
    );

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    // Change the instruction during the HALT check to expose a missing halt gate.
    assign instruction = probe_halt ? 16'h13ff : imem[pc];

    // Clocked properties sample before the NBA updates. |=> checks on the next edge.
    a_reset: assert property (@(posedge clk) reset |=>
        (pc == 0 && !halted && gpio_out == 0 && gpio_oe == 0 &&
         !dut.z_flag && all_regs == '0 && dut.wait_counter == 0))
        else $fatal(1, "Reset state is incorrect");

    a_halt: assert property (@(posedge clk) disable iff (reset)
        halted |=> halted && $stable(pc) && $stable(gpio_out) && $stable(gpio_oe))
        else $fatal(1, "HALT failed to hold PC or GPIO");

    a_cmp_no_write: assert property (@(posedge clk) disable iff (reset)
        !halted && instruction[15:12] == 4'h2 && instruction[7:4] == 4'h5
        |=> $stable(all_regs))
        else $fatal(1, "CMP wrote a register");

    a_alu_progress: assert property (@(posedge clk) disable iff (reset)
        !halted && instruction[15:12] == 4'h2 && instruction[7:4] <= 4'ha
        |=> pc == ($past(pc) + 8'd1))
        else $fatal(1, "ALU failed to advance PC");

    a_waitpin_hold: assert property (@(posedge clk) disable iff (reset)
        !halted && instruction[15:12] == 4'h6 && instruction[7:6] == 2'd0 &&
        gpio_in[instruction[11:9]] != instruction[8]
        |=> $stable(pc) && $stable(all_regs) && $stable(dut.z_flag) &&
            $stable(gpio_oe) && $stable(gpio_out))
        else $fatal(1, "WAITPIN changed state during a stall");

    a_wait_ticks: assert property (@(posedge clk) disable iff (reset)
        !halted && dut.wait_counter > 12'd1
        |=> $stable(pc) && dut.wait_counter == ($past(dut.wait_counter) - 12'd1))
        else $fatal(1, "Incorrect WAIT countdown");

    a_branch_preserves: assert property (@(posedge clk) disable iff (reset)
        !halted && instruction[15:12] == 4'h7
        |=> $stable(all_regs) && $stable(dut.z_flag) && $stable(gpio_out) && $stable(gpio_oe))
        else $fatal(1, "Branch changed register, flag or GPIO state");

    // Closed-loop I2C target. The master owns both lines through GPIO OE.
    // Sample the bus on the falling edge so it is settled by the next CPU edge.
    logic target_ack, last_scl;
    int unsigned clocks, stretch_left;
    task automatic sample_i2c;
        logic scl, sda;
        if ((gpio_oe & gpio_out & 8'h03) != 0)
            $fatal(1, "I2C output driven high on cycle %0d", cycles);
        scl = !gpio_oe[0];
        if (scl && !last_scl && clocks == 2 && stretch_left != 0) begin
            scl = 0;
            stretch_left--;
        end
        if (last_scl && !scl) begin
            if (clocks == 8) target_ack = !$test$plusargs("nack");
            if (clocks == 9) target_ack = 0;
        end
        if (!last_scl && scl) clocks++;
        sda = !gpio_oe[1] && !target_ack;
        last_scl = scl;
        gpio_in = {6'd0, sda, scl};
    endtask

    initial begin : run
        logic [7:0] fetch_pc;
        logic [15:0] fetch_word;
        logic [165:0] halted_state;
        reset = 1'b1;
        probe_halt = 1'b0;
        gpio_in = '0;
        cycles = 0;

        if (!$value$plusargs("program=%s", image))
            $fatal(1, "Expected +program=path.hex");
        if (!$value$plusargs("words=%d", words) || words == 0 || words > 256)
            $fatal(1, "Expected +words=1..256");
        if (!$value$plusargs("limit=%d", timeout_cycles))
            timeout_cycles = 256;
        if ($value$plusargs("wave=%s", wave)) begin
            $dumpfile(wave);
            $dumpvars(0, tb_core_regression);
        end

        fd = $fopen(image, "r");
        if (fd == 0) $fatal(1, "Cannot open %s", image);
        $fclose(fd);
        for (int i = 0; i < 256; i++) imem[i] = 16'hffff;
        $readmemh(image, imem, 0, words - 1);

        target_ack = 0;
        last_scl = 1;
        clocks = 0;
        stretch_left = $test$plusargs("stretch") ? 5 : 0;
        stimulus = 0;
        if ($value$plusargs("inputs=%s", inputs)) begin
            stimulus = $fopen(inputs, "r");
            if (stimulus == 0) $fatal(1, "Cannot open %s", inputs);
        end
        repeat (2) @(posedge clk);
        @(negedge clk);
        if ({pc, halted, gpio_out, gpio_oe, dut.z_flag} !== '0)
            $fatal(1, "Reset failed");
        for (int i = 0; i < 4; i++)
            if (dut.registers[i] !== 32'd0) $fatal(1, "R%0d failed reset", i);
        reset = 1'b0;

        while (halted === 1'b0 && cycles < timeout_cycles) begin
            // Install the next input while the clock is low.
            if ($test$plusargs("i2c")) begin
                sample_i2c();
            end else if (stimulus != 0) begin
                if ($fscanf(stimulus, "%h", gpio_in) != 1)
                    $fatal(1, "Missing input for cycle %0d", cycles + 1);
            end
            @(posedge clk);
            // Fetch fields must be captured before PC changes.
            fetch_pc = pc;
            fetch_word = instruction;
            if ({24'd0, fetch_pc} >= words)
                $fatal(1, "PC=%0d outside the %0d-word image", fetch_pc, words);
            #1;
            cycles++;
            $display("STATE %0d %02x %04x %02x %08x %08x %08x %08x %01x %02x %02x %01x %03x %02x",
                     cycles, fetch_pc, fetch_word, pc,
                     dut.registers[0], dut.registers[1], dut.registers[2], dut.registers[3],
                     dut.z_flag, gpio_out, gpio_oe, halted, dut.wait_counter, gpio_in);
            @(negedge clk);
        end
        if (halted !== 1'b1) $fatal(1, "Timeout after %0d cycles, PC=%0d", cycles, pc);

        if (stimulus != 0) $fclose(stimulus);
        halted_state = {pc, halted, gpio_out, gpio_oe, dut.z_flag, all_regs, dut.wait_counter};
        probe_halt = 1'b1;
        repeat (2) begin
            @(posedge clk);
            #1;
            if ({pc, halted, gpio_out, gpio_oe, dut.z_flag, all_regs, dut.wait_counter}
                 !== halted_state)
                $fatal(1, "Architectural state changed during HALT");
        end
        $display("HALT_STABLE");
        $finish;
    end
endmodule
