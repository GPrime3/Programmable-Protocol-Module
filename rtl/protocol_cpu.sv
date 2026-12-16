`timescale 1ns/1ps

module protocol_cpu (
    input  logic        clk,
    input  logic        reset,

    input  logic [15:0] instruction,
    input  logic [7:0]  gpio_in,

    output logic [7:0]  gpio_out,
    output logic [7:0]  gpio_oe,

    output logic [7:0]  pc,
    output logic        halted
);

    // --------------------------------
    // Architectural state
    // --------------------------------

    logic [31:0] registers [0:3];
    logic        z_flag;

    // --------------------------------
    // Instruction decode
    // --------------------------------

    logic [3:0] opcode;

    assign opcode = instruction[15:12];


    // --------------------------------
    // Opcode definitions
    // --------------------------------

    localparam logic [3:0] OP_SYS = 4'b0000;
    localparam logic [3:0] OP_LDI = 4'b0001;
    localparam logic [3:0] OP_ALU = 4'b0010;


    // SYS function definitions
    localparam logic [2:0] SYS_NOP  = 3'b000;
    localparam logic [2:0] SYS_HALT = 3'b001;
    localparam logic [3:0] ALU_ADD = 4'b0000;


    integer i;


    // --------------------------------
    // CPU execution
    // --------------------------------

    always_ff @(posedge clk) begin

        // ----------------------------
        // Reset
        // ----------------------------

        if (reset) begin

            pc       <= 8'h00;
            z_flag   <= 1'b0;

            gpio_out <= 8'h00;
            gpio_oe  <= 8'h00;

            halted   <= 1'b0;

            for (i = 0; i < 4; i = i + 1) begin
                registers[i] <= 32'h00000000;
            end

        end

        // ----------------------------
        // Execute instruction
        // ----------------------------

        else if (!halted) begin

            case (opcode)

                // ====================
                // SYS
                // ====================

                OP_SYS: begin

                    case (instruction[11:9])

                        // NOP
                        SYS_NOP: begin
                            pc <= pc + 1'b1;
                        end


                        // HALT
                        SYS_HALT: begin
                            halted <= 1'b1;
                        end


                        // Reserved SYS function
                        default: begin
                            pc <= pc;
                        end

                    endcase

                end


                // ====================
                // LDI
                // ====================

                OP_LDI: begin

                    // Rd = instruction[11:10]
                    // immediate = instruction[9:0]

                    registers[instruction[11:10]]
                        <= {22'b0, instruction[9:0]};

                    pc <= pc + 1'b1;

                end

                OP_ALU: begin

                    case (instruction[7:4])

                        ALU_ADD: begin

                            registers[instruction[11:10]]
                                <= registers[instruction[11:10]]
                                + registers[instruction[9:8]];

                            z_flag <= (
                                registers[instruction[11:10]]
                                + registers[instruction[9:8]]
                            ) == 32'd0;

                            pc <= pc + 1'b1;

                        end

                        default: begin
                            pc <= pc;
                        end

                    endcase

                end


                // Unsupported opcode for now
                default: begin
                    pc <= pc;
                end

            endcase

        end

    end

endmodule
