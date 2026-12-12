// tile_bank.v
// One bank of the GPU's tile memory: 512 pixels of 32 bits (a quarter of a 64 x 32 tile): exactly one block RAM.
// Four of these make a tile. Pixel (x, y) lives in bank {y[0], x[0]}, at address {y[4:1], x[5:1]},
// so the 4 pixels of any 2 x 2 block are always in 4 different banks: all 4 lanes can use memory in the same clock.
// One write port and one read port. A read takes one clock: the address goes in, the pixel comes out on the next tick.

module tile_bank (
    input wire clk,

    //writing
    input wire write_enable,
    input wire [8:0] write_address,
    input wire [31:0] write_data,

    //reading
    input wire [8:0] read_address,
    output reg [31:0] read_data
);

reg [31:0] pixels [0:511];      //the memory: 512 pixels

//===== Writing: on a tick, if asked =====
always @(posedge clk) begin
    if (write_enable)
        pixels[write_address] <= write_data;
end

//===== Reading: every tick, the pixel at read_address comes out on the next one =====
//A read of the address being WRITTEN on the same tick: the chip promises nothing (GW5A block RAMs have no
//read-before-write mode; on the board some bits came back already wiped, 2026-11-12). The Verilog's model below
//gives the old value, so a test can't see the problem. With COLLISION_JUNK defined (tests only), such a read gives
//random junk instead: whatever uses it then goes wrong in the test, so a design must never use such a read.
`ifdef COLLISION_JUNK
always @(posedge clk) begin
    if (write_enable && read_address == write_address) read_data <= $random;
    else read_data <= pixels[read_address];
end
`else
always @(posedge clk) begin
    read_data <= pixels[read_address];
end
`endif

endmodule
