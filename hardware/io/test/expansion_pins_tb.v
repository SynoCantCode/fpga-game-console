`timescale 1ns/1ps
// expansion_pins_tb.v (2026-12-05): expansion_pins.v with real pins: each pin has a pull-up (as the pin file gives
// it), the same tristate buffer console_top.v uses, and an outside "part" that can pull any pin low (as an I2C part
// or a card-detect switch does). Checks: after reset nothing is driven and every pin reads 1; outside lows are seen;
// OUT / DIR drive the pins; the open-drain way (OUT 0, DIR toggles); every register reads back; then 20,000 random
// writes, reads and outside changes against a model.
module expansion_pins_tb;
    localparam PINS = 54;
    reg clk = 0; always #6 clk = !clk;
    reg reset = 1, write = 0, read = 0;
    reg [15:0] offset = 0; reg [31:0] wdata = 0;
    wire [31:0] rdata;
    wire [PINS-1:0] pin_in, pin_level, pin_drive;
    wire [2:0] owner;
    reg [PINS-1:0] outside_low = 0;          //1 = the outside part pulls that pin low

    tri1 [PINS-1:0] pad;                     //the pull-ups
    genvar i;
    generate for (i = 0; i < PINS; i = i + 1) begin : pins
        assign pad[i] = pin_drive[i] ? pin_level[i] : 1'bz;   //(as console_top.v)
        assign pad[i] = outside_low[i] ? 1'b0 : 1'bz;
    end endgenerate
    assign pin_in = pad;

    expansion_pins #(.PINS(PINS)) dut (.clk(clk), .reset(reset), .write(write), .read(read), .offset(offset),
        .wdata(wdata), .rdata(rdata), .pin_in(pin_in), .pin_level(pin_level), .pin_drive(pin_drive), .owner(owner));

    integer bad = 0, checks = 0, k, n;
    reg [31:0] got;
    reg [PINS-1:0] m_level, m_drive, want;

    task put(input [15:0] o, input [31:0] v); begin
        @(negedge clk); write = 1; offset = o; wdata = v; @(negedge clk); write = 0;
    end endtask
    task get(input [15:0] o, output [31:0] v); begin
        @(negedge clk); read = 1; offset = o; @(negedge clk); read = 0; v = rdata;
    end endtask
    task expect(input [15:0] o, input [31:0] w, input [8*24-1:0] what); begin
        get(o, got); checks = checks + 1;
        if (got !== w) begin bad = bad + 1; if (bad < 10) $display("WRONG %0s: offset %h read %h, want %h", what, o, got, w); end
    end endtask
    //what the pins should read: driven pins show OUT, unless the outside pulls low; free pins show 1 unless pulled
    function [PINS-1:0] pins_now(input [PINS-1:0] lv, input [PINS-1:0] dr, input [PINS-1:0] low);
        pins_now = ((dr & lv) | ~dr) & ~low;
    endfunction
    task settle; begin repeat (4) @(negedge clk); end endtask      //(3 flip-flops from pin to IN)

    initial begin
        repeat (3) @(negedge clk); reset = 0; settle;
        //1. after reset: nothing driven, every pin 1
        if (pin_drive !== 0) begin bad = bad + 1; $display("WRONG: a pin is driven after reset"); end
        expect(16'h20, 0, "DIR_A after reset"); expect(16'h24, 0, "DIR_B after reset");
        expect(16'h00, 32'hFFFF_FFFF, "IN_A free pins"); expect(16'h04, 32'h003F_FFFF, "IN_B free pins");
        //2. an outside part pulls pins 5 (J9 pin 8) and 40 (J13 pin 27) low
        outside_low[5] = 1; outside_low[40] = 1; settle;
        expect(16'h00, 32'hFFFF_FFDF, "IN_A pin 5 low"); expect(16'h04, 32'h003F_FEFF, "IN_B pin 40 low");
        outside_low = 0; settle;
        //3. drive: pins 0 - 3 outputs with 1010, pin 53 output high
        put(16'h10, 32'h0000_000A); put(16'h20, 32'h0000_000F); put(16'h14, 32'h0020_0000); put(16'h24, 32'h0020_0000); settle;
        if (pad[3:0] !== 4'b1010 || pad[53] !== 1'b1) begin bad = bad + 1; $display("WRONG: driven pins %b %b", pad[3:0], pad[53]); end
        expect(16'h00, 32'hFFFF_FFFA, "IN_A driven 1010"); expect(16'h10, 32'h0000_000A, "OUT_A readback");
        expect(16'h20, 32'h0000_000F, "DIR_A readback"); expect(16'h14, 32'h0020_0000, "OUT_B readback");
        //4. open drain on pin 16 (J13 pin 1, SDA): OUT 0, DIR 1 = low, DIR 0 = let go
        put(16'h10, 32'h0000_000A); put(16'h20, 32'h0001_000F); settle;
        if (pad[16] !== 1'b0) begin bad = bad + 1; $display("WRONG: open drain low"); end
        put(16'h20, 32'h0000_000F); settle;
        if (pad[16] !== 1'b1) begin bad = bad + 1; $display("WRONG: open drain let go"); end
        //4b. OWNER: 0 after reset, reads back, reaches its output
        expect(16'h30, 0, "OWNER after reset");
        put(16'h30, 32'h0000_0005); expect(16'h30, 32'h0000_0005, "OWNER readback");
        if (owner !== 3'b101) begin bad = bad + 1; $display("WRONG: owner output %b", owner); end
        put(16'h30, 0);
        if (owner !== 3'b000) begin bad = bad + 1; $display("WRONG: owner output not cleared"); end
        //5. random: writes to OUT / DIR, outside lows changing, reads of everything, against a model
        put(16'h10, 0); put(16'h14, 0); put(16'h20, 0); put(16'h24, 0);
        m_level = 0; m_drive = 0;
        for (k = 0; k < 20000; k = k + 1) begin
            n = $urandom % 6;
            if (n == 0) begin wdata = $urandom; put(16'h10, wdata); m_level[31:0] = wdata; end
            else if (n == 1) begin wdata = $urandom; put(16'h14, wdata); m_level[PINS-1:32] = wdata[PINS-33:0]; end
            else if (n == 2) begin wdata = $urandom & $urandom; put(16'h20, wdata); m_drive[31:0] = wdata; end
            else if (n == 3) begin wdata = $urandom & $urandom; put(16'h24, wdata); m_drive[PINS-1:32] = wdata[PINS-33:0]; end
            if (n < 4) outside_low = outside_low & ~m_drive;   //(a pin we drive is never also pulled by the outside part: that would be a fight)
            if (n == 4) begin outside_low = {$urandom, $urandom} & {$urandom, $urandom} & ~m_drive; end
            if (n == 5) begin
                settle; want = pins_now(m_level, m_drive, outside_low);
                expect(16'h00, want[31:0], "random IN_A"); expect(16'h04, {10'd0, want[PINS-1:32]}, "random IN_B");
                expect(16'h10, m_level[31:0], "random OUT_A"); expect(16'h24, {10'd0, m_drive[PINS-1:32]}, "random DIR_B");
                expect(16'h30, 0, "an unused offset");
            end
        end
        $display("checks %0d, wrong %0d", checks, bad);
        if (bad == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
