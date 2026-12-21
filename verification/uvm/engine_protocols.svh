// Independent end-to-end checks. Expected bytes come only from accepted host
// traffic. No instruction decoding, scoreboard predictions or DUT internals.
class pin_checker extends uvm_subscriber #(observation);
    `uvm_component_utils(pin_checker)
    typedef bit [7:0] octet_t;
    octet_t pending[$];
    word_t replies[$];
    int cycles, spi_frames, uart_frames, i2c_frames, markers, responses;
    int spi_edges, edge_time, uart_elapsed, scl_rises, scl_falls, last_scl, stretch;
    bit [7:0] previous, spi_out, spi_in, i2c_byte;
    bit [9:0] uart_bits;
    bit [1:0] old_bus = 2'b11;
    bit selected, sending, started, nack;
    fixture_t active_fixture;
    bit expected_ack;
    int expected_stretch;
    bit [2:0] response_bins;
    bit [5:0] cancelled, recovered;
    bit recovering, needs_reload;
    fixture_t resume_fixture;
    int slot, frames_before, replies_before;
    int queued;
    function new(string name, uvm_component parent); super.new(name,parent); endfunction

    function void require_pin(bit ok, string reason);
        if (!ok)
            `uvm_fatal("PINS",$sformatf("edge %0d: %s",cycles,reason))
    endfunction

    function void check_spi(observation t);
        bit cs_active = t.oe[1] && !t.gpio_out[1];
        bit sclk = t.gpio_out[0];
        if (cs_active) require_pin(t.oe==8'h83,"SPI direction");
        if (cs_active && !selected) begin
            require_pin(!sclk && pending.size()>0,"Unexpected SPI select");
            spi_edges=0;
            spi_in=0;
            spi_out=0;
        end
        if (sclk || previous[0])
            require_pin(t.gpio_out[7]==previous[7],"MOSI changed during high clock");
        if (sclk!=previous[0]) begin
            require_pin(cs_active && selected,"SCLK edge outside selected frame");
            if (spi_edges>0) require_pin(cycles-edge_time==10,"SPI half-period");
            edge_time=cycles;
            spi_edges++;
            if (sclk) begin
                spi_out={spi_out[6:0],t.gpio_out[7]};
                spi_in={spi_in[6:0],t.pins[2]};
            end
        end
        if (selected && !cs_active) begin
            require_pin(spi_edges==16 && !sclk && t.oe==8'h83,"SPI frame length or idle");
            require_pin(spi_out==pending[0],"SPI MOSI byte differs from host");
            require_pin(spi_in==~spi_out,"SPI MISO differs from inverted MOSI");
            void'(pending.pop_front());
            replies.push_back({24'd0,spi_in});
            spi_frames++;
        end
        selected=cs_active;
    endfunction

    function void check_uart(observation t);
        if (!sending && previous[0] && !t.gpio_out[0]) begin
            require_pin(pending.size()>0,"Spurious UART start");
            uart_bits={1'b1,pending[0],1'b0};
            void'(pending.pop_front());
            uart_elapsed=0;
            sending=1;
        end
        if (sending) begin
            require_pin(t.oe==8'h01 && t.gpio_out[0]==uart_bits[uart_elapsed/868],
                        "UART 8N1 slot data, timing or drive");
            uart_elapsed++;
            if (uart_elapsed==8680) begin
                uart_frames++;
                sending=0;
            end
        end else if (t.oe[0]) require_pin(t.gpio_out[0],"UART idle");
    endfunction

    function void check_i2c(observation t);
        bit scl=t.pins[0], sda=t.pins[1];
        bit [1:0] bus_now=t.pins[1:0];
        require_pin((t.oe & t.gpio_out & 8'h03)==0,"I2C actively drove high");
        if (scl && old_bus[0] && old_bus[1]!=sda) begin
            if (!sda) begin
                require_pin(!started && pending.size()==1,"Unexpected START");
                started=1;
                scl_rises=0;
                scl_falls=0;
                stretch=0;
                i2c_byte=0;
                last_scl=cycles;
            end else begin
                require_pin(started && scl_rises==10 && scl_falls==10 &&
                            cycles-last_scl==500 && t.prior_oe[1:0]==0,"Bad STOP");
                require_pin(i2c_byte==pending[0],"I2C byte differs from host");
                require_pin(nack==!expected_ack,"I2C target response disagrees with plan");
                require_pin(stretch==expected_stretch,"I2C stretch disagrees with plan");
                if (!nack && stretch>0) response_bins[0]=1;
                if (nack && stretch==0) response_bins[1]=1;
                if (nack && stretch>0) response_bins[2]=1;
                void'(pending.pop_front());
                replies.push_back(nack ? 32'd2 : 32'd0);
                i2c_frames++;
                started=0;
            end
        end
        if (old_bus[0] && !scl) begin
            require_pin(started && cycles-last_scl==500,"I2C START hold or SCL high time");
            last_scl=cycles;
            scl_falls++;
        end
        if (!scl && !t.prior_oe[0]) begin
            require_pin(started && scl_falls==3,"Unexpected SCL stretch");
            stretch++;
        end
        if (!old_bus[0] && scl) begin
            scl_rises++;
            require_pin(started && scl_rises==scl_falls && scl_rises<=10 &&
                        cycles-last_scl==500+(scl_rises==3 ? stretch : 0),"I2C low time");
            last_scl=cycles;
            if (scl_rises<=8) i2c_byte={i2c_byte[6:0],sda};
            else if (scl_rises==9) begin
                require_pin(!t.prior_oe[1],"Master drove SDA during ACK");
                nack=sda;
            end else require_pin(!sda,"Missing low SDA before STOP");
        end
        old_bus=bus_now;
    endfunction

    function void check_idle();
        require_pin(!selected && !sending && !started && pending.size()==0 && replies.size()==0,
                    "Truncated frame or undelivered host data");
    endfunction

    // Cancellation is an explicit test intent, never inferred from a broken
    // frame. Require the designated serial phase and the real control edge.
    function void cancel(observation t);
        bit stop_edge=!t.d.run && !t.d.reset;
        bit reset_edge=t.d.run && t.d.reset;
        require_pin(!recovering && active_fixture!=DIRECT && t.d.fixture==active_fixture &&
                    (stop_edge || reset_edge) && !t.d.load_valid,"Invalid cancellation edge");
        require_pin(!t.tx_ready && !t.rx_valid && t.oe==0 && t.gpio_out==0 && !t.halted &&
                    !t.fault && t.pc==0 && t.tx_level==0 && t.rx_level==0 && replies.size()==0,
                    "Abort did not flush engine");
        require_pin(t.image_valid==!t.d.reset && ((t.words==0)==t.d.reset),
                    "Incorrect image disposition");
        case (active_fixture)
            SPI: require_pin(selected && previous[0] && t.prior_oe==8'h83 && spi_edges==5 && queued==1 &&
                             pending.size()==2,"SPI interruption missed third rising edge");
            UART: require_pin(sending && t.prior_oe==1 && uart_elapsed==3*868+435 && queued==1 &&
                              pending.size()==1,"UART interruption missed data bit 2");
            I2C: require_pin(started && scl_falls==3 && scl_rises==2 && stretch==3 &&
                             !t.prior_oe[0] && !t.pins[0] && pending.size()==1,
                             "I2C interruption missed active stretch");
            default: require_pin(0,"Invalid interruption fixture");
        endcase
        slot=2*(int'(active_fixture)-1)+int'(t.d.reset);
        require_pin(!cancelled[slot],"Duplicate abort case");
        cancelled[slot]=1;
        recovering=1;
        needs_reload=t.d.reset;
        resume_fixture=active_fixture;
        frames_before=spi_frames+uart_frames+i2c_frames;
        replies_before=responses;
        `uvm_info("ABORT",$sformatf("edge=%0d %s %s queued=%0d",cycles,
                  active_fixture.name(),t.d.reset ? "reset" : "stop",queued),UVM_LOW)
        pending.delete();
        selected=0;
        sending=0;
        started=0;
        active_fixture=DIRECT;
        previous=0;
        old_bus=2'b11;
    endfunction

    function void write(observation t);
        cycles++;
        if (t.d.cancel_frame) begin
            cancel(t);
            return;
        end
        if (recovering) begin
            require_pin(!t.d.reset && t.d.fixture==resume_fixture,"Unexpected recovery control");
            if (!needs_reload) require_pin(!t.d.load_valid,"Stop recovery reloaded firmware");
            if (t.d.run && !t.image_valid) begin
                require_pin(needs_reload && t.oe==0 && !t.tx_ready && !t.rx_valid && t.pc==0,
                            "Engine ran without a valid image");
                return;
            end
        end
        if (t.d.reset || !t.d.run || t.d.fixture==DIRECT) begin
            if (active_fixture!=DIRECT) begin
                check_idle();
                if (recovering) begin
                    require_pin(spi_frames+uart_frames+i2c_frames==frames_before+1 &&
                                responses==replies_before+int'(resume_fixture!=UART),
                                "Recovery frame or reply missing");
                    recovered[slot]=1;
                    recovering=0;
                    `uvm_info("RESUME",$sformatf("edge=%0d %s completed",cycles,
                              resume_fixture.name()),UVM_LOW)
                end
            end
            active_fixture=DIRECT;
            previous=0;
            old_bus=2'b11;
            return;
        end
        require_pin(active_fixture==DIRECT || active_fixture==t.d.fixture,"Changed fixture while running");
        active_fixture=t.d.fixture;
        queued=int'(t.tx_level);
        if (t.d.tx_valid && t.tx_ready) begin
            if (t.d.tx_data==32'h100 && t.d.fixture!=I2C) markers++;
            else begin
                require_pin(t.d.tx_data<=255,"Non-byte protocol payload");
                if (t.d.fixture==I2C) begin
                    require_pin(pending.size()==0,"Overlapping I2C requests");
                    expected_ack=t.d.expect_ack;
                    expected_stretch=int'(t.d.expect_stretch);
                end
                if (recovering)
                    require_pin(t.d.tx_data==(needs_reload ? 32'h3c : 32'h53),
                                "Unexpected recovery payload");
                pending.push_back(t.d.tx_data[7:0]);
            end
        end
        if (t.rx_valid && t.d.rx_ready) begin
            require_pin(replies.size()>0 && t.rx_data==replies[0],"Wrong host protocol response");
            void'(replies.pop_front());
            responses++;
        end
        case (t.d.fixture)
            SPI: check_spi(t);
            UART: check_uart(t);
            I2C: check_i2c(t);
            default: require_pin(0,"Unknown fixture");
        endcase
        previous=t.gpio_out;
    endfunction

    function void check_goals();
        check_idle();
        `uvm_info("PROTOCOLS",$sformatf("SPI=%0d UART=%0d I2C=%0d replies=%0d markers=%0d",
            spi_frames,uart_frames,i2c_frames,responses,markers),UVM_LOW)
        require_pin(spi_frames==10 && uart_frames==5 && i2c_frames==4 &&
                    responses==14 && markers==6,"Protocol coverage incomplete");
        require_pin(&response_bins,"Missing I2C ACK/stretch combination");
        require_pin(!recovering && (&cancelled) && (&recovered),"Abort coverage incomplete");
        `uvm_info("RECOVERY",$sformatf("cancelled=%02h recovered=%02h",cancelled,recovered),UVM_LOW)
    endfunction
endclass
