// line_ram.v (2026-11-17)
// A LINE (first in, first out) kept in block RAM, whose FRONT is always showing: "front" is the oldest entry and
// "front_valid" says there is one. "pop" = 1 takes it away; the next one is the front on the very next clock (no
// clock is lost between two entries). The same thing as the line inside probe.v, as a part of its own.
//
// HOW: a block RAM read takes a clock, so the place read on every clock is the front's place, or the one after it
// on the clock the front is popped: the RAM's output register then always holds the front.
// An entry written on this clock is not read on this clock (trap #3: the chip's block RAM promises nothing for a
// read of the place being written; COLLISION_JUNK, tests only, returns junk there): it becomes visible one clock
// later ("written_before").
//
// "in_line" = how many entries are in the line, counting one pushed on the clock before (it is one clock behind a
// push or pop made on this clock): for "is there room" decisions, which must leave a margin anyway.
// Pushing into a full line or popping when front_valid = 0 is the user's mistake: nothing here stops it.

module line_ram #(
    parameter WIDTH = 36,
    parameter ADDR_BITS = 9,             //2^9 = 512 places
    parameter SMALL = 0                  //1 = in LUT memories
) (
    input wire clk,
    input wire clear,                    //1 for a clock: the line is emptied
    input wire push,
    input wire [WIDTH-1:0] in,
    input wire pop,
    output reg [WIDTH-1:0] front,
    output wire front_valid,
    output reg [ADDR_BITS:0] in_line = 0
);

reg [ADDR_BITS:0] write_at = 0;          //(one bit more than a place: the two differ by how many are in the line)
reg [ADDR_BITS:0] read_at = 0;
reg [ADDR_BITS:0] written_before = 0;    //write_at as it was on the clock before
wire [ADDR_BITS:0] read_next = pop ? (read_at + 1'b1) : read_at;
assign front_valid = (read_at != written_before);

//THE MEMORY (SMALL = 1: LUT memories instead of block RAM: for a short, wide line such as the fill's burst buffer:
//32 places x 256 bits took 16 block RAM sites, 1/16 used). The same reads and writes either way.
generate
    if (SMALL) begin : in_luts
        reg [WIDTH-1:0] places [0:(1 << ADDR_BITS) - 1] /* synthesis syn_ramstyle = "distributed_ram" */;
        always @(posedge clk) begin
            if (push) places[write_at[ADDR_BITS-1:0]] <= in;
`ifdef COLLISION_JUNK
            front <= (push && write_at[ADDR_BITS-1:0] == read_next[ADDR_BITS-1:0]) ? {(WIDTH / 32 + 1){$random}} : places[read_next[ADDR_BITS-1:0]];
`else
            front <= places[read_next[ADDR_BITS-1:0]];
`endif
        end
    end else begin : in_block_ram
        reg [WIDTH-1:0] places [0:(1 << ADDR_BITS) - 1] /* synthesis syn_ramstyle = "block_ram" */;
        always @(posedge clk) begin
            if (push) places[write_at[ADDR_BITS-1:0]] <= in;
`ifdef COLLISION_JUNK
            front <= (push && write_at[ADDR_BITS-1:0] == read_next[ADDR_BITS-1:0]) ? {(WIDTH / 32 + 1){$random}} : places[read_next[ADDR_BITS-1:0]];
`else
            front <= places[read_next[ADDR_BITS-1:0]];
`endif
        end
    end
endgenerate

always @(posedge clk) begin
    if (clear) begin
        write_at <= 0;
        read_at <= 0;
        written_before <= 0;
        in_line <= 0;
    end else begin
        if (push) write_at <= write_at + 1'b1;
        read_at <= read_next;
        written_before <= write_at;
        in_line <= write_at - read_at;
    end
end

endmodule
