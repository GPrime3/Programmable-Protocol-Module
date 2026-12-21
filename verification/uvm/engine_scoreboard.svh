// A port-only predictor. It reconstructs instruction memory from handshakes,
// uses unbounded SV queues with explicit capacity, and tracks time to retirement.
class engine_scoreboard extends uvm_subscriber #(observation);
    `uvm_component_utils(engine_scoreboard)
    insn_t image[$];
    word_t tx[$], rx[$], r[4];
    bit committed, overflowed, stopped, z, branch_zero;
    bit [7:0] pc, out_latch, enables;
    int delay_left;
    int cycles, sent, received, pull_stalls, push_stalls, waits, pin_stalls;
    int replace_tx, replace_rx, drain, blocked_load, early_run, reset_busy, stop_busy;
    int overflow_hit, trap_hit, top_addr;
    bit [8:0] op_seen;
    bit [3:0] pull_regs, push_regs, cond_seen;
    bit [4:0] tx_bins, rx_bins;
    bit [7:0] gpio_cross;
    bit held_tx, held_rx, held_load;
    word_t old_tx, old_rx;
    bit [16:0] old_load;
    function new(string name, uvm_component parent); super.new(name,parent); endfunction

    function void expect_value(string field, logic [31:0] actual, bit [31:0] predicted);
        if (actual!==predicted)
            `uvm_fatal("MISMATCH",$sformatf("edge %0d pc=%02h %s expected %08h got %08h",
                                          cycles,pc,field,predicted,actual))
    endfunction

    // Raw loader words may have noncanonical padding. Unknown functions
    // stall the core while the host can still interact with the queues.
    function bit reserved(insn_t w);
        case (w[15:12])
            0: return w[11:9] > 1;
            2: return w[7:4] > 10;
            6: return w[7:6] != 0;
            7: return w[11:10] == 3;
            default: return w[15:12] > 8;
        endcase
    endfunction

    // Match the accepted firmware at PUSH. A different program of the
    // same length must not claim this cross. Ignore trailing words.
    function bit timed_gpio_push(bit [1:0] idx);
        if (pc != 8 || image.size() < 10) return 0;
        return image[0] == 16'h4e1e &&
               image[1] == {5'b10000,idx,9'b0} &&
               image[2] == {5'b00111,idx,8'h0f,1'b0} &&
               image[3][15:12] == 4'h5 && image[3][11:0] inside {[2:16]} &&
               image[4] == 16'h6f00 &&
               image[5] == {5'b00110,idx ^ 2'd1,8'h40,1'b0} &&
               image[6] == 16'h7408 &&
               image[7] == {4'h2,idx,2'b0,4'h7,4'b0} &&
               image[8] == {5'b10001,idx,9'b0} &&
               image[9] == 16'h0200;
    endfunction

    function void execute(insn_t w, observation t);
        bit [1:0] d=w[11:10], s=w[9:8], io=w[10:9];
        bit [7:0] mask=w[8:1], next_pc=pc+8'd1;
        bit take;
        if (reserved(w)) return;
        op_seen[w[15:12]]=1;
        if (pc==255) top_addr++;
        case (w[15:12])
            0: if (w[11:9]==1) begin stopped=1; next_pc=pc; end
            1: r[d]=32'(w[9:0]);
            2: begin
                case (w[7:4])
                    0: r[d]+=r[s];
                    1: r[d]-=r[s];
                    2: r[d]&=r[s];
                    3: r[d]|=r[s];
                    4: r[d]^=r[s];
                    5: z=(r[d]==r[s]);
                    6: r[d]=r[s];
                    7: r[d]++;
                    8: r[d]--;
                    9: r[d]<<=w[3:0];
                    10: r[d]>>=w[3:0];
                    default: `uvm_fatal("PROGRAM","Bad ALU function")
                endcase
                if (w[7:4]!=5) z=(r[d]==0);
            end
            3: if (w[11]) out_latch=(out_latch & ~mask) | (r[io][7:0] & mask);
               else begin r[io]=32'(t.pins & mask); z=(r[io]==0); end
            4: case (d)
                0: out_latch|=mask;
                1: out_latch&=~mask;
                2: out_latch^=mask;
                3: enables=w[9] ? enables|mask : enables & ~mask;
            endcase
            5: begin
                if (delay_left==0) delay_left=(w[11:0]==0) ? 1 : int'(w[11:0]);
                delay_left--;
                if (delay_left>0) begin next_pc=pc; waits++; end
            end
            6: if (t.pins[w[11:9]]!=w[8]) begin next_pc=pc; pin_stalls++; end
            7: begin
                take=(d==0 || (d==1 && z) || (d==2 && !z));
                if (d==1) branch_zero=z;
                if (d==1 || d==2) cond_seen[{d[1],take}]=1;
                if (take) next_pc=w[7:0];
            end
            8: if (w[11]) begin
                if (rx.size()==DEPTH) begin next_pc=pc; push_stalls++; end
                else begin
                    rx.push_back(r[io]);
                    push_regs[io]=1;
                    // The timed GPIO program branches on the masked input. INC
                    // can subsequently change Z, so use the saved branch result.
                    if (t.d.fixture==DIRECT && timed_gpio_push(io))
                        gpio_cross[{branch_zero,io}]=1;
                end
            end else begin
                if (tx.size()==0) begin next_pc=pc; pull_stalls++; end
                else begin r[io]=tx.pop_front(); pull_regs[io]=1; end
            end
            default: `uvm_fatal("PROGRAM","Unknown instruction")
        endcase
        pc=next_pc;
    endfunction

    virtual function void write(observation t);
        bit active, load_ok, tx_ok, rx_ok, fault, can_pop;
        insn_t ins;
        int ntx,nrx;
        cycles++;
        active=t.d.run && !t.d.reset && committed;
        load_ok=!t.d.reset && !t.d.run && !overflowed;
        ntx=tx.size();
        nrx=rx.size();
        ins=int'(pc)<image.size() ? image[pc] : 16'h0200;
        can_pop=active && !stopped && ins[15:11]==5'b10000 && ntx>0;
        tx_ok=active && !stopped && ins[15:9]!=7'd1 && (ntx<DEPTH || can_pop);
        rx_ok=active && nrx!=0;
        expect_value("load_ready",32'(t.load_ready),32'(load_ok));
        // Check the pre-edge pad enables before a synchronous flush can hide them.
        if (committed && int'(pc)>=image.size())
            expect_value("OE while out of bounds",32'(t.prior_oe),0);
        expect_value("tx_ready",32'(t.tx_ready),32'(tx_ok));
        expect_value("rx_valid",32'(t.rx_valid),32'(rx_ok));
        if (rx_ok) expect_value("rx_data",t.rx_data,rx[0]);
        if (held_tx && active && (!t.d.tx_valid || t.d.tx_data!=old_tx))
            `uvm_fatal("HOLD","TX changed before acceptance")
        if (held_rx && active && (!t.rx_valid || t.rx_data!==old_rx))
            `uvm_fatal("HOLD","RX changed while blocked")
        if (held_load && !t.d.reset && (!t.d.load_valid || {t.d.load_last,t.d.load_data}!=old_load))
            `uvm_fatal("HOLD","Pending instruction was withdrawn")
        held_tx=active && t.d.tx_valid && !tx_ok;
        held_rx=rx_ok && !t.d.rx_ready;
        held_load=!t.d.reset && t.d.load_valid && !load_ok;
        old_tx=t.d.tx_data;
        old_rx=t.rx_data;
        old_load={t.d.load_last,t.d.load_data};
        if (t.d.run && t.d.load_valid && !load_ok) blocked_load++;
        if (t.d.run && !committed && image.size()!=0 && !t.d.reset) early_run++;
        if (t.d.reset) begin
            image.delete();
            committed=0;
            overflowed=0;
        end else if (load_ok && t.d.load_valid) begin
            if (committed) image.delete();
            image.push_back(t.d.load_data);
            committed=t.d.load_last;
            overflowed=(image.size()==256 && !committed);
        end
        if (!active) begin
            if (ntx==DEPTH && nrx==DEPTH) begin
                if (t.d.reset) reset_busy++; else stop_busy++;
            end
            tx.delete();
            rx.delete();
            pc=0; z=0; branch_zero=0; stopped=0; delay_left=0; out_latch=0; enables=0;
            foreach (r[i]) r[i]=0;
        end else begin
            // An RX dequeue frees space for this edge. New TX arrives after PULL.
            if (rx_ok && t.d.rx_ready) begin
                if (stopped) drain++;
                if (nrx==DEPTH && !stopped && ins[15:11]==5'b10001) replace_rx++;
                void'(rx.pop_front());
                received++;
            end
            if (!stopped) execute(ins,t);
            if (tx_ok && t.d.tx_valid) begin
                if (ntx==DEPTH) replace_tx++;
                tx.push_back(t.d.tx_data);
                sent++;
            end
        end
        fault=overflowed || (active && int'(pc)>=image.size());
        if (overflowed) overflow_hit++;
        if (fault && !overflowed) trap_hit++;
        expect_value("image_valid",32'(t.image_valid),32'(committed));
        expect_value("image_words",32'(t.words),image.size());
        expect_value("fault",32'(t.fault),32'(fault));
        expect_value("PC",32'(t.pc),32'(pc));
        expect_value("HALT",32'(t.halted),32'(stopped));
        expect_value("GPIO",32'(t.gpio_out),32'(out_latch));
        expect_value("OE",32'(t.oe),fault ? 32'd0 : 32'(enables));
        expect_value("TX level",32'(t.tx_level),tx.size());
        expect_value("RX level",32'(t.rx_level),rx.size());
        tx_bins[t.tx_level]=1;
        rx_bins[t.rx_level]=1;
    endfunction

    function void check_goals();
        `uvm_info("CONTROL",$sformatf("opcode=%03h branch=%01h GPIO(Z x register)=%02h WAIT holds=%0d WAITPIN holds=%0d",
            op_seen,cond_seen,gpio_cross,waits,pin_stalls),UVM_LOW)
        `uvm_info("FIFO",$sformatf("levels TX/RX=%02h/%02h stalls PULL/PUSH=%0d/%0d full replacements=%0d/%0d post-HALT=%0d",
            tx_bins,rx_bins,pull_stalls,push_stalls,replace_tx,replace_rx,drain),UVM_LOW)
        `uvm_info("LOADER",$sformatf("live block=%0d partial=%0d overflow=%0d bounds fault=%0d PC255=%0d full reset/stop=%0d/%0d",
            blocked_load,early_run,overflow_hit,trap_hit,top_addr,reset_busy,stop_busy),UVM_LOW)
        if (!(&gpio_cross))
            `uvm_fatal("GPIO_CROSS","Missing timed GPIO branch/register combination")
        if (!(&op_seen) || !(&cond_seen) || !(&pull_regs) || !(&push_regs) ||
            !(&tx_bins) || !(&rx_bins) || waits==0 || pin_stalls==0 || pull_stalls==0 ||
            push_stalls==0 || replace_tx==0 || replace_rx==0 || drain<8 || blocked_load==0 ||
            early_run==0 || overflow_hit==0 || trap_hit==0 || top_addr==0 ||
            reset_busy==0 || stop_busy==0 || tx.size()!=0 || rx.size()!=0)
            `uvm_fatal("GOALS","Missing engine coverage or undrained queue")
    endfunction
endclass
