`timescale 1ns/1ps

module tb_protocol_cpu;

    // --------------------------------
    // Testbench signals
    // --------------------------------

    logic        clk;
    logic        reset;

    logic [15:0] instruction;
    logic [7:0]  gpio_in;

    logic [7:0]  gpio_out;
    logic [7:0]  gpio_oe;

    logic [7:0]  pc;
    logic        halted;
    logic        pull_ready, push_valid;
    logic [31:0] push_data;


    // --------------------------------
    // Instantiate CPU
    // --------------------------------

    protocol_cpu dut (
        .clk         (clk),
        .reset       (reset),
        .instruction (instruction),
        .gpio_in     (gpio_in),
        .gpio_out    (gpio_out),
        .gpio_oe     (gpio_oe),
        .pc          (pc),
        .halted      (halted),
        .pull_valid  (1'b0),
        .pull_data   (32'd0),
        .pull_ready  (pull_ready),
        .push_ready  (1'b0),
        .push_valid  (push_valid),
        .push_data   (push_data)
    );


    // --------------------------------
    // Clock generation
    // 100 MHz = 10 ns period
    // --------------------------------

    initial begin
        clk = 0;

        forever #5 clk = ~clk;
    end


    // --------------------------------
    // Waveform output
    // --------------------------------

    initial begin
        $dumpfile("protocol_cpu.vcd");
        $dumpvars(0, tb_protocol_cpu);
    end


    // --------------------------------
    // Tiny instruction memory
    // --------------------------------

    always_comb begin

        case (pc)

            8'h00:
                instruction = 16'h1005;   // LDI R0, 5

            8'h01:
                instruction = 16'h1403;   // LDI R1, 3

            8'h02:
                instruction = 16'h2100;   // ADD R0, R1

            8'h03:
                instruction = 16'h0200;   // HALT

            default:
                instruction = 16'h0000;   // NOP

        endcase

    end


    // --------------------------------
    // Test sequence
    // --------------------------------

    initial begin

        // Initial values
        reset   = 1'b1;
        gpio_in = 8'h00;


        // Hold reset for two clocks
        repeat (2) @(posedge clk);

        // Deassert reset away from active edge
        @(negedge clk);
        reset = 1'b0;


        // --------------------------------
        // Execute LDI R0, 5
        // --------------------------------

        @(posedge clk);
        #1;

        if (dut.registers[0] !== 32'd5) begin
            $error(
                "LDI R0 failed: expected 5, got %0d",
                dut.registers[0]
            );

            $finish;
        end

        if (pc !== 8'h01) begin
            $error(
                "PC error after LDI R0: expected 1, got %0d",
                pc
            );

            $finish;
        end


        // --------------------------------
        // Execute LDI R1, 3
        // --------------------------------

        @(posedge clk);
        #1;

        if (dut.registers[1] !== 32'd3) begin
            $error(
                "LDI R1 failed: expected 3, got %0d",
                dut.registers[1]
            );

            $finish;
        end

        if (pc !== 8'h02) begin
            $error(
                "PC error after LDI R1: expected 2, got %0d",
                pc
            );

            $finish;
        end


        // --------------------------------
        // Execute ADD R0, R1
        // --------------------------------

        @(posedge clk);
        #1;

        if (dut.registers[0] !== 32'd8) begin
            $error(
                "ADD failed: expected R0=8, got %0d",
                dut.registers[0]
            );

            $finish;
        end

        if (dut.z_flag !== 1'b0) begin
            $error(
                "ADD Z flag failed: expected 0, got %0d",
                dut.z_flag
            );

            $finish;
        end

        if (pc !== 8'h03) begin
            $error(
                "PC error after ADD: expected 3, got %0d",
                pc
            );

            $finish;
        end


        // --------------------------------
        // Execute HALT
        // --------------------------------

        @(posedge clk);
        #1;

        if (halted !== 1'b1) begin
            $error(
                "HALT instruction failed"
            );

            $finish;
        end

        if (pc !== 8'h03) begin
            $error(
                "HALT changed PC: expected 3, got %0d",
                pc
            );

            $finish;
        end


        // --------------------------------
        // Test passed
        // --------------------------------

        $display("");
        $display("==============================");
        $display("ALU ADD RTL TEST PASSED!");
        $display("==============================");

        $display("R0     = %0d", dut.registers[0]);
        $display("R1     = %0d", dut.registers[1]);
        $display("Z      = %0d", dut.z_flag);
        $display("PC     = %0d", pc);
        $display("HALTED = %0d", halted);

        $finish;

    end

    // This smoke program never issues HOST or GPIO instructions.
    always @(negedge clk) begin
        if (!reset && {pull_ready, push_valid, gpio_out, gpio_oe} !== 18'd0)
            $fatal(1, "Unexpected host or GPIO activity, push_data=%h", push_data);
    end
endmodule
