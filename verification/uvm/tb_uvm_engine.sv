`timescale 1ns/1ps
`include "uvm_macros.svh"

package engine_types;
    typedef enum bit [1:0] {DIRECT, SPI, UART, I2C} fixture_t;
    typedef struct packed {
        bit reset, run, load_valid, load_last, tx_valid, rx_ready;
        bit [15:0] load_data;
        bit [31:0] tx_data;
        bit [7:0] pins;
        fixture_t fixture;
        // Verification intent only. None of these fields drive DUT ports.
        bit cancel_frame, expect_ack;
        bit [7:0] expect_stretch;
    } stimulus_t;
endpackage

interface engine_if(input logic clk);
    import engine_types::*;
    stimulus_t d = '{reset:1, default:0, fixture:DIRECT};
    logic load_ready, image_valid, fault, tx_ready, rx_valid, halted;
    logic [8:0] image_words;
    logic [2:0] tx_level, rx_level;
    logic [31:0] rx_data;
    logic [7:0] pc, gpio_in, gpio_out, gpio_oe;
endinterface

package engine_pkg;
    import uvm_pkg::*;
    import engine_types::*;
    localparam int DEPTH = 4;
    typedef bit [31:0] word_t;
    typedef bit [15:0] insn_t;

    class bus_cycle extends uvm_sequence_item;
        `uvm_object_utils(bus_cycle)
        stimulus_t d;
        bit accepted, delivered, halted;
        bit [7:0] oe, gpio_out;
        function new(string name="bus_cycle"); super.new(name); endfunction
    endclass

    class observation extends uvm_object;
        `uvm_object_utils(observation)
        stimulus_t d;
        // Handshakes and physical pin samples at the active edge.
        logic load_ready, tx_ready, rx_valid;
        logic [31:0] rx_data;
        logic [7:0] pins, prior_oe;
        // State after the DUT's nonblocking assignments.
        logic image_valid, fault, halted;
        logic [8:0] words;
        logic [2:0] tx_level, rx_level;
        logic [7:0] pc, gpio_out, oe;
        function new(string name="observation"); super.new(name); endfunction
    endclass

    class engine_driver extends uvm_driver #(bus_cycle);
        `uvm_component_utils(engine_driver)
        virtual engine_if vif;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        task run_phase(uvm_phase phase);
            bus_cycle req_item;
            forever begin
                seq_item_port.get_next_item(req_item);
                @(negedge vif.clk);
                vif.d = req_item.d;
                @(posedge vif.clk);
                req_item.accepted = vif.d.tx_valid && vif.tx_ready;
                req_item.delivered = vif.d.rx_ready && vif.rx_valid;
                #2ns;
                req_item.halted = vif.halted;
                req_item.oe = vif.gpio_oe;
                req_item.gpio_out = vif.gpio_out;
                seq_item_port.item_done();
            end
        endtask
    endclass

    class engine_monitor extends uvm_monitor;
        `uvm_component_utils(engine_monitor)
        virtual engine_if vif;
        uvm_analysis_port #(observation) observed;
        function new(string name, uvm_component parent);
            super.new(name,parent);
            observed = new("observed",this);
        endfunction
        task run_phase(uvm_phase phase);
            observation t;
            forever begin
                @(posedge vif.clk);
                t = new();
                t.d = vif.d;
                t.load_ready = vif.load_ready;
                t.tx_ready = vif.tx_ready;
                t.rx_valid = vif.rx_valid;
                t.rx_data = vif.rx_data;
                t.pins = vif.gpio_in;
                t.prior_oe = vif.gpio_oe;
                #1ns;
                t.image_valid = vif.image_valid;
                t.words = vif.image_words;
                t.fault = vif.fault;
                t.pc = vif.pc;
                t.halted = vif.halted;
                t.tx_level = vif.tx_level;
                t.rx_level = vif.rx_level;
                t.gpio_out = vif.gpio_out;
                t.oe = vif.gpio_oe;
                observed.write(t);
            end
        endtask
    endclass

    class engine_agent extends uvm_agent;
        `uvm_component_utils(engine_agent)
        uvm_sequencer #(bus_cycle) seqr;
        engine_driver drv;
        engine_monitor mon;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            virtual engine_if vif;
            super.build_phase(phase);
            if (!uvm_config_db#(virtual engine_if)::get(this,"","vif",vif))
                `uvm_fatal("CONFIG","Missing engine_if")
            seqr = new("seqr",this);
            drv = engine_driver::type_id::create("drv",this);
            mon = engine_monitor::type_id::create("mon",this);
            drv.vif = vif;
            mon.vif = vif;
        endfunction
        function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(seqr.seq_item_export);
        endfunction
    endclass

    `include "engine_sequences.svh"
    `include "engine_scoreboard.svh"
    `include "engine_protocols.svh"

    class engine_env extends uvm_env;
        `uvm_component_utils(engine_env)
        engine_agent agent;
        engine_scoreboard sb;
        pin_checker pins;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            agent = engine_agent::type_id::create("agent",this);
            sb = engine_scoreboard::type_id::create("sb",this);
            pins = pin_checker::type_id::create("pins",this);
        endfunction
        function void connect_phase(uvm_phase phase);
            agent.mon.observed.connect(sb.analysis_export);
            agent.mon.observed.connect(pins.analysis_export);
        endfunction
    endclass

    class engine_test extends uvm_test;
        `uvm_component_utils(engine_test)
        engine_env env;
        function new(string name, uvm_component parent); super.new(name,parent); endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = engine_env::type_id::create("env",this);
        endfunction
        task run_phase(uvm_phase phase);
            engine_sequence seq_inst = engine_sequence::type_id::create("sequence");
            phase.raise_objection(this);
            seq_inst.start(env.agent.seqr);
            env.sb.check_goals();
            env.pins.check_goals();
            `uvm_info("ENGINE",$sformatf("ENGINE_OBSERVED %0d edges, %0d TX, %0d RX, %0d randomized plans",
                env.sb.cycles,env.sb.sent,env.sb.received,seq_inst.plans),UVM_LOW)
            phase.drop_objection(this);
        endtask
    endclass
