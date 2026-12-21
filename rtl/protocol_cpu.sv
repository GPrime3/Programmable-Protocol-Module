`timescale 1ns/1ps

// Combinational instruction fetch at pc. The pad wrapper supplies sampled gpio_in.
// State changes on the rising edge. Reset is synchronous and active high.
module protocol_cpu (
    input  logic        clk,
    input  logic        reset,
    input  logic [15:0] instruction,
    input  logic [7:0]  gpio_in,
    output logic [7:0]  gpio_out,
    output logic [7:0]  gpio_oe,
    output logic [7:0]  pc,
    output logic        halted,

    // One word transfers on a rising edge when valid and ready are high.
    input  logic        pull_valid,
    input  logic [31:0] pull_data,
    output logic        pull_ready,
    output logic        push_valid,
    output logic [31:0] push_data,
    input  logic        push_ready
);
    localparam logic [3:0] OP_SYS = 4'h0, OP_LDI = 4'h1, OP_ALU = 4'h2,
        OP_IO = 4'h3, OP_GPIO = 4'h4, OP_WAIT = 4'h5,
        OP_WAITPIN = 4'h6, OP_BRANCH = 4'h7, OP_HOST = 4'h8;
    localparam logic [2:0] SYS_NOP = 3'd0, SYS_HALT = 3'd1;
    localparam logic [3:0] ALU_ADD = 4'h0, ALU_SUB = 4'h1, ALU_AND = 4'h2,
        ALU_OR = 4'h3, ALU_XOR = 4'h4, ALU_CMP = 4'h5, ALU_MOV = 4'h6,
        ALU_INC = 4'h7, ALU_DEC = 4'h8, ALU_LSHIFT = 4'h9, ALU_RSHIFT = 4'ha;
    localparam logic [1:0] GPIO_SET = 2'd0, GPIO_CLR = 2'd1,
        GPIO_TOGGLE = 2'd2, GPIO_DIR = 2'd3;
    localparam logic [1:0] BR_JMP = 2'd0, BR_BZ = 2'd1, BR_BNZ = 2'd2;

    logic [31:0] registers [0:3];
    logic        z_flag;
    logic [11:0] wait_counter;

    logic [3:0]  opcode, alu_func;
    logic [1:0]  rd, rs, io_reg;
    logic [31:0] lhs, rhs, alu_result;
    logic        alu_valid;
    logic [7:0]  mask, masked_input;

    assign opcode       = instruction[15:12];
    assign rd           = instruction[11:10];
    assign rs           = instruction[9:8];
    assign alu_func     = instruction[7:4];
    assign lhs          = registers[rd];
    assign rhs          = registers[rs];
    assign io_reg       = instruction[10:9];
    assign mask         = instruction[8:1];
    assign masked_input = gpio_in & mask;

    // HOST and IO share bits [10:9] for the register index.
    // A stalled PUSH keeps its source register and instruction unchanged.
    assign pull_ready = !reset && !halted && opcode == OP_HOST && !instruction[11];
    assign push_valid = !reset && !halted && opcode == OP_HOST &&  instruction[11];
    assign push_data  = registers[io_reg];

    // Combinational ALU. Unsigned 32-bit values wrap, and >> shifts in zeros.
    // CMP computes a zero test and suppresses register writeback below.
    always_comb begin
        alu_valid = 1'b1;
        case (alu_func)
            ALU_ADD:    alu_result = lhs + rhs;
            ALU_SUB:    alu_result = lhs - rhs;
            ALU_AND:    alu_result = lhs & rhs;
            ALU_OR:     alu_result = lhs | rhs;
            ALU_XOR:    alu_result = lhs ^ rhs;
            ALU_CMP:    alu_result = lhs ^ rhs;
            ALU_MOV:    alu_result = rhs;
            ALU_INC:    alu_result = lhs + 32'd1;
            ALU_DEC:    alu_result = lhs - 32'd1;
            ALU_LSHIFT: alu_result = lhs << instruction[3:0];
            ALU_RSHIFT: alu_result = lhs >> instruction[3:0];
            default: begin
                alu_result = 32'd0;
                alu_valid = 1'b0;
            end
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            pc           <= 8'd0;
            halted       <= 1'b0;
            z_flag       <= 1'b0;
            gpio_out     <= 8'd0;
            gpio_oe      <= 8'd0;
            wait_counter <= 12'd0;
            for (int i = 0; i < 4; i++) registers[i] <= 32'd0;
        end else if (!halted) begin
            // Unassigned state holds its value, including for unsupported opcodes.
            case (opcode)
                OP_SYS: begin
                    case (instruction[11:9])
                        SYS_NOP:  pc <= pc + 8'd1;
                        SYS_HALT: halted <= 1'b1;
                        default: begin end
                    endcase
                end
                OP_LDI: begin
                    registers[rd] <= {22'd0, instruction[9:0]};
                    pc <= pc + 8'd1;
                end
                OP_ALU: begin
                    if (alu_valid) begin
                        if (alu_func != ALU_CMP) registers[rd] <= alu_result;
                        z_flag <= (alu_result == 32'd0);
                        pc <= pc + 8'd1;
                    end
                end
                OP_IO: begin
                    if (instruction[11]) begin
                        gpio_out <= (gpio_out & ~mask) | (registers[io_reg][7:0] & mask);
                    end else begin
                        registers[io_reg] <= {24'd0, masked_input};
                        // Match ProtocolCPU.execute_io for a masked read followed by BZ.
                        z_flag <= (masked_input == 8'd0);
                    end
                    pc <= pc + 8'd1;
                end
                OP_GPIO: begin
                    case (instruction[11:10])
                        GPIO_SET:    gpio_out <= gpio_out | mask;
                        GPIO_CLR:    gpio_out <= gpio_out & ~mask;
                        GPIO_TOGGLE: gpio_out <= gpio_out ^ mask;
                        GPIO_DIR:    gpio_oe <= instruction[9] ? gpio_oe | mask : gpio_oe & ~mask;
                    endcase
                    pc <= pc + 8'd1;
                end
                OP_WAIT: begin
                    // The issue edge counts as cycle one. WAIT 0 and 1 each take one edge.
                    if (wait_counter != 12'd0) begin
                        wait_counter <= wait_counter - 12'd1;
                        if (wait_counter == 12'd1) pc <= pc + 8'd1;
                    end else if (instruction[11:0] > 12'd1) begin
                        wait_counter <= instruction[11:0] - 12'd1;
                    end else begin
                        pc <= pc + 8'd1;
                    end
                end
                OP_WAITPIN: begin
                    if (instruction[7:6] == 2'b00 &&
                        gpio_in[instruction[11:9]] == instruction[8])
                        pc <= pc + 8'd1;
                end
                OP_HOST: begin
                    if (pull_ready && pull_valid) begin
                        registers[io_reg] <= pull_data;
                        pc <= pc + 8'd1;
                    end else if (push_valid && push_ready) begin
                        pc <= pc + 8'd1;
                    end
                end
                OP_BRANCH: begin
                    case (instruction[11:10])
                        BR_JMP: pc <= instruction[7:0];
                        BR_BZ:  pc <= z_flag ? instruction[7:0] : pc + 8'd1;
                        BR_BNZ: pc <= z_flag ? pc + 8'd1 : instruction[7:0];
                        default: begin end
                    endcase
                end
                default: begin end
            endcase
        end
    end

`ifdef VERIFY_CPU
    `include "protocol_cpu_properties.svh"
`endif
endmodule
