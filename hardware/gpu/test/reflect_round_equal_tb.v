// old: ((p + 4096) >>> 13) - v ; new: (p >>> 13) - v + p[12]  (one adder with carry-in); both then held to +-16384
module round_tb;
function signed [15:0] hold_one(input signed [33:0] a);
    hold_one = (a > 34'sd16384) ? 16'sd16384 : (a < -34'sd16384) ? -16'sd16384 : a[15:0];
endfunction
reg signed [31:0] p; reg signed [15:0] v;
wire signed [33:0] old_now = (($signed({{2{p[31]}}, p}) + 34'sd4096) >>> 13) - v;
wire signed [33:0] new_now = ($signed({{2{p[31]}}, p}) >>> 13) - v + `BUG $signed({33'd0, p[12]});
integer i, bad; reg [15:0] a, b;
initial begin
    bad = 0;
    for (i = 0; i < 4000000; i = i + 1) begin
        p = $random; v = $random;
        if (i % 4 == 1) p = {$random} % 65536 - 32768;
        if (i % 4 == 2) p = (i % 8 == 2) ? 32'sh7fffffff - ($random & 32'hffff) : 32'sh80000000 + ($random & 32'hffff);
        if (i % 4 == 3) p = ($random & 32'hffffe000) | (($random & 1) ? 32'h1000 : 32'h0fff);
        #1; a = hold_one(old_now); b = hold_one(new_now);
        if (a !== b || old_now !== new_now) bad = bad + 1;
    end
    $display("%0d of 4000000 different", bad); $finish;
end
endmodule
