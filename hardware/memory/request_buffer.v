// request_buffer.v
// Holds requests on their way to memory: 2 places, first in first out.
// Why: so the two sides don't have to decide together in one clock. On the chip, a long chain of decisions
// (who's asking -> who wins -> pick their 256 data wires -> Gowin's memory controller -> "taken!" back to the asker)
// was too slow for 100 MHz. With this buffer in between:
//   - the asking side only needs "is there room?" (in_ready), which comes straight out of a register (the count)
//   - the taking side sees a request that comes out of a register (one of the 2 slots)
// so each side's decisions start at a register and end at a register.
//
// The 2 places are 2 SLOTS that requests never move out of: a request is written into the slot "write" points at,
// and the oldest one is read from the slot "read" points at. Taking one out only flips the read pointer and lowers the
// count (a few flip-flops), so "taken" doesn't have to reach the slots' hundreds of bits. (An earlier version moved
// the waiting request forward from slot to slot, and "taken" had to switch all of them: too slow on the chip.)
// The same for putting one in: an EMPTY slot copies in_data on every tick, request or not (what's in an empty slot
// doesn't matter). So each slot's hundreds of bits are switched by "this slot is empty", straight from a register,
// and "a request goes in" only has to reach the pointers and the occupied bits.
//
//   tick    in        slot 0    slot 1    read   count   out_ready   what happens
//   1       R1        -         -         0      0       -           R1 -> slot 0
//   2       R2        R1        -         0      1       0           R1 waits (offered); R2 -> slot 1
//   3       (waits)   R1        R2        0      2       1           full (in_ready = 0); R1 taken: read -> 1
//   4       R3        R1(old)   R2        1      1       1           R2 taken: read -> 0; R3 -> slot 0
// Requests still get through one per clock, as long as the taking side takes one per clock.

module request_buffer #(
    parameter WIDTH = 8                    //bits per request
) (
    input wire clk,
    input wire reset,

    //In: a request goes in on a tick with in_valid = 1 and in_ready = 1
    input wire in_valid,
    input wire [WIDTH-1:0] in_data,
    output wire in_ready,

    //Out: the oldest request; it is taken on a tick with out_valid = 1 and out_ready = 1
    output wire out_valid,
    output wire [WIDTH-1:0] out_data,
    input wire out_ready
);

reg [WIDTH-1:0] slot0, slot1;
reg write_at, read_at;                         //which slot is written next / read next
reg [1:0] count;                               //requests held: 0, 1 or 2
reg held0, held1;                              //this slot holds a request (not empty)

//"has room" and "holds a request" as READY-MADE BITS (2026-11-13), worked out one tick early from the count's next
//value: what the arbiter and the clients decide from starts straight at a register. (As "count != 2" / "count != 0"
//each was one more step of logic at the start of the arbiter's longest paths: the GPU crossing's count -> the
//arbiter's credits, failing by 0.83 ns in one layout.) request_buffer_tb checks them against the count every tick.
reg not_full, not_empty;
assign in_ready = not_full;
assign out_valid = not_empty;
assign out_data = read_at ? slot1 : slot0;

//push from the count's own bit, NOT from not_full (2026-11-14 evening, cleanup): the two are always equal (not_full =
//count != 2, and count is 0 .. 2, so count != 2 is !count[1]), but the SENDER's pop is "it holds one AND our not_full":
//with push = in_valid AND not_full, Gowin saw the same two signals and built ONE shared gate, placed at the sender's
//end; with the two buffers 100 columns apart that was 3.9 ns out and 4.3 ns back in one tick (-0.37 ns, build CB
//layout 3). From a different register, the gate can't be shared: each side's stays beside its own registers.
wire push = in_valid && !count[1];
wire pop = out_valid && out_ready;
wire [1:0] count_next = count + push - pop;

always @(posedge clk) begin
    if (reset) begin
        write_at <= 1'b0;
        read_at <= 1'b0;
        count <= 2'd0;
        not_full <= 1'b1;
        not_empty <= 1'b0;
        held0 <= 1'b0;
        held1 <= 1'b0;
    end else begin
        if (push) write_at <= !write_at;
        if (pop) read_at <= !read_at;
        count <= count_next;
        not_full <= (count_next != 2'd2);
        not_empty <= (count_next != 2'd0);
        //a slot fills when a request goes into it, and empties when its request is taken
        //(the slot being filled is always an empty one, so the two never happen to the same slot at once)
        if      (push && !write_at) held0 <= 1'b1;
        else if (pop && !read_at)   held0 <= 1'b0;
        if      (push && write_at)  held1 <= 1'b1;
        else if (pop && read_at)    held1 <= 1'b0;
    end
end

//The data itself (no reset needed: only looked at when held). An empty slot keeps copying in_data.
always @(posedge clk) begin
    if (!held0) slot0 <= in_data;
    if (!held1) slot1 <= in_data;
end

endmodule
