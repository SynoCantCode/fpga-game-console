// quad_texels_tb.v: quad_texels against the Python model (test/texture/tex_quad_texels.py), bit for bit.
// quad_texels_check.py writes build/quad_texels/in.hex (a quad a line) and out.hex (the model's answer).
// A new quad goes in EVERY clock (now and then a clock without one: out_valid must follow); each answer is compared
// 4 clocks later.
`timescale 1ns / 1ps
module quad_texels_tb;

localparam COUNT = 14000;
localparam LATENCY = 4;

reg clk = 0;
always #5 clk = ~clk;

reg [202:0] cases [0:COUNT-1];
reg [244:0] answers [0:COUNT-1];
reg [202:0] now = 203'd0;
reg valid = 0;
wire out_valid, wide;
wire [7:0] out_slot, bx0, bx1, by0, by1;
wire [3:0] out_level;
wire [39:0] x0, x1, y0, y1;
wire [19:0] wx, wy;

quad_texels dut (
    .clk(clk), .valid(valid), .slot(now[7:0]), .level(now[11:8]), .u(now[99:12]), .v(now[187:100]),
    .log2w(now[191:188]), .log2h(now[195:192]), .rule_u(now[197:196]), .rule_v(now[199:198]), .bilinear(now[200]), .shadow(now[201]), .share(now[202]),
    .out_valid(out_valid), .out_slot(out_slot), .out_level(out_level), .x0(x0), .x1(x1), .y0(y0), .y1(y1),
    .wx(wx), .wy(wy), .bx0(bx0), .bx1(bx1), .by0(by0), .by1(by1), .wide(wide)
);

integer sent = 0, checked = 0, wrong = 0, clock = 0, wides = 0;
integer went [0:LATENCY];                //the case that went in 1 .. LATENCY clocks ago (-1: none)
integer k;
wire [244:0] got = {wide, out_slot, by1, by0, bx1, bx0, wy, wx, y1, y0, x1, x0, out_level};
reg [244:0] want;

initial begin
    $readmemh("build/quad_texels/in.hex", cases);
    $readmemh("build/quad_texels/out.hex", answers);
    for (k = 0; k <= LATENCY; k = k + 1) went[k] = -1;
end

always @(posedge clk) begin
    //what went in LATENCY clocks ago must be out now
    if (out_valid !== (went[LATENCY - 1] >= 0)) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: clock %0d: out_valid %b, but a quad went in %0d clocks ago: %b", clock, out_valid, LATENCY, went[LATENCY - 1] >= 0);
    end else if (out_valid) begin
        want = answers[went[LATENCY - 1]];
        if (got !== want) begin
            wrong = wrong + 1;
            if (wrong <= 5) $display("FAIL: quad %0d: got %h, the model says %h", went[LATENCY - 1], got, want);
        end
        if (wide) wides = wides + 1;
        checked = checked + 1;
    end
    for (k = LATENCY - 1; k > 0; k = k - 1) went[k] = went[k - 1];
    went[0] = valid ? sent - 1 : -1;
    clock = clock + 1;
    if (checked == COUNT) begin
        if (wrong == 0) $display("PASSED: every check is right (%0d quads, bit for bit; %0d of them wide)", checked, wides);
        else $display("FAILED: %0d of %0d quads differ from the model", wrong, checked);
        $finish;
    end
    if (clock > 3 * COUNT) begin $display("FAILED: the test did not finish"); $finish; end
end

always @(negedge clk) begin
    valid = 0;
    if (sent < COUNT && ($random & 15) != 0) begin
        now = cases[sent];
        valid = 1;
        sent = sent + 1;
    end else now = {$random, $random, $random, $random, $random, $random, $random};      //(junk on the wires)
end

endmodule
