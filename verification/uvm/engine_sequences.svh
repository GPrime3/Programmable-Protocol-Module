// Randomize transaction plans, then preserve ready/valid throughout each burst.
class traffic_plan extends uvm_sequence_item;
    `uvm_object_utils(traffic_plan)
    rand bit [7:0] length, block_for, reset_at;
    rand bit [4:0] wait_n;
    rand bit [1:0] idx;
    rand bit [31:0] payload;
    constraint legal {
        length inside {[24:72]};
        block_for inside {[32:60]};
        reset_at inside {[20:30]};
        reset_at < block_for;
        wait_n inside {[2:16]};
    }
    function new(string name="traffic_plan"); super.new(name); endfunction
endclass

class engine_sequence extends uvm_sequence #(bus_cycle);
    `uvm_object_utils(engine_sequence)
    traffic_plan p;
    int plans;
    bus_cycle last_cycle;
    fixture_t fixture;
    function new(string name="engine_sequence"); super.new(name); endfunction

    function void plan();
        p = traffic_plan::type_id::create("plan");
        if (p.randomize()!=1)
            `uvm_fatal("SOLVER","traffic_plan.randomize() failed")
        if (p.length < 24 || p.length > 72 || p.block_for < 32 || p.block_for > 60 ||
            p.reset_at < 20 || p.reset_at > 30 || p.wait_n < 2 || p.wait_n > 16)
            `uvm_fatal("SOLVER","Solver did not honor traffic constraints")
        plans++;
        `uvm_info("PLAN",$sformatf("plan=%0d words=%0d hold=%0d reset_at=%0d wait=%0d R%0d data=%08x",
            plans,p.length,p.block_for,p.reset_at,p.wait_n,p.idx,p.payload),UVM_LOW)
    endfunction

    task tick(bit run=1, bit reset=0, bit ld=0, insn_t w=0, bit final_word=0,
              bit send=0, word_t value=0, bit take=0, bit [7:0] pins=0,
              bit cancel_frame=0, bit expect_ack=0, bit [7:0] expect_stretch=0);
        bus_cycle item = new("edge");
        start_item(item);
        item.d = '{reset:reset,run:run,load_valid:ld,load_last:final_word,tx_valid:send,
                   rx_ready:take,load_data:w,tx_data:value,pins:pins,fixture:fixture,
                   cancel_frame:cancel_frame,expect_ack:expect_ack,expect_stretch:expect_stretch};
        finish_item(item);
        last_cycle = item;
    endtask

    task load_image(input insn_t words[$]);
        foreach (words[i]) begin
            repeat ($urandom_range(2,0)) tick(0);
            tick(0,0,1,words[i],i==words.size()-1);
        end
    endtask

    task firmware(string name);
        insn_t words[$];
        insn_t w;
        string path = {"obj_dir/uvm_engine/host_",name,".hex"};
        int fd = $fopen(path,"r");
        if (fd == 0) `uvm_fatal("IMAGE",path)
        while ($fscanf(fd,"%h",w)==1) words.push_back(w);
        $fclose(fd);
        if (words.size()==0 || words.size()>256 || words[$]!=16'h0200)
            `uvm_fatal("IMAGE","Expected a bounded program terminating with HALT")
        load_image(words);
    endtask

    task loader_cases();
        tick(0,1);
        tick(0,0,1,16'h1001);
        tick(); // run on a partial image
        tick(0,0,1,16'h0200,1);
        tick(1,0,1,16'h4e02,1); // live write locked until stopped
        tick(1,0,1,16'h4e02,1);
        tick(0,0,1,16'h4e02,1);
        repeat (3) tick(); // DIR, then out-of-image trap with OE masked
        tick(0,1);
        repeat (256) tick(0,0,1,16'h0000);
        tick(0,0,1,16'h0200,1);
        tick(0,1);
        tick(0,0,1,16'h70ff);
        repeat (254) tick(0,0,1);
        tick(0,0,1,16'h0200,1);
        repeat (3) tick();
        tick(0);
    endtask

    // Exercise the decoder independently of the assembler's canonical padding.
    task raw_decode();
        insn_t invalid[$] = '{16'h0400, 16'h20b0, 16'h6140, 16'h7c00, 16'h9000};
        tick(0,0,1,16'h0201,1);
        tick(.send(1),.value(32'h55));
        if (!last_cycle.halted || last_cycle.accepted)
            `uvm_fatal("SYS","HALT alias accepted TX or failed to halt")
        tick(0);
        tick(0,0,1,16'h0001);
        tick(0,0,1,16'h03ff,1);
        tick();
        if (last_cycle.halted) `uvm_fatal("SYS","NOP alias halted")
        tick();
        if (!last_cycle.halted) `uvm_fatal("SYS","Expected HALT after NOP alias")
        tick(0);
        foreach (invalid[i]) begin
            tick(0,0,1,invalid[i]);
            tick(0,0,1,16'h0200,1);
            // The pin matches, but an unsupported WAITPIN mode must still stall.
            repeat (3) tick(.pins(8'h01));
            if (last_cycle.halted) `uvm_fatal("RAW","Reserved decode escaped its stall")
            tick(0);
        end
    endtask

    // Interrupt two full pipelines. Stop retains the image, reset invalidates it.
    task interrupt_echo(bit global_reset);
        word_t data = p.payload;
        repeat (int'(p.reset_at)) begin
            tick(.send(1),.value(data));
            if (last_cycle.accepted) data++;
        end
        tick(0,global_reset);
        repeat (2) tick();
        tick(0);
    endtask

    task stream(int count, int block_for, int replies, bit with_marker);
        int put=0, got=0, timeout=0;
        bit pending=0, take;
        word_t data=0;
        while (put < count+int'(with_marker) || got < replies ||
               (with_marker && !last_cycle.halted)) begin
            if (!pending && put < count+int'(with_marker) &&
                (timeout < block_for || $urandom_range(3,0)!=0)) begin
                pending=1;
                data=$urandom;
                if (put==0) data=0;
                if (put==1) data='1;
                if (with_marker) data=(put==count) ? 32'h100 : (data & 32'hff);
            end
            take=(timeout>=block_for) && ($urandom_range(3,0)==0);
            tick(.send(pending),.value(data),.take(take));
            if (last_cycle.accepted) begin
                pending=0;
                put++;
            end
            if (last_cycle.delivered) got++;
            timeout++;
            if (timeout>40000) `uvm_fatal("TIMEOUT",$sformatf("put=%0d got=%0d",put,got))
        end
        repeat (4) begin
            tick(.take(1));
            if (last_cycle.delivered) `uvm_fatal("EXTRA","Unexpected trailing word")
        end
        if (got!=replies) `uvm_fatal("COUNT","Wrong number of RX transfers")
        tick(0);
    endtask

    task timed_gpio(bit nonzero, bit [1:0] idx);
        insn_t prog[$];
        bit [7:0] pins = nonzero ? 8'h40 : 8'h00;
        // Host word -> masked OUT, WAIT, WAITPIN 7 HIGH, IN next reg from pin 6,
        // BZ skips INC, then return the selected register. Stall RX until HALT.
        // Negative test keeps the length and PUSH but omits DIR for one bin.
        if ($test$plusargs("GPIO_LOOKALIKE") && nonzero && idx==3)
            prog.push_back(16'h0000);
        else
            prog.push_back(16'h4e1e);
        prog.push_back({5'b10000,idx,9'b0});
        prog.push_back({5'b00111,idx,8'h0f,1'b0});
        prog.push_back({4'h5,7'b0,p.wait_n});
        prog.push_back(16'h6f00);
        prog.push_back({5'b00110,idx ^ 2'd1,8'h40,1'b0});
        prog.push_back(16'h7408);
        prog.push_back({4'h2,idx,2'b0,4'h7,4'b0});
        prog.push_back({5'b10001,idx,9'b0});
        prog.push_back(16'h0200);
        load_image(prog);
        tick(.send(1),.value(p.payload));
        repeat (int'(p.wait_n)+int'(p.reset_at)) tick(.pins(pins));
        repeat (10) tick(.pins(pins|8'h80));
        if (!last_cycle.halted) `uvm_fatal("GPIO","Expected HALT before drain")
        tick(.take(1));
        if (!last_cycle.delivered) `uvm_fatal("GPIO","Missing post-HALT result")
        tick(0);
    endtask

    task cancel_transfer(bit global_reset);
        bit declared = !(fixture==SPI && $test$plusargs("UNPLANNED_STOP"));
        // Reset while run remains high separates it from the stop path.
        // The I2C target is still holding SCL low on this edge.
        tick(.run(global_reset),.reset(global_reset),.take(1),
             .pins(fixture==I2C ? 8'h02 : 0),.cancel_frame(declared));
        if (last_cycle.oe!=0 || last_cycle.delivered || last_cycle.halted)
            `uvm_fatal("CANCEL","Engine did not release outputs and flush the transfer")
    endtask

    task i2c_frame(bit ack, int stretch, word_t data, bit interrupt_frame=0,
                   bit global_reset=0, bit flip_ack=0);
        bit [7:0] external_pins;
        bit was_low=0, sent=0;
        int falls=0, held=0, received=0;
        tick(0);
        for (int i=0;i<12000;i++) begin
            if (!was_low && last_cycle.oe[0]) falls++;
            was_low=last_cycle.oe[0];
            external_pins=8'h03;
            if (falls==3 && !was_low && held<stretch) begin
                external_pins[0]=0;
                held++;
            end
            if (falls==9 && ack) external_pins[1]=0;
            if (falls==9 && flip_ack) external_pins[1]=!external_pins[1];
            tick(.send(!sent),.value(data),.take(1),.pins(external_pins),
                 .expect_ack(ack),.expect_stretch(stretch[7:0]));
            if (last_cycle.accepted) sent=1;
            if (last_cycle.delivered) received++;
            if (interrupt_frame && held==3) begin
                if (!sent || received!=0) `uvm_fatal("I2C","Invalid interrupted transfer")
                cancel_transfer(global_reset);
                return;
            end
            if (last_cycle.halted) break;
        end
        if (interrupt_frame || !sent || !last_cycle.halted || received!=1 || held!=stretch)
            `uvm_fatal("I2C","Bus did not complete with the requested stretch and response")
        tick(0);
    endtask

    task send_word(word_t data);
        repeat (12000) begin
            tick(.send(1),.value(data));
            if (last_cycle.accepted) return;
        end
        `uvm_fatal("TIMEOUT","Protocol TX never accepted")
    endtask

    task interrupt_serial(bit global_reset);
        bit prior_high;
        int rises=0;
        send_word(32'ha5);
        send_word(32'hee); // queued behind the aborted byte, must be discarded
        repeat (200) begin
            prior_high=last_cycle.gpio_out[0];
            tick();
            if (fixture==SPI && !prior_high && last_cycle.gpio_out[0]) begin
                rises++;
                if (rises==3) begin
                    cancel_transfer(global_reset);
                    return;
                end
            end
            if (fixture==UART && prior_high && !last_cycle.gpio_out[0]) begin
                // Stop halfway through data bit 2, or deliberately too early.
                if (!$test$plusargs("EARLY_UART")) repeat (3*868+434) tick();
                cancel_transfer(global_reset);
                return;
            end
        end
        `uvm_fatal("TIMEOUT","No serial frame to interrupt")
    endtask

    task recovery_case(fixture_t kind, string program_name, bit global_reset);
        int got=0;
        word_t fresh=global_reset ? 32'h3c : 32'h53;
        fixture=kind;
        firmware(program_name);
        if (kind==I2C) i2c_frame(1,9,32'ha5,1,global_reset);
        else interrupt_serial(global_reset);
        if (global_reset) begin
            // No valid image. A run request must leave the engine inert.
            repeat (2) tick(.take(1),.pins(8'h03));
            firmware(program_name);
        end
        // Stop retains the program. No load is allowed on that path.
        if (kind==I2C) begin
            i2c_frame(global_reset,global_reset ? 2 : 7,fresh,
                      .flip_ack($test$plusargs("WRONG_ACK")!=0));
        end else begin
            send_word(fresh);
            send_word(32'h100);
            repeat (12000) begin
                tick(.take(1));
                if (last_cycle.delivered) got++;
                if (last_cycle.halted) break;
            end
            if (!last_cycle.halted || got!=int'(kind==SPI))
                `uvm_fatal("RECOVERY","Missing HALT or incorrect response count")
            tick(0);
        end
    endtask

    task body();
        insn_t echo_prog[$];
        fixture=DIRECT;
        loader_cases();
        raw_decode();
        for (int i=0;i<4;i++) begin
            plan();
            echo_prog.delete();
            echo_prog.push_back({5'b10000,p.idx,9'b0});
            echo_prog.push_back({5'b10001,p.idx,9'b0});
            echo_prog.push_back(16'h7000);
            load_image(echo_prog);
            if (i==0) interrupt_echo(0);
            if (i==1) begin
                interrupt_echo(1);
                load_image(echo_prog);
            end
            repeat (4) tick();
            stream(int'(p.length),int'(p.block_for),int'(p.length),0);
        end
        for (int i=0;i<8;i++) begin
            plan();
            timed_gpio(i[2],i[1:0]);
        end
        firmware("spi");
        fixture=SPI;
        stream(8,1030,8,1);
        firmware("i2c");
        fixture=I2C;
        plan();
        i2c_frame(1,5,p.payload & 32'hff);
        plan();
        i2c_frame(0,0,p.payload & 32'hff);
        firmware("uart");
        fixture=UART;
        stream(3,0,0,1);
        for (int mode=0;mode<2;mode++) begin
            recovery_case(SPI,"spi",mode[0]);
            recovery_case(UART,"uart",mode[0]);
            recovery_case(I2C,"i2c",mode[0]);
        end
    endtask
endclass
