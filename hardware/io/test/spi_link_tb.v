`timescale 1ns/1ps
// spi_link_tb.v (2026-12-05): spi_link.v against a pretend C6 (an SPI slave written separately below).
// The slave has its own 512-byte outgoing pattern, records every byte it receives, and watches the wires:
//   - SCLK waits low while CS is off; MOSI never changes while SCLK is high; MOSI is steady for at least one clock
//     before every rise; every byte is 8 rises; the rises inside a byte are exactly 2 x divider clocks apart
//   - the slave changes MISO only after a fall (and the first bit as CS goes low), as a real mode 0 slave does
// Checks: lengths 1, 2, 7, 512 at divider 2 and 4 (and a slow one) in both directions byte-exact, bytes after N
// untouched, CS, GO ignored while busy / bad lengths, divider rules, attn edge + clear, reset / boot pins, reset values.
// The interrupt line (2026-12-08): low after reset and while CONTROL bit 3 is 0 whatever attn does; with bit 3 = 1 it
// follows attn_seen (up after a rise, stays up when attn falls, down on the clearing write, down when bit 3 is cleared).
module spi_link_tb;
    reg clk = 0; always #6 clk = !clk;           // 12 ns period (the real clock is 12.5 ns: not important here)
    localparam CLK_NS = 12;
    reg reset = 1, write = 0, read = 0;
    reg [15:0] offset = 0; reg [31:0] wdata = 0;
    wire [31:0] rdata;
    wire sclk, mosi, cs_n, c6_reset_n, c6_boot, busy, interrupt;
    reg miso = 0, attn = 0;

    spi_link dut (.clk(clk), .reset(reset), .write(write), .read(read), .offset(offset), .wdata(wdata),
        .rdata(rdata), .sclk(sclk), .mosi(mosi), .cs_n(cs_n), .miso(miso), .attn(attn),
        .c6_reset_n(c6_reset_n), .c6_boot(c6_boot), .interrupt(interrupt), .busy(busy));

    integer bad = 0, checks = 0;
    reg [31:0] got;

    task put(input [15:0] o, input [31:0] v); begin
        @(negedge clk); write = 1; offset = o; wdata = v; @(negedge clk); write = 0;
    end endtask
    task get(input [15:0] o, output [31:0] v); begin
        @(negedge clk); read = 1; offset = o; @(negedge clk); read = 0; v = rdata;
    end endtask
    task check(input ok, input [8*40-1:0] what); begin
        checks = checks + 1;
        if (!ok) begin bad = bad + 1; if (bad < 12) $display("WRONG: %0s (time %0t)", what, $time); end
    end endtask
    task expect(input [15:0] o, input [31:0] w, input [8*24-1:0] what); begin
        get(o, got); checks = checks + 1;
        if (got !== w) begin bad = bad + 1; if (bad < 12) $display("WRONG %0s: offset %h read %h, want %h", what, o, got, w); end
    end endtask

    //===== The pretend C6 =====
    // its outgoing byte i (a different pattern from anything the CPU sends)
    function [7:0] c6_byte(input integer i);
        c6_byte = (i * 37 + 11) ^ (i >> 3) ^ 8'h5C;
    endfunction
    reg [7:0] slave_rx [0:511];
    integer nb = 0;                  // bits seen since CS went low
    reg [7:0] slave_shift = 0;
    integer last_rise = 0, last_mosi_change = 0, current_half = 4;
    integer period_errors = 0, mosi_errors = 0, idle_errors = 0;

    always @(negedge cs_n) begin
        nb = 0;
        miso <= c6_byte(0) >> 7;
    end
    always @(posedge cs_n) miso <= 1'b0;

    // MOSI: record when it changes; it must never change while SCLK is high
    always @(mosi) begin
        last_mosi_change = $time;
        if (sclk === 1'b1) mosi_errors = mosi_errors + 1;
    end

    // SCLK rise: the slave reads MOSI
    always @(posedge sclk) begin
        if (cs_n) idle_errors = idle_errors + 1;
        if ($time - last_mosi_change < CLK_NS) mosi_errors = mosi_errors + 1;
        if (nb % 8 != 0 && $time - last_rise != 2 * current_half * CLK_NS) period_errors = period_errors + 1;
        last_rise = $time;
        slave_shift = {slave_shift[6:0], mosi};
        nb = nb + 1;
        if (nb % 8 == 0) slave_rx[(nb / 8 - 1) % 512] = slave_shift;
    end
    // SCLK fall: the slave puts out the next bit
    always @(negedge sclk) begin
        if (!cs_n) miso <= c6_byte((nb / 8) % 512) >> (7 - nb % 8);
    end

    //===== helpers =====
    // the byte the CPU sends at position i in round "seed"
    function [7:0] cpu_byte(input integer i, input integer seed);
        cpu_byte = (i * 101 + seed * 29 + 3) ^ (i >> 2) ^ 8'hA7;
    endfunction

    integer i, w, wait_count;
    reg [31:0] word;
    task fill_buffer(input integer seed); begin
        for (w = 0; w < 128; w = w + 1) begin
            word = {cpu_byte(4*w+3, seed), cpu_byte(4*w+2, seed), cpu_byte(4*w+1, seed), cpu_byte(4*w, seed)};
            put(16'h1000 + 4 * w, word);
        end
    end endtask
    task wait_idle; begin
        wait_count = 0; got = 1;
        while (got[0] && wait_count < 200000) begin get(16'h000C, got); wait_count = wait_count + 1; end
        check(wait_count < 200000, "busy ends");
    end endtask

    // one whole exchange: fill, CS on, GO n, wait, CS off, check both directions
    integer dummy;
    reg [7:0] b;
    task exchange(input integer n, input integer divider_value, input integer seed); begin
        current_half = divider_value;
        put(16'h0004, divider_value);
        fill_buffer(seed);
        put(16'h0000, 32'h7);                                   // CS on (reset_n and boot stay 1)
        check(cs_n === 1'b0, "cs low");
        put(16'h0008, n);
        get(16'h000C, got); check(got[0] === 1'b1, "busy during");
        wait_idle;
        check(nb === 8 * n, "slave saw 8 rises per byte");
        check(sclk === 1'b0, "sclk low after");
        put(16'h0000, 32'h6);                                   // CS off
        check(cs_n === 1'b1, "cs high");
        // what the slave got
        for (i = 0; i < n; i = i + 1) begin
            check(slave_rx[i] === cpu_byte(i, seed), "slave got byte");
        end
        // what the CPU got (and the bytes after n untouched)
        for (w = 0; w < 128; w = w + 1) begin
            get(16'h1000 + 4 * w, got);
            for (i = 0; i < 4; i = i + 1) begin
                b = got >> (8 * i);
                if (4 * w + i < n) check(b === c6_byte(4 * w + i), "cpu got byte");
                else check(b === cpu_byte(4 * w + i, seed), "bytes after n untouched");
            end
        end
    end endtask

    initial begin
        repeat (3) @(negedge clk); reset = 0; repeat (3) @(negedge clk);
        //1. reset values
        check(cs_n === 1'b1 && c6_reset_n === 1'b1 && c6_boot === 1'b1 && sclk === 1'b0, "pins after reset");
        check(interrupt === 1'b0, "interrupt low after reset");
        expect(16'h0000, 32'h6, "CONTROL after reset"); expect(16'h0004, 32'd4, "DIVIDER after reset");
        expect(16'h000C, 32'd0, "STATUS after reset");
        //2. divider rules
        put(16'h0004, 1); expect(16'h0004, 2, "divider 1 becomes 2");
        put(16'h0004, 0); expect(16'h0004, 2, "divider 0 becomes 2");
        put(16'h0004, 7); expect(16'h0004, 7, "divider 7");
        //3. reset / boot pins
        put(16'h0000, 32'h4); check(c6_reset_n === 1'b0 && c6_boot === 1'b1 && cs_n === 1'b1, "reset low");
        expect(16'h0000, 32'h4, "CONTROL read");
        put(16'h0000, 32'h2); check(c6_reset_n === 1'b1 && c6_boot === 1'b0, "boot low");
        put(16'h0000, 32'h1); check(c6_reset_n === 1'b0 && c6_boot === 1'b0 && cs_n === 1'b0, "all changed");
        expect(16'h0000, 32'h1, "CONTROL read 2");
        put(16'h0000, 32'h6); check(c6_reset_n === 1'b1 && c6_boot === 1'b1 && cs_n === 1'b1, "back to run");
        //4. attn: now, rise sets seen, clear, fall does not set, rise again
        attn = 1; repeat (6) @(negedge clk);
        expect(16'h000C, 32'h6, "attn high + seen");
        put(16'h000C, 32'h4); expect(16'h000C, 32'h2, "seen cleared, attn still high");
        attn = 0; repeat (6) @(negedge clk);
        expect(16'h000C, 32'h0, "attn fell: nothing set");
        attn = 1; repeat (6) @(negedge clk);
        expect(16'h000C, 32'h6, "attn rose again");
        put(16'h000C, 32'h0); expect(16'h000C, 32'h6, "writing 0 does not clear");
        put(16'h000C, 32'h4); attn = 0; repeat (6) @(negedge clk); expect(16'h000C, 32'h0, "clean");
        check(interrupt === 1'b0, "interrupt stayed low: not enabled");
        //4b. the interrupt line = attn_seen AND CONTROL bit 3
        attn = 1; repeat (6) @(negedge clk);
        expect(16'h000C, 32'h6, "seen, enable off"); check(interrupt === 1'b0, "seen but not enabled: line low");
        put(16'h0000, 32'hE); repeat (2) @(negedge clk);
        expect(16'h0000, 32'hE, "CONTROL reads bit 3"); check(interrupt === 1'b1, "enabled while seen: line up");
        check(c6_reset_n === 1'b1 && c6_boot === 1'b1 && cs_n === 1'b1, "enable bit moves no pin");
        attn = 0; repeat (6) @(negedge clk); check(interrupt === 1'b1, "attn fell: line stays up (a level)");
        put(16'h000C, 32'h0); repeat (2) @(negedge clk); check(interrupt === 1'b1, "writing 0 does not clear the line");
        put(16'h000C, 32'h4); repeat (2) @(negedge clk);
        expect(16'h000C, 32'h0, "seen cleared"); check(interrupt === 1'b0, "cleared: line down");
        attn = 1; repeat (6) @(negedge clk); check(interrupt === 1'b1, "next rise: line up again");
        put(16'h0000, 32'h6); repeat (2) @(negedge clk);
        check(interrupt === 1'b0, "enable off: line down"); expect(16'h000C, 32'h6, "seen still set");
        put(16'h0000, 32'hE); repeat (2) @(negedge clk); check(interrupt === 1'b1, "enable on again: line up");
        // a clear while attn is still high: seen goes, and only a NEW rise sets it again
        put(16'h000C, 32'h4); repeat (2) @(negedge clk); check(interrupt === 1'b0, "cleared while attn high: down");
        repeat (20) @(negedge clk); check(interrupt === 1'b0, "attn held high: no new interrupt");
        attn = 0; repeat (6) @(negedge clk); attn = 1; repeat (6) @(negedge clk);
        check(interrupt === 1'b1, "a new rise: up");
        put(16'h000C, 32'h4); put(16'h0000, 32'h6); attn = 0; repeat (6) @(negedge clk);
        expect(16'h000C, 32'h0, "clean again"); check(interrupt === 1'b0, "line low at the end of 4b");
        //5. exchanges: lengths 1, 2, 7, 512 at divider 4, then 2
        exchange(1, 4, 1); exchange(2, 4, 2); exchange(7, 4, 3); exchange(512, 4, 4);
        exchange(1, 2, 5); exchange(2, 2, 6); exchange(7, 2, 7); exchange(512, 2, 8);
        exchange(5, 3, 9); exchange(2, 50, 10);
        expect(16'h0008, 2, "LENGTH reads the last N");
        //6. GO ignored while busy; bad lengths ignored
        put(16'h0004, 4); fill_buffer(11); put(16'h0000, 32'h7);
        put(16'h0008, 0); expect(16'h000C, 0, "length 0 ignored");
        put(16'h0008, 513); expect(16'h000C, 0, "length 513 ignored");
        put(16'h0008, 32'h0001_0003); expect(16'h000C, 0, "length with high bits ignored");
        current_half = 4;
        put(16'h0008, 7);
        put(16'h0008, 2);                                      // while busy: ignored
        wait_idle;
        check(nb === 56, "second GO while busy ignored");
        put(16'h0000, 32'h6);
        //7. wire checks gathered over the whole run
        check(mosi_errors == 0, "MOSI steady at rises, never changes while SCLK high");
        check(period_errors == 0, "SCLK period inside bytes = 2 x divider");
        check(idle_errors == 0, "no SCLK rise while CS off");
        check(interrupt === 1'b0, "interrupt low all through the exchanges (enable off)");
        $display("checks %0d, wrong %0d", checks, bad);
        if (bad == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
