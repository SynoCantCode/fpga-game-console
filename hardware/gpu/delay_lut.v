// delay_lut.v (2026-11-17)
// A number goes in on a tick and the same number comes out DELAY ticks later: delay_ram.v's twin for SHORT delays
// (2 .. 16 ticks), kept in LUT memories (16 places) instead of block RAM.
//
// WHY: a block RAM holds 512 places; a delay of 3 - 7 ticks uses 1/16 of one, and a 32 / 36-bit one takes 2 sites.
// The texture path's four delays and the raster's colour delay took 40 block RAM sites that way (build MJ: 306 of
// 340 sites used: the placer has to use far-away block RAMs, and their wide buses crowd the routing). A LUT memory
// holds 16 places x 4 bits in one cell, right beside the logic that uses it.
// (2026-11-16: a LUT-memory delay of 487 bits x 18 ticks for setup did NOT route on a chip that was full; these are
//  shorter, and the chip has more room now. A real build decides.)
// The same rules as delay_ram.v: "advance" = 0 holds everything; the place read is never the place being written
// (DELAY is at least 2); nothing known is in it at power-on.

module delay_lut #(
    parameter WIDTH = 36,
    parameter DELAY = 6,                //2 .. 16
    parameter START = 0                  //where the counter starts: a different number for each line that
                                         //shares an "advance", or Gowin keeps ONE counter for all of them and
                                         //its wires run across the chip (2026-11-18, build NE_r0: 9.8 ns)
) (
    input wire clk,
    input wire advance,
    input wire [WIDTH-1:0] in,
    output reg [WIDTH-1:0] out
);

(* syn_ramstyle = "distributed_ram" *) reg [WIDTH-1:0] places [0:15];
(* syn_preserve = 1 *) reg [3:0] at = START;   //(preserve: Gowin shared single BITS of these counters between lines)                                 //where the next number is written
wire [3:0] behind = at - (DELAY - 1);                //the place written DELAY - 1 ticks ago (wraps around 16)

always @(posedge clk) begin
    if (advance) begin
        places[at] <= in;
        out <= places[behind];
        at <= at + 4'd1;
    end
end

endmodule
