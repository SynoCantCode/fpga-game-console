// texel_ram.v (2026-11-15)
// A memory of 16-bit texels with TWO PLACES (A and B) that work at the same time: on every tick each place can read
// one texel or write one, at its own address. The texture cache is made of these (docs/GPU_textures_plan.md): a quad
// (2 x 2 pixels) needs 16 texels in one clock, 4 from each of the cache's 4 groups; 2 copies of a group x 2 places
// = those 4 reads.
//
// On the chip this is Gowin's "true dual port" block RAM (DPB: 1,024 x 16 bits each; 2,048 texels = 2 of them with a
// pick between). NEW to this design (everything before used one write place + one read place), so it is tested as
// Gowin builds it (tools/part_netlist_check.py) before anything is built on it.
//
// A read takes one clock: the address goes in, the texel comes out on the next tick, and stays until that place's
// next read (a write doesn't change what the place shows).
//
// THE RULE (the chip promises nothing otherwise; GW5A block RAMs have no read-before-write, see tile_bank.v):
//   - never READ an address in the tick the other place WRITES it
//   - never WRITE the same address from both places in one tick
// With COLLISION_JUNK defined (tests only), breaking the rule gives random junk (the read's texel, or the texel
// stored), so a design that breaks it fails its tests instead of working by luck.

module texel_ram #(
    parameter ADDRESS_BITS = 11             //2,048 texels (10 = 1,024: one block RAM)
) (
    input wire clk,

    //===== Place A =====
    input wire a_use,                       //1 = place A does something this tick
    input wire a_write,                     //  1 = write a_texel_in at a_address;  0 = read a_address
    input wire [ADDRESS_BITS-1:0] a_address,
    input wire [15:0] a_texel_in,
    output reg [15:0] a_texel,              //the texel read, one tick after the read

    //===== Place B =====
    input wire b_use,
    input wire b_write,
    input wire [ADDRESS_BITS-1:0] b_address,
    input wire [15:0] b_texel_in,
    output reg [15:0] b_texel
);

reg [15:0] texels [0:(1 << ADDRESS_BITS) - 1];      //the memory

`ifdef COLLISION_JUNK
//(tests only) the rule broken = junk
wire a_writes = a_use && a_write;
wire b_writes = b_use && b_write;
wire same = (a_address == b_address);
always @(posedge clk) begin
    if (a_use) begin
        if (a_write) texels[a_address] <= (b_writes && same) ? $random : a_texel_in;
        else a_texel <= (b_writes && same) ? $random : texels[a_address];
    end
end
always @(posedge clk) begin
    if (b_use) begin
        if (b_write) begin
            if (!(a_writes && same)) texels[b_address] <= b_texel_in;      //(both writing: place A's block stored the junk)
        end else b_texel <= (a_writes && same) ? $random : texels[b_address];
    end
end
`else
//===== Place A: on a tick, if used: write, or read =====
always @(posedge clk) begin
    if (a_use) begin
        if (a_write) texels[a_address] <= a_texel_in;
        else a_texel <= texels[a_address];
    end
end

//===== Place B: the same, on the same memory =====
always @(posedge clk) begin
    if (b_use) begin
        if (b_write) texels[b_address] <= b_texel_in;
        else b_texel <= texels[b_address];
    end
end
`endif

endmodule
