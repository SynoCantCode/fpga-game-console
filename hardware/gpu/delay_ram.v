// delay_ram.v (2026-11-16)
// A number goes in on a tick and the same number comes out DELAY ticks later: what DELAY registers in a row do, kept
// in BLOCK RAM instead of flip-flops.
//
// WHY: setup's line has 24 stations, and everything about the triangle that is only needed at the end (its 3 lines,
// area, box, colour, switches: 487 bits) rode through 22 of them in registers: about 8,000 flip-flops, a seventh
// of the whole design, each only handing its number to the next row. The chip has block RAM to spare and is short
// of room for wiring between logic cells; a block RAM takes its 36 data wires and 5 address wires at ONE place.
// (2026-11-16, the first try used LUT memories, 4 bits each: 136 of them side by side all needing the same address
//  wires: fewer cells, but the build could not be routed. A block RAM holds 36 bits a place: 14 blocks, not 136.)
//
// HOW: a memory of 32 places and one counter. On every tick with "advance" = 1:
//     the number coming in is written at place "at"
//     the place written DELAY - 1 ticks ago is read; it is on "out" after the tick (the block RAM's own read
//     register: reading a block RAM takes a tick)
//     "at" moves on one place (31 is followed by 0)
// A number is written once and read once; nothing moves in between. The place read is never the place being
// written on that tick (DELAY is at least 2): Gowin's block RAM gives no promise for that case.
// "advance" = 0 holds everything still, "out" too (for a line that can wait, like setup's).
// The memory holds nothing known at power-on: whatever says "this number counts" stays in registers with a reset.

module delay_ram #(
    parameter WIDTH = 36,
    parameter DELAY = 18,                //2 .. 32
    parameter START = 0                  //where the counter starts: a different number for each line that
                                         //shares an "advance", or Gowin keeps ONE counter for all of them and
                                         //its wires run across the chip (2026-11-18, build NE_r0: 9.8 ns)
) (
    input wire clk,
    input wire advance,
    input wire [WIDTH-1:0] in,
    output reg [WIDTH-1:0] out
);

//(2026-11-17: LUT memories. Its only users, setup's two rides (17 and 35 bits), took 3 block RAM sites, 1/16 used)
(* syn_ramstyle = "distributed_ram" *) reg [WIDTH-1:0] places [0:31];
(* syn_preserve = 1 *) reg [4:0] at = START;   //(preserve: Gowin shared single BITS of these counters between lines)                                 //where the next number is written
wire [4:0] behind = at - (DELAY - 1);                //the place written DELAY - 1 ticks ago (wraps around 32)

always @(posedge clk) begin
    if (advance) begin
        places[at] <= in;
        out <= places[behind];
        at <= at + 5'd1;
    end
end

endmodule
