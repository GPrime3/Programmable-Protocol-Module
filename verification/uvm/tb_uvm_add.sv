`timescale 1ns/1ps
`include "uvm_macros.svh"

interface cpu_if(input logic clk);
    logic reset = 1'b1;
    logic [15:0] instruction = '0;
    logic [7:0] pc;
    logic halted, z;
    logic [31:0] r0, r1, r2, r3;
endinterface

package add_pkg;
    import uvm_pkg::*;

    class instruction_item extends uvm_sequence_item;
        `uvm_object_utils(instruction_item)
        logic [15:0] word;
        function new(string name="instruction_item");
            super.new(name);
        endfunction
    endclass

    class add_sequence extends uvm_sequence #(instruction_item);
        `uvm_object_utils(add_sequence)
        function new(string name="add_sequence");
            super.new(name);
        endfunction

        task send_word(logic [15:0] word);
            instruction_item item = instruction_item::type_id::create("item");
            start_item(item);
            item.word = word;
            finish_item(item);
        endtask

        // All 16 ordered register pairs. R0,R0 sums zero. R3,R3 sums 1023 twice.
        virtual task body();
            for (int d = 0; d < 4; d++) begin
                for (int s = 0; s < 4; s++) begin
                    send_word({4'h1, d[1:0], 10'(d * 17 + s)});
                    send_word({4'h1, s[1:0], 10'(s * 341)});
                    send_word({4'h2, d[1:0], s[1:0], 8'h00});
                end
            end
            send_word(16'h0200);
        endtask
    endclass

    // Drive instruction words directly. The 8-bit PC wraps twice in this test.
    class alu_sequence extends add_sequence;
        `uvm_object_utils(alu_sequence)
        function new(string name="alu_sequence");
            super.new(name);
        endfunction
        virtual task body();
            for (int f = 0; f <= 10; f++) begin
                for (int d = 0; d < 4; d++) begin
                    if (f < 7) begin
                        for (int s = 0; s < 4; s++) begin
                            send_word({4'h1, d[1:0], 10'(d * 17 + s)});
                            send_word({4'h1, s[1:0], 10'(s * 341)});
                            send_word({4'h2, d[1:0], s[1:0], f[3:0], 4'h0});
                        end
                    end else if (f < 9) begin
                        send_word({4'h1, d[1:0], 10'(d)});
                        send_word({4'h2, d[1:0], 2'b0, f[3:0], 4'h0});
                    end else begin
                        for (int n = 0; n < 16; n++) begin
                            send_word({4'h1, d[1:0], 10'(1023 - d)});
                            send_word({4'h2, d[1:0], 2'b0, f[3:0], n[3:0]});
                        end
                    end
                end
            end
            send_word(16'h0200);
        endtask
    endclass

    class cpu_driver extends uvm_driver #(instruction_item);
        `uvm_component_utils(cpu_driver)
        virtual cpu_if vif;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual task run_phase(uvm_phase phase);
            instruction_item item;
            forever begin
                seq_item_port.get_next_item(item);
                @(negedge vif.clk);
                vif.reset = 0;
                vif.instruction = item.word;
                @(posedge vif.clk);
                #2ns; // Allow the monitor to sample before completing the request.
                seq_item_port.item_done();
            end
        endtask
    endclass

    class cpu_sample extends uvm_object;
        `uvm_object_utils(cpu_sample)
        logic [15:0] word;
        logic [31:0] regs [0:3];
        logic [7:0] pc;
        logic z, halted;
        function new(string name="cpu_sample");
            super.new(name);
        endfunction
    endclass

    class cpu_monitor extends uvm_monitor;
        `uvm_component_utils(cpu_monitor)
        uvm_analysis_port #(cpu_sample) observed;
        virtual cpu_if vif;
        function new(string name, uvm_component parent);
            super.new(name, parent);
            observed = new("observed", this);
        endfunction
        virtual task run_phase(uvm_phase phase);
            cpu_sample sample;
            forever begin
                @(posedge vif.clk);
                if (!vif.reset) begin
                    sample = new();
                    sample.word = vif.instruction;
                    #1ns;
                    sample.regs[0] = vif.r0;
                    sample.regs[1] = vif.r1;
                    sample.regs[2] = vif.r2;
                    sample.regs[3] = vif.r3;
                    sample.pc = vif.pc;
                    sample.z = vif.z;
                    sample.halted = vif.halted;
                    observed.write(sample);
                end
            end
        endtask
    endclass

    // Predict from the instructions observed on the interface, independent of the sequence.
    class alu_scoreboard extends uvm_subscriber #(cpu_sample);
        `uvm_component_utils(alu_scoreboard)
        bit [31:0] regs [0:3];
        bit [7:0] pc;
        bit z, halted;
        bit [15:0] pairs;
        bit [111:0] binary_seen;
        bit [7:0] unary_seen;
        bit [127:0] shift_seen;
        int unsigned samples, adds;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        virtual function void write(cpu_sample t);
            bit [1:0] d = t.word[11:10];
            bit [1:0] s = t.word[9:8];
            int unsigned fn = 32'(t.word[7:4]);
            bit [3:0] amount = t.word[3:0];
            samples++;
            if (halted) begin
                `uvm_fatal("EXTRA", "Unexpected instruction after HALT")
            end else if (t.word[15:12] == 4'h1) begin
                regs[d] = {22'd0, t.word[9:0]};
                pc++;
            end else if (t.word[15:12] == 4'h2) begin
                case (fn)
                    0: begin
                        regs[d] += regs[s];
                        pairs[{d,s}] = 1'b1;
                        adds++;
                    end
                    1:  regs[d] -= regs[s];
                    2:  regs[d] &= regs[s];
                    3:  regs[d] |= regs[s];
                    4:  regs[d] ^= regs[s];
                    5:  z = (regs[d] == regs[s]);
                    6:  regs[d] = regs[s];
                    7:  regs[d]++;
                    8:  regs[d]--;
                    9:  regs[d] <<= amount;
                    10: regs[d] >>= amount;
                    default: begin
                        `uvm_fatal("WORD", "Unknown ALU function")
                    end
                endcase
                if (fn != 5) z = (regs[d] == 0);
                if (fn < 7)
                    binary_seen[fn*16 + int'({d,s})] = 1;
                else if (fn < 9)
                    unary_seen[(fn-7)*4 + int'(d)] = 1;
                else
                    shift_seen[(fn-9)*64 + int'({d,amount})] = 1;
                pc++;
            end else if (t.word == 16'h0200) begin
                halted = 1'b1;
            end else begin
                `uvm_fatal("WORD", $sformatf("Unexpected instruction %04h", t.word))
            end

            for (int i = 0; i < 4; i++)
                if (t.regs[i] !== regs[i]) begin
                    `uvm_fatal("REG", $sformatf("Cycle %0d word %04h R%0d expected %08h got %08h",
                                               samples, t.word, i, regs[i], t.regs[i]))
                end
            if ({t.pc, t.z, t.halted} !== {pc, z, halted}) begin
                `uvm_fatal("CTRL", $sformatf("Cycle %0d pc/z/halt expected %0d/%b/%b got %0d/%b/%b",
                                             samples, pc, z, halted, t.pc, t.z, t.halted))
            end
        endfunction
    endclass

    class add_test extends uvm_test;
        `uvm_component_utils(add_test)
        uvm_sequencer #(instruction_item) seqr;
        cpu_driver drv;
        cpu_monitor mon;
        alu_scoreboard sb;
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual function void build_phase(uvm_phase phase);
            virtual cpu_if vif;
            super.build_phase(phase);
            if (!uvm_config_db#(virtual cpu_if)::get(this, "", "vif", vif)) begin
                `uvm_fatal("CONFIG", "Missing cpu_if")
            end
            seqr = new("seqr", this);
            drv = cpu_driver::type_id::create("drv", this);
            mon = cpu_monitor::type_id::create("mon", this);
            sb = alu_scoreboard::type_id::create("sb", this);
            drv.vif = vif;
            mon.vif = vif;
        endfunction
        virtual function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(seqr.seq_item_export);
            mon.observed.connect(sb.analysis_export);
        endfunction
        virtual task run_phase(uvm_phase phase);
            add_sequence seq_inst = add_sequence::type_id::create("seq_inst");
            phase.raise_objection(this);
            seq_inst.start(seqr);
            if (sb.samples != 49 || sb.adds != 16 || sb.pairs != 16'hffff || !sb.halted) begin
                `uvm_fatal("COVERAGE", $sformatf("samples=%0d ADDs=%0d pairs=%04h halted=%b",
                                                 sb.samples, sb.adds, sb.pairs, sb.halted))
            end
            `uvm_info("ADD", "UVM_ADD_PASS 49 observations, 16/16 ordered ADD register pairs", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass
    class alu_test extends add_test;
        `uvm_component_utils(alu_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        virtual task run_phase(uvm_phase phase);
            alu_sequence seq_inst = alu_sequence::type_id::create("seq_inst");
            phase.raise_objection(this);
            seq_inst.start(seqr);
            if (sb.samples != 609 || !sb.halted || !(&sb.binary_seen) ||
                !(&sb.unary_seen) || !(&sb.shift_seen)) begin
                `uvm_fatal("COVERAGE", $sformatf("ALU coverage incomplete after %0d words", sb.samples))
            end
            `uvm_info("ALU", "UVM_ALU_PASS 609 observations, 248/248 ALU operand bins", UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass
endpackage

module tb_uvm_add;
    import uvm_pkg::*;
    import add_pkg::*;
    logic clk;
    initial begin
        clk = 0;
        forever #5ns clk = ~clk;
    end
    cpu_if bus(clk);
    logic [7:0] gpio_out, gpio_oe;
    // The standalone CPU tests exercise non-HOST opcodes.
    logic unused_pull_ready, unused_push_valid;
    logic [31:0] unused_push_data;
    protocol_cpu dut (
        .pull_valid(1'b0), .pull_data(32'd0), .pull_ready(unused_pull_ready),
        .push_valid(unused_push_valid), .push_data(unused_push_data), .push_ready(1'b0),
        .clk(clk), .reset(bus.reset), .instruction(bus.instruction),
        .gpio_in(8'h00), .gpio_out(gpio_out), .gpio_oe(gpio_oe),
        .pc(bus.pc), .halted(bus.halted)
    );
    assign bus.r0 = dut.registers[0];
    assign bus.r1 = dut.registers[1];
    assign bus.r2 = dut.registers[2];
    assign bus.r3 = dut.registers[3];
    assign bus.z = dut.z_flag;
    initial begin
        uvm_config_db#(virtual cpu_if)::set(null, "uvm_test_top", "vif", bus);
        if ($test$plusargs("full_alu")) run_test("alu_test");
        else run_test("add_test");
    end
    initial #10000ns $fatal(1, "UVM test timeout");
endmodule
