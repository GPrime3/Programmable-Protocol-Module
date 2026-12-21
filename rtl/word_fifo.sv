`timescale 1ns/1ps

// Single-clock ready/valid FIFO, DEPTH >= 1. "out_data" is the current head.
// A full FIFO can replace a word on the same edge it is consumed.
// There is no bypass from a write into an empty FIFO to its reader.
module word_fifo #(
    parameter int unsigned DEPTH = 4
) (
    input  logic        clk,
    input  logic        reset,
    input  logic [31:0] in_data,
    input  logic        in_valid,
    output logic        in_ready,
    output logic [31:0] out_data,
    output logic        out_valid,
    input  logic        out_ready,
    output logic [$clog2(DEPTH+1)-1:0] level
);
    localparam int PTR_BITS = DEPTH > 1 ? $clog2(DEPTH) : 1;
    localparam int COUNT_BITS = $clog2(DEPTH+1);
    logic [31:0] storage [0:DEPTH-1];
    logic [PTR_BITS-1:0] head, tail;
    logic pop, put;

    assign out_valid = !reset && (level != '0);
    assign out_data = out_valid ? storage[head] : 32'd0;
    assign pop = out_valid && out_ready;
    assign in_ready = !reset && ((level != COUNT_BITS'(DEPTH)) || pop);
    assign put = in_valid && in_ready;

    function automatic logic [PTR_BITS-1:0] advance(input logic [PTR_BITS-1:0] ptr);
        advance = ptr == PTR_BITS'(DEPTH-1) ? '0 : ptr + 1'b1;
    endfunction

    // Data need no reset. The count invalidates all old entries.
    always_ff @(posedge clk) begin
        if (put) storage[tail] <= in_data;
        if (reset) begin
            head  <= '0;
            tail  <= '0;
            level <= '0;
        end else begin
            if (put) tail <= advance(tail);
            if (pop) head <= advance(head);
            case ({put, pop})
                2'b10: level <= level + 1'b1;
                2'b01: level <= level - 1'b1;
                default: begin end
            endcase
        end
    end

`ifdef VERIFY_FIFO
    `include "word_fifo_properties.svh"
`elsif VERIFY_LOADER
    `include "ring_invariants.svh"
`endif
endmodule
