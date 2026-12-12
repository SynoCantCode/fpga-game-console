`timescale 1ns/1ps
// delay_split_equal_tb.v (2026-12-05, fix J): a delay_ram of 22 against a register + a delay_ram of 21 (setup.v's
// ride_value): the same input and the same random "advance"; after the first 22 moving clocks (the memory holds
// nothing known before) the two outputs must be the same on every clock.
module delay_split_equal_tb;
    reg clk = 0; always #5 clk = !clk;
    reg advance = 0;
    reg [34:0] in = 0;
    wire [34:0] out_one, out_split;
    delay_ram #(.WIDTH(35), .DELAY(22), .START(1)) one (.clk(clk), .advance(advance), .in(in), .out(out_one));
    reg [34:0] first;
    always @(posedge clk) if (advance) first <= in;
    delay_ram #(.WIDTH(35), .DELAY(21), .START(1)) split (.clk(clk), .advance(advance), .in(first), .out(out_split));
    integer moves = 0, compared = 0, different = 0, k;
    always @(posedge clk) if (advance) moves = moves + 1;
    always @(negedge clk) if (moves > 23) begin
        compared = compared + 1;
        if (out_one !== out_split) different = different + 1;
    end
    initial begin
        for (k = 0; k < 400000; k = k + 1) begin
            @(negedge clk);
            #1 advance = ($urandom % 4) != 0;
            in = {$urandom, $urandom};
        end
        $display("%0d clocks compared, %0d different", compared, different);
        if (different == 0 && compared > 300000) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
