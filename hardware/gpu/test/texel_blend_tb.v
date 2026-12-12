// texel_blend_tb.v: texel_blend against the Python model (test/texture/tex_blend.py), bit for bit.
// texel_blend_check.py writes build/texel_blend/in.hex (a pixel a line) and out.hex (the model's keep and colour).
// A new pixel goes in EVERY clock; each answer is compared 4 clocks later.
`timescale 1ns / 1ps
module texel_blend_tb;

localparam COUNT = 24000;
localparam LATENCY = 4;

reg clk = 0;
always #5 clk = ~clk;

//(112 bits since 2026-11-20: + the reflection number; 116 (2026-12-11): + the rank)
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

integer sent = 0, checked = 0, wrong = 0;

always @(posedge clk) begin
    now <= (sent < COUNT) ? cases[sent] : 116'd0;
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
    if (checked == COUNT) begin
        if (wrong == 0) $display("PASSED: every check is right (%0d pixels, bit for bit)", checked);
        else $display("FAILED: %0d of %0d pixels differ from the model", wrong, checked);
        $finish;
    end
end

initial begin
    $readmemh("build/texel_blend/in.hex", cases);
    $readmemh("build/texel_blend/out.hex", answers);
end

endmodule
