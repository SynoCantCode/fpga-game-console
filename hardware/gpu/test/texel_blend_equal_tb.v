// texel_blend_tb.v: texel_blend against the Python model (test/texture/tex_blend.py), bit for bit.
// texel_blend_check.py writes build/texel_blend/in.hex (a pixel a line) and out.hex (the model's keep and colour).
// A new pixel goes in EVERY clock; each answer is compared 4 clocks later.
`timescale 1ns / 1ps
// (2026-11-20, the equal bench: made by tools/make_equal_bench.py from texel_blend_tb.v; then 200,000 random clocks)
module texel_blend_equal_tb;

localparam COUNT = 24000;
localparam LATENCY = 4;

reg clk = 0;
always #5 clk = ~clk;

//(112 bits since 2026-11-20: + the reflection number; 116 since 2026-12-11: + the rank)
reg [115:0] cases [0:COUNT-1];
reg [32:0] answers [0:COUNT-1];
reg [115:0] now = 116'd0;
wire keep;
wire [31:0] out;

texel_blend dut (
    .clk(clk), .t00(now[15:0]), .t10(now[31:16]), .t01(now[47:32]), .t11(now[63:48]), .wx(now[68:64]), .wy(now[73:69]),
    .format(now[75:74]), .colour(now[107:76]), .texture_only(now[108]), .cutout(now[109]),
    .reflect(now[111:110]), .rank(now[115:112]), .keep(keep), .out(out)
);

    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire  n_keep;
    wire [31:0] n_out;
    texel_blend_net dut_net (.clk(clk), .t00(now[15:0]), .t10(now[31:16]), .t01(now[47:32]), .t11(now[63:48]),
        .wx(now[68:64]), .wy(now[73:69]), .format(now[75:74]), .colour(now[107:76]), .texture_only(now[108]),
        .cutout(now[109]), .reflect(now[111:110]), .rank(now[115:112]), .keep(n_keep), .out(n_out));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    //(compared once the line has moved 8 times: everything in it then came in through the inputs. What the
    // stations hold at power-up is not the same in the two, see tools/equal_bench_edits.py; never a valid entry)
    integer moves_seen = 0;
    wire line_flushed = (moves_seen >= 8);
    always @(posedge clk) begin
        if (line_flushed) equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (line_flushed && keep !== n_keep) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, keep: Verilog %h, netlist %h", $time, keep, n_keep);
        end
        if (line_flushed && out !== n_out) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, out: Verilog %h, netlist %h", $time, out, n_out);
        end
        if (1) moves_seen = moves_seen + 1;
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (2 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


integer sent = 0, checked = 0, wrong = 0;

integer fuzz = 0;                        //(the equal bench: random pixels after the model's, for the compare alone)
always @(posedge clk) begin
    now <= (sent < COUNT) ? cases[sent] : {$urandom, $urandom, $urandom, $urandom};
    sent <= sent + 1;
    //the answer of the pixel sent LATENCY + 1 clocks ago ("now" itself is one register in front of the unit)
    if (sent > LATENCY && checked < COUNT) begin
        if ({keep, out} !== answers[checked]) begin
            wrong = wrong + 1;
            if (wrong <= 5)
                $display("FAIL: pixel %0d (%h): got keep %b colour %h, the model says %b %h", checked, cases[checked],
                         keep, out, answers[checked][32], answers[checked][31:0]);
        end
        checked <= checked + 1;
    end
    if (checked == COUNT && fuzz == 0) begin
        if (wrong == 0) begin own_passed = 1; $display("the Verilog's own checks passed (%0d pixels, bit for bit)", checked); end
        else $display("the Verilog's own checks: WRONG: %0d of %0d pixels differ from the model", wrong, checked);
    end
    if (checked == COUNT) fuzz = fuzz + 1;
    if (fuzz == 200000) $finish;             //(200,000 clocks of random pixels: every input at random on every clock)
end

initial begin
    $readmemh("build/texel_blend/in.hex", cases);
    $readmemh("build/texel_blend/out.hex", answers);
end

endmodule
