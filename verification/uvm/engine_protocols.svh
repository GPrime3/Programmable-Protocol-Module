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
                require_pin((i2c_frames==0 && !nack && stretch==5) ||
                            (i2c_frames==1 && nack && stretch==0),"I2C ACK/stretch scenario");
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

    function void write(observation t);
        cycles++;
        if (t.d.reset || !t.d.run || t.d.fixture==DIRECT) begin
            if (active_fixture!=DIRECT) check_idle();
            active_fixture=DIRECT;
            previous=0;
            old_bus=2'b11;
            return;
        end
        require_pin(active_fixture==DIRECT || active_fixture==t.d.fixture,"Changed fixture while running");
        active_fixture=t.d.fixture;
        if (t.d.tx_valid && t.tx_ready) begin
            if (t.d.tx_data==32'h100 && t.d.fixture!=I2C) markers++;
            else begin
                require_pin(t.d.tx_data<=255,"Non-byte protocol payload");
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
        require_pin(spi_frames==8 && uart_frames==3 && i2c_frames==2 &&
                    responses==10 && markers==2,"Protocol coverage incomplete");
    endfunction
endclass
