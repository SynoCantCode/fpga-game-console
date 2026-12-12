`timescale 1ns/1ps
// i2c_master_tb.v (2026-12-05): i2c_master.v on a real-looking bus. The bus has pull-ups (a wire is 0 if anyone pulls
// it low, else 1) and three parties pull it: the master, a pretend DS3231 (address 0x68, 19 registers, pointer that
// counts up) and a pretend MCP23017 (address 0x20, 8 registers) that can stretch SCL. The slaves are written
// separately from the master, as plain event-driven code (they watch the wires, they do not share its states).
// Checks:
//   1. after reset: DIVIDER = 200, STATUS idle. Scan of addresses 0x08 - 0x77: only 0x68 and 0x20 ACK (STATUS bit 1 = 0)
//   2. write pointer 0, repeated start, read 7 bytes with ACK x 6 + NACK: the bytes are the DS3231's registers 0 - 6
//   3. write 3 bytes into registers 5 - 7, read them back (and look inside the slave); the pointer ran on by itself
//   4. clock stretching: the MCP23017 holds SCL low; the step waits (it takes longer) and the data is still right
//   5. SCL stuck low: STATUS bit 2 (error) after the timeout, both wires let go, and the next step works
//   6. SDA never moves while SCL is high except for START (falling) and STOP (rising); the outputs are never X
//      (the module only has pull-low outputs, so it cannot drive high)
//   7. DIVIDER = 50 (400 kHz): same reads and writes work, and a byte takes about a quarter of the time
//   Also: a CONTROL write while busy is ignored.
module i2c_master_tb;
    reg clk = 0; always #6.25 clk = !clk;     //80 MHz
    reg reset = 1, write = 0, read = 0;
    reg [15:0] offset = 0; reg [31:0] wdata = 0;
    wire [31:0] rdata;
    wire m_sda_pull, m_scl_pull;

    //===== The bus =====
    wire s1_sda_pull, s1_scl_pull, s2_sda_pull, s2_scl_pull;
    reg stuck_scl = 0;                       //the testbench holds SCL low (a broken part)
    reg stretch_en = 0;                      //the MCP23017 stretches SCL after every falling edge
    wire sda_bus = ~(m_sda_pull | s1_sda_pull | s2_sda_pull);
    wire scl_bus = ~(m_scl_pull | s1_scl_pull | s2_scl_pull | stuck_scl);

    localparam TIMEOUT = 8000;               //clocks (100 us) instead of 4 ms, so the stuck test is short

    i2c_master #(.TIMEOUT_CLOCKS(TIMEOUT)) dut (.clk(clk), .reset(reset), .write(write), .read(read), .offset(offset),
        .wdata(wdata), .rdata(rdata), .sda_pull_low(m_sda_pull), .scl_pull_low(m_scl_pull),
        .sda_in(sda_bus), .scl_in(scl_bus));

    i2c_slave_model #(.ADDR(7'h68), .NREGS(19), .SEED(5), .STRETCH_NS(0)) rtc (
        .scl(scl_bus), .sda(sda_bus), .stretch_en(1'b0), .sda_pull(s1_sda_pull), .scl_pull(s1_scl_pull));
    i2c_slave_model #(.ADDR(7'h20), .NREGS(8), .SEED(160), .STRETCH_NS(12000)) expander (
        .scl(scl_bus), .sda(sda_bus), .stretch_en(stretch_en), .sda_pull(s2_sda_pull), .scl_pull(s2_scl_pull));

    //===== Checking =====
    integer bad = 0, checks = 0;
    task check(input [31:0] got, input [31:0] want, input [8*40-1:0] what); begin
        checks = checks + 1;
        if (got !== want) begin bad = bad + 1; if (bad < 20) $display("WRONG %0s: got %h, want %h", what, got, want); end
    end endtask

    //===== Register port, as the hub drives it =====
    reg [31:0] got;
    task put(input [15:0] o, input [31:0] v); begin
        @(negedge clk); write = 1; offset = o; wdata = v; @(negedge clk); write = 0;
    end endtask
    task get(input [15:0] o, output [31:0] v); begin
        @(negedge clk); read = 1; offset = o; @(negedge clk); read = 0; v = rdata;
    end endtask

    //===== One step: write CONTROL, then watch STATUS until busy clears =====
    localparam CONTROL = 16'h00, DATA = 16'h04, STATUS = 16'h08, DIVIDER = 16'h0C;
    localparam C_START = 8'h01, C_STOP = 8'h02, C_WRITE = 8'h03, C_READ_NACK = 8'h04, C_READ_ACK = 8'h0C;
    reg [2:0] cur_op = 0;                    //which step is running (the SDA checker needs it)
    time step_start, step_ns;
    integer polls;
    task step(input [7:0] cmd); begin
        cur_op = cmd[2:0];
        put(CONTROL, cmd);
        step_start = $time;
        got = 32'd1; polls = 0;
        while (got[0] && polls < 100000) begin
            repeat (8) @(negedge clk);
            get(STATUS, got); polls = polls + 1;
        end
        step_ns = $time - step_start;
        cur_op = 0;
        check(got[0], 1'b0, "step ended (not busy)");
    end endtask

    // a write step: byte b, then the ACK is in the STATUS read that ended the step
    task write_byte(input [7:0] b); begin
        put(DATA, {24'd0, b}); step(C_WRITE);
    end endtask
    // a read step: byte comes back in DATA
    task read_byte(input more, output [7:0] b); begin
        step(more ? C_READ_ACK : C_READ_NACK);
        get(DATA, got); b = got[7:0];
    end endtask

    // does the device at addr answer? START, address + write, look at nack, STOP
    reg last_nack;
    task probe(input [6:0] addr); begin
        step(C_START); write_byte({addr, 1'b0});
        get(STATUS, got); last_nack = got[1];
        step(C_STOP);
    end endtask

    // read n registers from addr, starting at register ptr, into rbuf
    reg [7:0] rbuf [0:31];
    integer i;
    task read_regs(input [6:0] addr, input [7:0] ptr, input integer n); begin
        step(C_START); write_byte({addr, 1'b0}); check(dut.nack, 1'b0, "read_regs: address acked");
        write_byte(ptr);
        step(C_START); write_byte({addr, 1'b1}); check(dut.nack, 1'b0, "read_regs: read address acked");
        for (i = 0; i < n; i = i + 1) read_byte(i != n - 1, rbuf[i]);
        step(C_STOP);
    end endtask

    // write bytes wbuf[0 .. n-1] into addr, starting at register ptr
    reg [7:0] wbuf [0:31];
    task write_regs(input [6:0] addr, input [7:0] ptr, input integer n); begin
        step(C_START); write_byte({addr, 1'b0}); check(dut.nack, 1'b0, "write_regs: address acked");
        write_byte(ptr);
        for (i = 0; i < n; i = i + 1) begin write_byte(wbuf[i]); check(dut.nack, 1'b0, "write_regs: byte acked"); end
        step(C_STOP);
    end endtask

    //===== 6. The wire checkers =====
    // SDA moves while SCL is high: only a START (SDA falling) in a START step or a STOP (SDA rising) in a STOP step.
    integer sda_moves_high = 0;
    always @(sda_bus) begin
        if (scl_bus === 1'b1 && $time > 100) begin
            if (!((sda_bus === 1'b0 && cur_op == 3'd1) || (sda_bus === 1'b1 && cur_op == 3'd2))) begin
                sda_moves_high = sda_moves_high + 1;
                if (sda_moves_high < 5) $display("WRONG: SDA moved to %b while SCL was high at %0t (step %0d)", sda_bus, $time, cur_op);
            end
        end
    end
    // the controller's outputs are always a clean 0 or 1 (and they are only "pull low": it cannot drive high)
    integer x_outputs = 0;
    always @(posedge clk) if (!reset && ((m_sda_pull !== 1'b0 && m_sda_pull !== 1'b1) || (m_scl_pull !== 1'b0 && m_scl_pull !== 1'b1)))
        x_outputs = x_outputs + 1;

    integer n_acks, a;
    reg [7:0] first_byte;
    time t_normal, t_stretched, t_100k, t_400k;

    initial begin
        repeat (4) @(negedge clk); reset = 0; repeat (4) @(negedge clk);

        //===== 1. reset values and the scan =====
        get(DIVIDER, got); check(got, 32'd200, "DIVIDER after reset");
        get(STATUS, got);  check(got, 32'h18, "STATUS after reset (idle, SDA 1, SCL 1)");
        get(DATA, got);    check(got, 32'd0, "DATA after reset");
        put(DIVIDER, 32'd200); get(DIVIDER, got); check(got, 32'd200, "DIVIDER read back");
        n_acks = 0;
        for (a = 8'h08; a <= 8'h77; a = a + 1) begin
            probe(a[6:0]);
            if (!last_nack) n_acks = n_acks + 1;
            check(last_nack, (a == 8'h68 || a == 8'h20) ? 1'b0 : 1'b1, "scan: nack only where no device is");
        end
        check(n_acks, 32'd2, "scan: exactly 2 devices answered");
        get(STATUS, got); check(got[4:3], 2'b11, "bus idle after the scan (SDA, SCL high)");

        //===== 2. read 7 bytes from the DS3231, starting at register 0 =====
        read_regs(7'h68, 8'd0, 7);
        for (a = 0; a < 7; a = a + 1) check(rbuf[a], (a * 17 + 5) & 255, "RTC register 0 - 6");
        // the slave's pointer ran on: a read with no pointer write gives register 7 next
        step(C_START); write_byte(8'hD1); check(dut.nack, 1'b0, "RTC read address acked");
        read_byte(1'b0, first_byte); step(C_STOP);
        check(first_byte, (7 * 17 + 5) & 255, "RTC pointer kept counting");

        //===== 3. write 3 bytes into registers 5 - 7 and read them back =====
        wbuf[0] = 8'h5A; wbuf[1] = 8'hA5; wbuf[2] = 8'hC3;
        write_regs(7'h68, 8'd5, 3);
        check(rtc.mem[5], 8'h5A, "inside the RTC: register 5"); check(rtc.mem[6], 8'hA5, "inside the RTC: register 6");
        check(rtc.mem[7], 8'hC3, "inside the RTC: register 7"); check(rtc.mem[4], (4 * 17 + 5) & 255, "register 4 untouched");
        read_regs(7'h68, 8'd4, 5);
        check(rbuf[0], (4 * 17 + 5) & 255, "read back 4"); check(rbuf[1], 8'h5A, "read back 5"); check(rbuf[2], 8'hA5, "read back 6");
        check(rbuf[3], 8'hC3, "read back 7"); check(rbuf[4], (8 * 17 + 5) & 255, "read back 8");
        // the pointer wraps after the last register (18)
        read_regs(7'h68, 8'd17, 3);
        check(rbuf[0], (17 * 17 + 5) & 255, "wrap: reg 17"); check(rbuf[1], (18 * 17 + 5) & 255, "wrap: reg 18"); check(rbuf[2], 8'd5, "wrap: reg 0");

        //===== a CONTROL write while busy is ignored =====
        step(C_START);
        put(DATA, 32'hD0);
        cur_op = 3'd3; put(CONTROL, C_WRITE);          // a step: runs
        put(CONTROL, C_STOP);                         // while busy: must be ignored (a STOP would let SCL go high)
        put(DATA, 32'h00);                            // while busy: ignored too
        got = 1; polls = 0;
        while (got[0] && polls < 100000) begin repeat (8) @(negedge clk); get(STATUS, got); polls = polls + 1; end
        cur_op = 0;
        check(got[4], 1'b0, "ignored STOP: SCL still low");
        check(dut.data, 8'hD0, "DATA write while busy ignored");
        check(dut.nack, 1'b0, "the WRITE step still ran and was acked");
        step(C_STOP);

        //===== 4. clock stretching =====
        wbuf[0] = 8'h3C;
        stretch_en = 0;
        step(C_START); write_byte(8'h40); t_normal = step_ns; check(dut.nack, 1'b0, "expander acks (no stretch)"); step(C_STOP);
        stretch_en = 1;
        step(C_START); write_byte(8'h40); t_stretched = step_ns; check(dut.nack, 1'b0, "expander acks (stretching)");
        // 9 bit-cells, each stretched 12 us where the master alone would hold SCL low about 5 us: at least 50 us longer
        check((t_stretched - t_normal) >= 50000, 1'b1, "stretched step takes longer");
        $display("stretching: one byte %0d ns normal, %0d ns stretched", t_normal, t_stretched);
        write_byte(8'h02); write_byte(8'h3C); check(dut.nack, 1'b0, "stretched data byte acked");
        step(C_STOP);
        check(expander.mem[2], 8'h3C, "stretched write reached the expander");
        read_regs(7'h20, 8'd2, 3);
        check(rbuf[0], 8'h3C, "stretched read of the written byte"); check(rbuf[1], (3 * 17 + 160) & 255, "stretched read, next register");
        check(rbuf[2], (4 * 17 + 160) & 255, "stretched read, next register 2");
        stretch_en = 0;
        get(STATUS, got); check(got[2], 1'b0, "no error from stretching (shorter than the timeout)");

        //===== 5. SCL stuck low =====
        stuck_scl = 1;
        step(C_START);
        get(STATUS, got); check(got[2], 1'b1, "stuck SCL at START: error bit");
        check(m_sda_pull, 1'b0, "error: SDA let go"); check(m_scl_pull, 1'b0, "error: SCL let go");
        check(step_ns >= TIMEOUT * 12.5 && step_ns < TIMEOUT * 12.5 + 5000, 1'b1, "error comes after the timeout, not before");
        stuck_scl = 0; repeat (20) @(negedge clk);
        step(C_STOP);                                   // the next step clears the error and works
        get(STATUS, got); check(got[2], 1'b0, "error cleared by the next step"); check(got[4:3], 2'b11, "bus free again");
        probe(7'h68); check(last_nack, 1'b0, "after the error the RTC still answers");
        // stuck in the middle of a byte
        step(C_START); put(DATA, 32'hD0); stuck_scl = 1; step(C_WRITE);
        get(STATUS, got); check(got[2], 1'b1, "stuck SCL in a byte: error bit");
        check(m_sda_pull, 1'b0, "error in byte: SDA let go"); check(m_scl_pull, 1'b0, "error in byte: SCL let go");
        stuck_scl = 0; repeat (20) @(negedge clk);
        step(C_STOP); get(STATUS, got); check(got[2], 1'b0, "error cleared again");
        read_regs(7'h68, 8'd0, 2); check(rbuf[0], 8'd5, "bus works after the stuck test");

        //===== 7. 400 kHz =====
        probe(7'h68); step(C_START); write_byte(8'hD0); t_100k = step_ns; step(C_STOP);
        put(DIVIDER, 32'd50); get(DIVIDER, got); check(got, 32'd50, "DIVIDER 50");
        step(C_START); write_byte(8'hD0); t_400k = step_ns; step(C_STOP);
        $display("400 kHz: one byte %0d ns at 100 kHz, %0d ns at 400 kHz", t_100k, t_400k);
        check(t_400k * 3 < t_100k, 1'b1, "400 kHz byte is much shorter");
        check(t_400k > 20000 && t_400k < 30000, 1'b1, "400 kHz byte is about 22.5 us");
        read_regs(7'h68, 8'd0, 7);
        for (a = 0; a < 7; a = a + 1) check(rbuf[a], rtc.mem[a], "400 kHz: RTC register 0 - 6");
        wbuf[0] = 8'h11; wbuf[1] = 8'h22; wbuf[2] = 8'h33; wbuf[3] = 8'h44;
        write_regs(7'h20, 8'd1, 4);
        read_regs(7'h20, 8'd1, 4);
        for (a = 0; a < 4; a = a + 1) check(rbuf[a], wbuf[a], "400 kHz write then read back");
        probe(7'h50); check(last_nack, 1'b1, "400 kHz: missing device nacks");
        stretch_en = 1; read_regs(7'h20, 8'd1, 4);
        for (a = 0; a < 4; a = a + 1) check(rbuf[a], wbuf[a], "400 kHz with stretching");
        stretch_en = 0;

        //===== 6 (result). the wire checkers =====
        check(sda_moves_high, 32'd0, "SDA never moved while SCL high (except START/STOP)");
        check(x_outputs, 32'd0, "outputs always a clean 0 or 1");

        $display("checks %0d, wrong %0d", checks, bad);
        if (bad == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end

    // if something hangs, say so instead of running forever
    initial begin
        #400000000;
        $display("FAILED: the test ran out of time");
        $finish;
    end
endmodule

// A pretend I2C part: a register file with a pointer. It watches the two wires only (written apart from the master).
// ACKs its own address and every byte it receives. A write gives the pointer first, then data (the pointer counts up).
// A read gives the register at the pointer and counts up; it stops when the master answers NACK.
// STRETCH_NS: when stretch_en is 1 it holds SCL low that long after every falling edge.
module i2c_slave_model #(
    parameter [6:0] ADDR = 7'h68,
    parameter NREGS = 19,
    parameter SEED = 5,                      //register i starts as i x 17 + SEED (low 8 bits)
    parameter STRETCH_NS = 0
) (
    input wire scl,
    input wire sda,
    input wire stretch_en,
    output reg sda_pull,
    output reg scl_pull
);
    localparam M_IDLE = 0, M_ADDR = 1, M_WRITE = 2, M_SEND = 3;
    reg [7:0] mem [0:NREGS-1];
    integer mode, ptr, rx_cnt, tx_cnt, k;
    reg [7:0] sh;
    reg rw, got_ptr, master_acked;

    initial begin
        sda_pull = 0; scl_pull = 0; mode = M_IDLE; ptr = 0; rx_cnt = 0; tx_cnt = 0; rw = 0; got_ptr = 0; master_acked = 0; sh = 0;
        for (k = 0; k < NREGS; k = k + 1) mem[k] = (k * 17 + SEED) & 255;
    end

    // START: SDA falls while SCL is high. STOP: SDA rises while SCL is high
    always @(negedge sda) if (scl === 1'b1) begin mode = M_ADDR; rx_cnt = 0; sh = 0; end
    always @(posedge sda) if (scl === 1'b1) begin mode = M_IDLE; end

    // SCL rises: take in a bit (or hear the master's ACK of a byte we sent)
    always @(posedge scl) begin
        if (mode == M_ADDR || mode == M_WRITE) begin
            if (rx_cnt < 8) begin sh = {sh[6:0], sda}; rx_cnt = rx_cnt + 1; end
        end else if (mode == M_SEND && tx_cnt == 9) begin
            master_acked = (sda === 1'b0);
        end
    end

    // SCL falls: a moment later change SDA (a real part is not instant)
    always @(negedge scl) begin
        #40;
        case (mode)
            M_ADDR: begin
                if (rx_cnt == 8) begin
                    if (sh[7:1] == ADDR) begin rw = sh[0]; sda_pull = 1; rx_cnt = 9; end   // our address: ACK
                    else mode = M_IDLE;                                                     // not ours: stay out of it
                end else if (rx_cnt == 9) begin
                    sda_pull = 0; rx_cnt = 0;
                    if (rw) begin mode = M_SEND; tx_cnt = 1; sda_pull = !mem[ptr][7]; end
                    else begin mode = M_WRITE; got_ptr = 0; end
                end
            end
            M_WRITE: begin
                if (rx_cnt == 8) begin
                    if (!got_ptr) begin ptr = sh % NREGS; got_ptr = 1; end
                    else begin mem[ptr] = sh; ptr = (ptr + 1) % NREGS; end
                    sda_pull = 1; rx_cnt = 9;
                end else if (rx_cnt == 9) begin
                    sda_pull = 0; rx_cnt = 0;
                end
            end
            M_SEND: begin
                if (tx_cnt >= 1 && tx_cnt < 8) begin sda_pull = !mem[ptr][7 - tx_cnt]; tx_cnt = tx_cnt + 1; end
                else if (tx_cnt == 8) begin sda_pull = 0; tx_cnt = 9; end                  // let go so the master can ACK
                else if (tx_cnt == 9) begin
                    ptr = (ptr + 1) % NREGS;                                               // a real part counts on either way
                    if (master_acked) begin tx_cnt = 1; sda_pull = !mem[ptr][7]; end
                    else begin sda_pull = 0; mode = M_IDLE; end
                end
            end
            default: sda_pull = 0;
        endcase
        if (stretch_en && STRETCH_NS > 0 && mode != M_IDLE) begin
            scl_pull = 1; #(STRETCH_NS); scl_pull = 0;
        end
    end
endmodule
