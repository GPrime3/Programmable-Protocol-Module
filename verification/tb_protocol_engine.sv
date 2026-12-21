`timescale 1ns/1ps

// Stimuli and trace columns are defined by verification/engine_model.py.
// No hierarchical writes: even instruction memory is loaded through the host port.
module tb_protocol_engine #(parameter int unsigned DEPTH = 4);
    logic clk, reset, run;
    logic load_valid, load_ready, load_last, image_valid, fault;
    logic [15:0] load_data;
    logic [8:0] image_words;
    logic [31:0] tx_data, rx_data;
    logic tx_valid, tx_ready, rx_valid, rx_ready;
    logic [$clog2(DEPTH+1)-1:0] tx_level, rx_level;
    logic [7:0] gpio_in, gpio_out, gpio_oe, pc;
    logic halted;
    logic [1:0] fixture;
    logic [7:0] pins;
    string vectors, wave;

    protocol_engine #(.FIFO_DEPTH(DEPTH)) dut (
        .clk, .reset, .run,
        .load_valid, .load_ready, .load_data, .load_last, .image_valid, .image_words, .fault,
        .tx_data, .tx_valid, .tx_ready, .rx_data, .rx_valid, .rx_ready, .tx_level, .rx_level,
        .gpio_in, .gpio_out, .gpio_oe, .pc, .halted
    );
    // Test fixture for a full-duplex mode-0 transfer. GPIO2 reads inverted GPIO7.
    // Mode 2 resolves external I2C levels with the DUT's own low drives.
    assign gpio_in = fixture == 1 ? {5'b0, ~gpio_out[7], 2'b0} :
                     fixture == 2 ? pins & (~gpio_oe | gpio_out) : pins;
    initial begin
        clk = 0;
        forever #5 clk = ~clk;
    end

    logic [127:0] regs;
    assign regs = {dut.cpu.registers[3], dut.cpu.registers[2],
                   dut.cpu.registers[1], dut.cpu.registers[0]};

    a_rx_hold: assert property (@(posedge clk) disable iff (dut.core_reset)
        rx_valid && !rx_ready |=> rx_valid && $stable(rx_data))
        else $fatal(1, "RX changed under backpressure");
    a_tx_hold: assert property (@(posedge clk) disable iff (dut.core_reset)
        tx_valid && !tx_ready |=> tx_valid && $stable(tx_data))
        else $fatal(1, "Host changed a pending TX word");
    a_blocked: assert property (@(posedge clk) disable iff (dut.core_reset)
        ((dut.pull_ready && !dut.pull_valid) || (dut.push_valid && !dut.push_ready))
        |=> $stable(pc) && $stable(regs) && $stable(dut.cpu.z_flag) &&
            $stable(gpio_out) && $stable(gpio_oe) && $stable(dut.instruction))
        else $fatal(1, "Blocked HOST instruction changed architectural state");
    a_commit: assert property (@(posedge clk) disable iff (dut.core_reset)
        ((dut.pull_ready && dut.pull_valid) || (dut.push_valid && dut.push_ready))
        |=> pc == ($past(pc) + 8'd1) && $stable(dut.cpu.z_flag))
        else $fatal(1, "HOST transfer advanced incorrectly or changed Z");
    a_protect: assert property (@(posedge clk) run |-> !load_ready)
        else $fatal(1, "Programming while running");
    a_load_hold: assert property (@(posedge clk) disable iff (reset)
        load_valid && !load_ready |=> load_valid && $stable({load_data,load_last}))
        else $fatal(1, "Host changed a pending loader word");
    // Sample before the synchronous clear. Do not disable this on stop/reset.
    a_bounds_oe: assert property (@(posedge clk)
        image_valid && {1'b0, pc} >= image_words |-> gpio_oe == 0)
        else $fatal(1, "Out-of-image GPIO drive: pc=%h oe=%h run=%b reset=%b",
                    pc, gpio_oe, run, reset);
    a_output: assert property (@(posedge clk) disable iff (dut.core_reset)
        dut.push_valid && !dut.push_ready |=> dut.push_valid && $stable(dut.push_data))
        else $fatal(1, "Pending PUSH lost its payload");

    initial begin : replay
        int file, count, scanned;
        int accepted;
        logic [15:0] expected_image [0:255];
        logic pre_load_ready, pre_tx_ready, pre_rx_valid;
        logic [31:0] pre_rx_data;
        logic [7:0] pre_input;
        accepted = 0;
        if (!$value$plusargs("vectors=%s", vectors)) $fatal(1, "Missing +vectors");
        if ($value$plusargs("wave=%s", wave)) begin
            $dumpfile(wave);
            $dumpvars(0, tb_protocol_engine);
        end
        file = $fopen(vectors, "r");
        if (file == 0) $fatal(1, "Could not open %s", vectors);
        if ($fscanf(file, "%d", count) != 1 || count <= 0 || count > 100000)
            $fatal(1, "Invalid vector count");
        for (int n = 0; n < count; n++) begin
            scanned = $fscanf(file, "%h %h %h %h %h %h %h %h %h %h",
                              reset, run, load_valid, load_data, load_last, tx_valid,
                              tx_data, rx_ready, pins, fixture);
            if (scanned != 10) $fatal(1, "Malformed stimulus for cycle %0d", n);
            @(posedge clk);
            pre_load_ready = load_ready;
            pre_tx_ready = tx_ready;
            pre_rx_valid = rx_valid;
            pre_rx_data = rx_data;
            pre_input = gpio_in;
            #1;
            // Reconstruct the image from accepted beats only. Check every
            // committed location, including words never reached by the PC.
            if (reset) accepted = 0;
            else if (load_valid && pre_load_ready) begin
                if (accepted >= 256) $fatal(1, "Accepted an overlong image");
                expected_image[accepted] = load_data;
                accepted++;
                if (load_last) begin
                    for (int i = 0; i < accepted; i++) begin
                        if (dut.imem[i] !== expected_image[i])
                            $fatal(1, "Bad image at %0d, expected %h got %h",
                                   i, expected_image[i], dut.imem[i]);
                    end
                    accepted = 0;
                end
            end
            $display("EDGE %0d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h",
                     n, pre_load_ready, pre_tx_ready, pre_rx_valid, pre_rx_data, pre_input,
                     image_valid, image_words, fault, tx_level, rx_level, pc, halted,
                     dut.cpu.registers[0], dut.cpu.registers[1], dut.cpu.registers[2],
                     dut.cpu.registers[3], dut.cpu.z_flag, dut.cpu.wait_counter,
                     gpio_out, gpio_oe, dut.instruction);
            @(negedge clk);
        end
        $fclose(file);
        $display("ENGINE_DONE");
        $finish;
    end
endmodule