endpackage

module tb_uvm_engine;
    import engine_types::*;
    import engine_pkg::*;
    import uvm_pkg::*;
    bit clk;
    always #5ns clk = !clk;
    engine_if bus(clk);
    assign bus.gpio_in = bus.d.fixture == SPI ? {5'd0,~bus.gpio_out[7],2'd0} :
                         bus.d.fixture == I2C ? bus.d.pins & (~bus.gpio_oe | bus.gpio_out) :
                         bus.d.pins;
    protocol_engine #(.FIFO_DEPTH(DEPTH)) dut (
        .clk, .reset(bus.d.reset), .run(bus.d.run),
        .load_valid(bus.d.load_valid), .load_data(bus.d.load_data),
        .load_last(bus.d.load_last), .load_ready(bus.load_ready),
        .image_valid(bus.image_valid), .image_words(bus.image_words), .fault(bus.fault),
        .tx_valid(bus.d.tx_valid), .tx_data(bus.d.tx_data), .tx_ready(bus.tx_ready),
        .rx_valid(bus.rx_valid), .rx_data(bus.rx_data), .rx_ready(bus.d.rx_ready),
        .tx_level(bus.tx_level), .rx_level(bus.rx_level),
        .gpio_in(bus.gpio_in), .gpio_out(bus.gpio_out), .gpio_oe(bus.gpio_oe),
        .pc(bus.pc), .halted(bus.halted)
    );
    initial begin
        uvm_config_db#(virtual engine_if)::set(null,"uvm_test_top.env.agent","vif",bus);
        run_test("engine_test");
    end
`ifdef ENGINE_WAVES
    initial begin
        string wave;
        if ($value$plusargs("wave=%s", wave)) begin
            $dumpfile(wave);
            $dumpvars(0, dut);
        end
    end
`endif
    initial #2000000ns $fatal(1,"Engine UVM timeout");
endmodule
