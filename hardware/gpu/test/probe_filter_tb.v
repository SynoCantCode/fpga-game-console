// probe_filter_tb.v: probe_filter against the Python model (test/texture/tex_probe.py's Probe.filter), bit for bit.
// probe_filter_check.py writes build/probe_filter/in.hex (what is on the unit's inputs on each clock: a quad, a gap
// or "empty") and out.hex (the model's answer for that clock's quad). Each answer is compared 2 clocks later.
`timescale 1ns / 1ps
module probe_filter_tb;

localparam CLOCKS = 100000;
localparam LATENCY = 2;

reg clk = 0;
always #5 clk = ~clk;

reg [45:0] cases [0:CLOCKS-1];
reg [20:0] answers [0:CLOCKS-1];
reg [45:0] now = 46'd0;
wire out_valid;
wire [3:0] out_ask;
wire [7:0] out_slot;
wire [3:0] out_level;
wire [7:0] out_bx0, out_bx1, out_by0, out_by1;
wire [15:0] out_count;

probe_filter dut (
    .clk(clk), .empty(now[45]), .valid(now[44]), .slot(now[7:0]), .level(now[11:8]),
    .bx0(now[19:12]), .bx1(now[27:20]), .by0(now[35:28]), .by1(now[43:36]),
    .out_valid(out_valid), .out_ask(out_ask), .out_slot(out_slot), .out_level(out_level),
    .out_bx0(out_bx0), .out_bx1(out_bx1), .out_by0(out_by0), .out_by1(out_by1), .out_count(out_count)
);

integer sent = 0, checked = 0, wrong = 0, quads = 0;
reg [20:0] want;
reg [45:0] was;

always @(posedge clk) begin
    now <= (sent < CLOCKS) ? cases[sent] : 46'd0;
    sent <= sent + 1;
    //the answer for the clock sent LATENCY + 1 clocks ago ("now" itself is one register in front of the unit)
    if (sent > LATENCY && checked < CLOCKS) begin
        want = answers[checked];
        was = cases[checked];
        if (out_valid !== want[20]
            || (want[20] && (out_ask !== want[3:0] || out_count !== want[19:4]
                             || {out_by1, out_by0, out_bx1, out_bx0, out_level, out_slot} !== was[43:0]))) begin
            wrong = wrong + 1;
            if (wrong <= 5)
                $display("FAIL: clock %0d (%h): got valid %b ask %b count %0d, the model says valid %b ask %b count %0d",
                         checked, was, out_valid, out_ask, out_count, want[20], want[3:0], want[19:4]);
        end
        if (want[20]) quads = quads + 1;
        checked <= checked + 1;
    end
    if (checked == CLOCKS) begin
        if (wrong == 0) $display("PASSED: every check is right (%0d clocks, %0d quads, bit for bit)", checked, quads);
        else $display("FAILED: %0d of %0d clocks differ from the model", wrong, checked);
        $finish;
    end
end

initial begin
    $readmemh("build/probe_filter/in.hex", cases);
    $readmemh("build/probe_filter/out.hex", answers);
end

endmodule
