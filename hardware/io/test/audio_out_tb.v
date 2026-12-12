// audio_out_tb.v
// Tests audio_out.v the way the CPU and the DAC will use it.
//   Test 1: registers read back right
//   Test 2: play 6 halves while "the CPU" refills them; the DAC side (decoded here bit by bit) must get every
//           sample, in order, with WS low for the left 16 bits and high for the right 16
//   Test 3: the CPU stops refilling: silence (never old samples), UNDERRUNS counts each silent half
//   Test 4: play off = silence
//   Test 5: the real bit clock: 1.536 MHz from 80 MHz (a second copy with the real STEP)
// Tests 1-4 use a fast bit clock (BCK flips every 4 clocks) so the run is short.

`timescale 1ns/1ps

module audio_out_tb;

reg clk = 0;
// 80 MHz: 12.5 ns
always #6.25 clk = !clk;
reg reset = 1;

reg write = 0, read = 0;
reg [15:0] offset = 0;
reg [31:0] wdata = 0;
wire [31:0] rdata;
wire bck, ws, din, need_samples, amp_on;

// fast copy: STEP = 2^30 -> wraps every 4 clocks
audio_out #(.STEP(32'h4000_0000)) dut (
    .clk(clk), .reset(reset),
    .write(write), .read(read), .offset(offset), .wdata(wdata), .rdata(rdata),
    .i2s_bck(bck), .i2s_ws(ws), .i2s_din(din), .amp_on(amp_on), .need_samples(need_samples)
);

integer errors = 0;

//==================================================================================================================
//  The CPU side: register writes and reads
//==================================================================================================================
task write_reg(input [15:0] where, input [31:0] value);
begin
    @(posedge clk);
    write <= 1; offset <= where; wdata <= value;
    @(posedge clk);
    write <= 0;
end
endtask

reg [31:0] got;
task read_reg(input [15:0] where);
begin
    @(posedge clk);
    read <= 1; offset <= where;
    @(posedge clk);
    read <= 0;
    @(posedge clk);
    got = rdata;
end
endtask

// the sample the test puts at (generation, half, i): never 0, so it can't be mistaken for silence
function [31:0] sample_value(input [7:0] generation, input half, input [9:0] i);
    sample_value = {generation, 7'h60, half, 6'd0, i} + 32'd1;
endfunction

task fill_half(input half, input [7:0] generation);
    integer i;
begin
    for (i = 0; i < 1024; i = i + 1)
        write_reg(16'h2000 + half * 16'h1000 + i * 4, sample_value(generation, half, i));
    // mark it filled
    write_reg(16'h0004, half ? 32'd2 : 32'd1);
end
endtask

//==================================================================================================================
//  The DAC side: read DIN on every BCK rise, split into samples by WS
//==================================================================================================================
reg [31:0] shift_in = 0;
integer bit_count = -1;
reg ws_before = 0;
// the decoded samples, in order
reg [31:0] heard [0:16383];
integer heard_count = 0;

always @(posedge bck) begin
    // WS going low = bit 0 of a new sample
    if (ws_before && !ws)
        bit_count = 0;
    if (bit_count >= 0) begin
        // WS must be low for bits 0-15, high for 16-31
        if (ws !== (bit_count >= 16)) begin
            if (errors < 10) $display("  FAIL: WS wrong at bit %0d", bit_count);
            errors = errors + 1;
        end
        shift_in = {shift_in[30:0], din};
        bit_count = bit_count + 1;
        if (bit_count == 32) begin
            heard[heard_count] = shift_in;
            heard_count = heard_count + 1;
            bit_count = 0;
        end
    end
    ws_before = ws;
end

//==================================================================================================================
//  The second copy with the real STEP (test 5): count clocks over 64 BCK periods
//==================================================================================================================
wire real_bck;
audio_out real_rate (
    .clk(clk), .reset(reset),
    .write(1'b0), .read(1'b0), .offset(16'd0), .wdata(32'd0), .rdata(),
    .i2s_bck(real_bck), .i2s_ws(), .i2s_din(), .need_samples()
);

integer clocks = 0;
always @(posedge clk) clocks = clocks + 1;

integer rises = 0, first_rise_clock = 0, rise_64_clock = 0;
always @(posedge real_bck) begin
    rises = rises + 1;
    if (rises == 10) first_rise_clock = clocks;
    if (rises == 74) rise_64_clock = clocks;
end

//==================================================================================================================
//  The tests
//==================================================================================================================
integer i, h, start, n, silent, after_silence, playing_now;
reg [31:0] want;

initial begin
    repeat (10) @(posedge clk);
    reset <= 0;

    // ----- Test 1: registers -----
    $display("Test 1: registers");
    read_reg(16'h0000);
    if (got !== 32'd0) begin $display("  FAIL: CONTROL after reset = %h", got); errors = errors + 1; end
    if (amp_on !== 1'b0) begin $display("  FAIL: amp on after reset"); errors = errors + 1; end
    // the amp switch (CONTROL bit 1): on alone (play stays off), read back, then off again
    write_reg(16'h0000, 32'd2);
    read_reg(16'h0000);
    if (got !== 32'd2 || amp_on !== 1'b1) begin $display("  FAIL: amp on: CONTROL = %h, amp_on = %b", got, amp_on); errors = errors + 1; end
    write_reg(16'h0000, 32'd0);
    @(posedge clk); #1;
    if (amp_on !== 1'b0) begin $display("  FAIL: amp still on after CONTROL = 0"); errors = errors + 1; end
    read_reg(16'h0004);
    if (got !== 32'd0) begin $display("  FAIL: STATUS after reset = %h", got); errors = errors + 1; end
    write_reg(16'h0004, 32'd2);
    read_reg(16'h0004);
    // half 1 filled = bit 2
    if (got !== 32'd4) begin $display("  FAIL: STATUS after marking half 1 = %h", got); errors = errors + 1; end
    if (need_samples !== 1'b0) begin $display("  FAIL: need_samples while stopped"); errors = errors + 1; end

    // ----- Test 2: play 6 halves with refills -----
    $display("Test 2: play 6 halves, refilling each one");
    fill_half(0, 1);
    fill_half(1, 1);
    // silence until now: remember where real samples start
    start = heard_count;
    write_reg(16'h0000, 32'd1);
    read_reg(16'h0000);
    if (got !== 32'd1) begin $display("  FAIL: CONTROL = %h", got); errors = errors + 1; end

    // refill 4 more halves (generations 2, 3): each time the playing half changes, fill the other one
    playing_now = 0;
    for (h = 2; h < 6; h = h + 1) begin
        // wait until the half playing changes
        read_reg(16'h0004);
        while (got[0] == playing_now) read_reg(16'h0004);
        playing_now = got[0];
        // the half that just finished is not playing: fill it
        fill_half(!playing_now, h / 2 + 1);
    end

    // ----- Test 3: stop refilling: 2 halves of silence -----
    // wait for the 6 good halves + 2 silent ones to be heard
    wait (heard_count >= start + 8 * 1024 + 16);
    $display("Test 3: no more refills -> silence and UNDERRUNS");

    // skip any silence before the first real sample
    n = start;
    while (n < heard_count && heard[n] == 32'd0) n = n + 1;

    // 6 halves of real samples, in order: half 0 gen 1, half 1 gen 1, half 0 gen 2, ...
    for (h = 0; h < 6; h = h + 1) begin
        for (i = 0; i < 1024; i = i + 1) begin
            want = sample_value(h / 2 + 1, h % 2, i);
            if (heard[n] !== want) begin
                if (errors < 10) $display("  FAIL: half %0d sample %0d: heard %h, wanted %h", h, i, heard[n], want);
                errors = errors + 1;
            end
            n = n + 1;
        end
    end
    $display("  6 halves heard (%0d samples checked)", 6 * 1024);

    // after that: only silence, never an old sample
    silent = 0; after_silence = 0;
    while (n < heard_count) begin
        if (heard[n] == 32'd0) silent = silent + 1;
        else after_silence = after_silence + 1;
        n = n + 1;
    end
    if (after_silence != 0) begin $display("  FAIL: %0d old samples played after the refills stopped", after_silence); errors = errors + 1; end
    if (silent < 2048) begin $display("  FAIL: only %0d silent samples", silent); errors = errors + 1; end

    read_reg(16'h0008);
    // at least the 2 silent halves heard (a third may have started)
    if (got < 2 || got > 3) begin $display("  FAIL: UNDERRUNS = %0d, wanted 2 or 3", got); errors = errors + 1; end
    else $display("  UNDERRUNS = %0d", got);
    if (need_samples !== 1'b1) begin $display("  FAIL: need_samples should be 1"); errors = errors + 1; end
    write_reg(16'h0008, 32'd0);
    read_reg(16'h0008);
    if (got !== 32'd0) begin $display("  FAIL: UNDERRUNS not cleared"); errors = errors + 1; end

    // ----- Test 4: play off -----
    $display("Test 4: play off = silence");
    write_reg(16'h0000, 32'd0);
    fill_half(0, 9);
    fill_half(1, 9);
    // let the sample in progress finish, then everything heard must be 0 (even with both halves filled)
    start = heard_count;
    wait (heard_count >= start + 2);
    start = heard_count;
    wait (heard_count >= start + 50);
    for (i = start; i < start + 50; i = i + 1)
        if (heard[i] !== 32'd0) begin
            if (errors < 10) $display("  FAIL: sound while stopped: %h", heard[i]);
            errors = errors + 1;
        end

    // ----- Test 5: the real bit clock -----
    $display("Test 5: real bit clock");
    wait (rises >= 74);
    // 64 periods at 1.536 MHz from 80 MHz = 64 x 52.083 = 3333.3 clocks
    $display("  64 BCK periods = %0d clocks (1.536 MHz wants 3333)", rise_64_clock - first_rise_clock);
    if ((rise_64_clock - first_rise_clock) < 3332 || (rise_64_clock - first_rise_clock) > 3335) begin
        $display("  FAIL: bit clock rate off"); errors = errors + 1;
    end

    if (errors == 0) $display("PASS: audio_out");
    else $display("FAILED: %0d errors", errors);
    $finish;
end

endmodule
