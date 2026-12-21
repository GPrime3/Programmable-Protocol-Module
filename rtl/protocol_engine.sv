`timescale 1ns/1ps

// Same-clock programming and host streams. The board/SoC wrapper supplies
// sampled GPIO inputs. A producer holds valid, payload and last until ready.
module protocol_engine #(
    parameter int unsigned FIFO_DEPTH = 4
) (
    input  logic        clk,
    input  logic        reset,
    input  logic        run,

    input  logic        load_valid,
    output logic        load_ready,
    input  logic [15:0] load_data,
    input  logic        load_last,
    output logic        image_valid,
    output logic [8:0]  image_words,
    output logic        fault,

    input  logic [31:0] tx_data,
    input  logic        tx_valid,
    output logic        tx_ready,
    output logic [31:0] rx_data,
    output logic        rx_valid,
    input  logic        rx_ready,
    output logic [$clog2(FIFO_DEPTH+1)-1:0] tx_level,
    output logic [$clog2(FIFO_DEPTH+1)-1:0] rx_level,

    input  logic [7:0]  gpio_in,
    output logic [7:0]  gpio_out,
    output logic [7:0]  gpio_oe,
    output logic [7:0]  pc,
    output logic        halted
);
    logic [15:0] imem [0:255];
    logic [15:0] instruction;
    logic [7:0]  write_addr;
    logic [7:0]  core_oe;
    logic load_error, load_fire, active, core_reset, in_range;
    logic pull_valid, pull_ready, push_valid, push_ready, tx_space, accept_tx;
    logic [31:0] pull_data, push_data;

    // After a completed image the first new word starts a replacement at 0.
    // No memory clear is needed. Reset invalidates the image descriptor.
    assign load_ready = !reset && !run && !load_error;
    assign load_fire  = load_ready && load_valid;
    assign write_addr = image_valid ? 8'd0 : image_words[7:0];

    always_ff @(posedge clk) begin
        if (load_fire) imem[write_addr] <= load_data;
        if (reset) begin
            image_valid <= 1'b0;
            image_words <= 9'd0;
            load_error  <= 1'b0;
        end else if (load_fire) begin
            image_words <= {1'b0, write_addr} + 9'd1;
            image_valid <= load_last;
            // A 256th word without last would overwrite address zero next.
            if (write_addr == 8'hff && !load_last) load_error <= 1'b1;
        end
    end

    // 'run' is a level. A low edge resets execution and both FIFOs while
    // retaining firmware. Keep run high to drain RX after HALT.
    assign active      = !reset && run && image_valid;
    assign core_reset  = !active;
    assign in_range    = {1'b0, pc} < image_words;
    assign fault       = load_error || (active && !in_range);
    assign instruction = in_range ? imem[pc] : 16'h0200; // trap into HALT
    // Stop/reset can drop fault before the CPU clears core_oe. Keep the
    // bounds mask independent of run/reset throughout that interval.
    assign gpio_oe     = (load_error || !in_range) ? 8'd0 : core_oe;
    assign accept_tx   = active && in_range && !halted && (instruction[15:9] != 7'd1);
    assign tx_ready    = accept_tx && tx_space;

    word_fifo #(.DEPTH(FIFO_DEPTH)) tx_fifo (
        .clk(clk), .reset(core_reset), .level(tx_level),
        .in_data(tx_data), .in_valid(tx_valid && accept_tx), .in_ready(tx_space),
        .out_data(pull_data), .out_valid(pull_valid), .out_ready(pull_ready)
    );

    word_fifo #(.DEPTH(FIFO_DEPTH)) rx_fifo (
        .clk(clk), .reset(core_reset), .level(rx_level),
        .in_data(push_data), .in_valid(push_valid), .in_ready(push_ready),
        .out_data(rx_data), .out_valid(rx_valid), .out_ready(rx_ready)
    );

    protocol_cpu cpu (
        .clk(clk), .reset(core_reset), .pc(pc), .instruction(instruction),
        .halted(halted), .gpio_in(gpio_in), .gpio_out(gpio_out), .gpio_oe(core_oe),
        .pull_valid(pull_valid), .pull_ready(pull_ready), .pull_data(pull_data),
        .push_valid(push_valid), .push_ready(push_ready), .push_data(push_data)
    );

`ifdef VERIFY_LOADER
    `include "protocol_engine_properties.svh"
`endif
endmodule
