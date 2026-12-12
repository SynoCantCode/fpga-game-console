// texture_path_tb.v: the whole texture path (texture_path.v) against the models in a row (texture_path_check.py:
// tex_quad_texels -> tex_probe -> tex_cache -> tex_blend). build/texture_path/in.hex: the drawn quads as the raster
// would hand them over; out.hex: what must come out for each, in the same order.
// The bench plays THE RASTER (a quad a clock where the list says so; it stops 3 clocks after "pause" comes on) and
// THE MEMORY (grants in moods; each burst comes back some clocks later, in the order asked; a burst's texels are
// made from its address the same way texture_path_check.py makes them).
// Checked: every quad that comes out (its number, mask and 4 colours), in order; none missing at the end; "wide"
// never comes on; "idle" only when every quad sent has come out, and at the end.
// THE BLEND MODE (2026-11-19) only rides along: each quad goes in with its number's low 2 bits as its mode and must
// come out with them. With -P texture_path_tb.BLEND_GAP=1 (the texture path's THE GAP): no quad with a mode other
// than 0 may come out on the clock right after a quad with the same number.
// Run it with -DCOLLISION_JUNK too.
`timescale 1ns / 1ps
// (2026-11-20, the equal bench: made by tools/make_equal_bench.py from texture_path_tb.v, its netlist instance
// finished by hand: the tool does not read ports declared "output reg x = 0". The bench's quads include slots
// with reflection numbers 1 - 3: the reflections' ADD is compared too.)
module texture_path_equal_tb;

parameter BLEND_GAP = 0;
localparam QUADS = 40000;

reg clk = 0;
always #5 clk = ~clk;

reg [317:0] cases [0:QUADS-1];            //(2026-11-18: + the fog's part 307-284 and the grey 315-308; 2026-11-20: + the slot's reflection number 317-316)
reg [145:0] answers [0:QUADS-1];

reg empty = 0, valid = 0, req_grant = 0, rd_valid = 0;
reg [317:0] now = 318'd0;
reg [255:0] rd_data = 256'd0;
wire pause, req_valid, out_valid, wide, idle;
wire [24:0] req_burst;
wire [9:0] out_quad;
wire [7:0] out_mask;
wire [127:0] out_colours;
wire [1:0] out_blend;

`ifdef NETLIST                           //(Gowin's netlist of the part has no settings: it is built with BLEND_GAP = 0)
texture_path dut (
`else
texture_path #(.BLEND_GAP(BLEND_GAP)) dut (
`endif
    .clk(clk), .empty(empty),
    .valid(valid), .quad(now[9:0]), .mask(now[17:10]), .colour(now[49:18]), .fog_term(now[307:284]), .fog_grey(now[315:308]), .blend(now[1:0]), .textured(now[230]), .slot(now[238:231]),
    .description({now[317:316], now[280:239]}), .level(now[229:226]), .u(now[137:50]), .v(now[225:138]), .pause(pause),
    .req_valid(req_valid), .req_burst(req_burst), .req_grant(req_grant), .rd_valid(rd_valid), .rd_data(rd_data),
    .out_valid(out_valid), .out_quad(out_quad), .out_mask(out_mask), .out_colours(out_colours), .out_blend(out_blend),
    .wide(wide), .idle(idle)
);

    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire  n_req_valid;
    wire [24:0] n_req_burst;
    wire [9:0] n_out_quad;
    wire [7:0] n_out_mask;
    wire [127:0] n_out_colours;
    wire [1:0] n_out_blend;
    wire  n_pause;
    wire  n_out_valid;
    wire  n_wide;
    wire  n_idle;
    texture_path_net dut_net (.clk(clk), .empty(empty), .valid(valid), .quad(now[9:0]), .mask(now[17:10]),
        .colour(now[49:18]), .fog_term(now[307:284]), .fog_grey(now[315:308]), .blend(now[1:0]), .textured(now[230]),
        .slot(now[238:231]), .description({now[317:316], now[280:239]}), .level(now[229:226]), .u(now[137:50]),
        .v(now[225:138]), .pause(n_pause), .req_valid(n_req_valid), .req_burst(n_req_burst),
        .req_grant(req_grant), .rd_valid(rd_valid), .rd_data(rd_data), .out_valid(n_out_valid),
        .out_quad(n_out_quad), .out_mask(n_out_mask), .out_colours(n_out_colours), .out_blend(n_out_blend),
        .wide(n_wide), .idle(n_idle));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    always @(posedge clk) begin
        equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (req_valid !== n_req_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, req_valid: Verilog %h, netlist %h", $time, req_valid, n_req_valid);
        end
        if (req_burst !== n_req_burst) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, req_burst: Verilog %h, netlist %h", $time, req_burst, n_req_burst);
        end
        if (out_quad !== n_out_quad) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, out_quad: Verilog %h, netlist %h", $time, out_quad, n_out_quad);
        end
        if (out_mask !== n_out_mask) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, out_mask: Verilog %h, netlist %h", $time, out_mask, n_out_mask);
        end
        if (out_colours !== n_out_colours) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, out_colours: Verilog %h, netlist %h", $time, out_colours, n_out_colours);
        end
        if (out_blend !== n_out_blend) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, out_blend: Verilog %h, netlist %h", $time, out_blend, n_out_blend);
        end
        if (pause !== n_pause) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, pause: Verilog %h, netlist %h", $time, pause, n_pause);
        end
        if (out_valid !== n_out_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, out_valid: Verilog %h, netlist %h", $time, out_valid, n_out_valid);
        end
        if (wide !== n_wide) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, wide: Verilog %h, netlist %h", $time, wide, n_wide);
        end
        if (idle !== n_idle) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, idle: Verilog %h, netlist %h", $time, idle, n_idle);
        end
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (10 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


function [255:0] texels_of(input [24:0] burst);
    integer w;
    reg [31:0] mixed;
    begin
        for (w = 0; w < 16; w = w + 1) begin
            mixed = {7'd0, burst} * 32'd2654435761 + w * 32'd40503 + 32'd12345;
            texels_of[w * 16 +: 16] = mixed[22:7];
        end
    end
endfunction

reg out_before = 0;                      //a quad came out on the clock before: its number
reg [9:0] quad_before = 0;
integer same_in_a_row = 0, gap_broken = 0;
always @(posedge clk) begin
    if (out_valid && out_before && out_quad == quad_before) begin
        same_in_a_row = same_in_a_row + 1;
        if (out_blend != 2'd0) gap_broken = gap_broken + 1;
    end
    out_before <= out_valid;  quad_before <= out_quad;
end
integer i, sent = 0, came = 0, wrong = 0, clock = 0, asked = 0, returned = 0, door_mood = 0, held_back = 0, in_a_row = 0, longest_run = 0;
reg [24:0] asked_burst [0:65535];        //the bursts asked for and not yet given back (a ring)
integer return_at [0:65535];
reg [3:0] pause_seen = 4'd0;
reg [317:0] next;

always @(posedge clk) begin
    clock = clock + 1;
    if (out_valid) begin
        if (came >= QUADS) begin wrong = wrong + 1; if (wrong <= 5) $display("FAIL: a quad too many came out"); end
        else if ({out_colours, out_mask, out_quad} !== answers[came]) begin
            wrong = wrong + 1;
            if (wrong <= 5) $display("FAIL: quad %0d (clock %0d): got quad %h mask %b colours %h; the models say %h %b %h", came, clock,
                                     out_quad, out_mask, out_colours, answers[came][9:0], answers[came][17:10], answers[came][145:18]);
        end
        if (out_blend !== out_quad[1:0]) begin wrong = wrong + 1; if (wrong <= 5) $display("FAIL: quad %0d came out with the blend mode %b, went in with %b", came, out_blend, out_quad[1:0]); end
        came = came + 1;
    end
    if (wide) begin wrong = wrong + 1; if (wrong <= 5) $display("FAIL: wide came on (clock %0d)", clock); end
    if (idle && came != sent) begin wrong = wrong + 1; if (wrong <= 5) $display("FAIL: idle with %0d of %0d quads out", came, sent); end
    if (req_valid && req_grant) begin
        asked_burst[asked % 65536] = req_burst;
        return_at[asked % 65536] = clock + 3 + (door_mood == 2 ? 30 : ($random & 7));
        if (asked > returned && return_at[asked % 65536] <= return_at[(asked - 1) % 65536])
            return_at[asked % 65536] = return_at[(asked - 1) % 65536] + 1;
        asked = asked + 1;
    end
    pause_seen <= {pause_seen[2:0], pause};
    if (valid) begin in_a_row = in_a_row + 1; if (in_a_row > longest_run) longest_run = in_a_row; end else in_a_row = 0;
end

//the memory (inputs change on the falling edge)
always @(negedge clk) begin
    if (clock % 900 == 0) door_mood = $random & 3;
    req_grant = (door_mood == 0) ? 1'b1 : (door_mood == 1) ? $random : (($random & 7) == 0);
    rd_valid = 0;
    if (returned < asked && return_at[returned % 65536] <= clock) begin
        rd_valid = 1;
        rd_data = texels_of(asked_burst[returned % 65536]);
        returned = returned + 1;
    end
end

//the raster
initial begin
    $readmemh("build/texture_path/in.hex", cases);
    $readmemh("build/texture_path/out.hex", answers);
    repeat (1100) @(negedge clk);        //(the tags are emptied after power-on: 1,024 clocks; quads may come before
                                         // that is over too: the first run of the list does, see below)
    for (i = 0; i < QUADS; i = i + 1) begin
        next = cases[i];
        valid = 0;
        if (next[281]) begin             //a new frame: wait for idle, pulse empty, and go straight on
            while (!idle) @(negedge clk);
            empty = 1; @(negedge clk); empty = 0;
        end
        case (next[283:282])
            2'd1: @(negedge clk);
            2'd2: repeat (6) @(negedge clk);
            2'd3: repeat (60) @(negedge clk);
            default: ;
        endcase
        while (pause_seen[2]) begin held_back = held_back + 1; @(negedge clk); end
        now = next; valid = 1; sent = sent + 1;
        @(negedge clk);
    end
    valid = 0;
    while (came < QUADS) @(posedge clk);
    repeat (20) @(posedge clk);
    if (!idle) begin wrong = wrong + 1; $display("FAIL: not idle at the end"); end
    $display("%0d quads came out right after a quad with the same number; %0d of them with a blend mode (BLEND_GAP = %0d: %0s)",
             same_in_a_row, gap_broken, BLEND_GAP, BLEND_GAP != 0 ? "must be 0" : "allowed");
    if (BLEND_GAP != 0 && gap_broken != 0) wrong = wrong + 1;
    if (wrong == 0) begin own_passed = 1; $display("the Verilog's own checks passed (%0d quads out, bit for bit; %0d bursts fetched; longest run of quads on clocks in a row %0d; held back %0d clocks)",
                             came, asked, longest_run, held_back); end
    else $display("the Verilog's own checks: WRONG: %0d wrong (%0d of %0d quads out)", wrong, came, QUADS);
    $finish;
end

initial begin
    #4000000;                            //(the whole test takes about 1.5 million ns)
    $display("the Verilog's own checks: WRONG: the test did not finish (%0d sent, %0d out, %0d bursts asked, %0d given back)", sent, came, asked, returned);
    $finish;
end

endmodule
