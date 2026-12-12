//(2026-12-11) the texture speed switch is ON in this build
`define TX_SKID
// cache_fill.v (textures step 6, 2026-11-17)
// THE TEXTURE CACHE'S FILL BOOKKEEPING: takes the probe's answers (probe.v), asks DDR3 for the missing bursts, and
// puts each burst into the cache at the right moment. Says how many questions are DONE, so the texture unit knows
// when the quad at the front of the big queue has all its texels in the cache.
//
// WHAT COMES IN, all in question order:
//   the probe's answers: "there" (ans_miss = 0) or "fetch ans_burst into ans_place" (ans_miss = 1)
//   the bursts asked for, back from DDR3 in the order asked (rd_valid, rd_data: 16 texels)
// THREE LINES (line_ram.v, block RAM):
//   RECORDS   every answer: {miss, place}              2,048 places
//   REQUESTS  the bursts still to ask DDR3 for          512 places
//   BURSTS    the bursts that have come back            32 places x 256 bits
//
// ASKING: a burst can't be refused once asked for, so the request at the front is only offered to the memory door
// (req_valid, held until req_grant) while fewer than 24 bursts are "out" (asked for and not yet put into the cache):
// the 32-place burst line can never overflow.
//
// DONE counts the questions finished, in order. The record at the front:
//   "there":  done + 1 on the next clock.
//   "fetch":  waits until its burst is at the front of BURSTS and the quad that asked is at the front of the big
//             queue (or the front is a later quad); then fill_valid = 1 with fill_place and fill_data, held until the
//             cache's memories answer fill_done = 1 (the 16 texels are written); then done + 1.
// WHY A FILL WAITS FOR ITS QUAD: the fill replaces the block that was in that place, and a quad further up the queue
// may still need the old one. Each quad carries c = the questions asked up to and including its own (probe_filter.v),
// so "the quad that asked question done + 1 is at the front, or already gone" is: the front's c is more than done.
// (16-bit counts that wrap: compared by their difference, which is always far less than 32,768.)
// The texture unit may read the front quad when done has reached its c (that compare is the texture unit's).
//
// room = 1: the probe may send answers (at least 16 places free in RECORDS and REQUESTS: the probe's stations still
// hold a few when room goes to 0).
// empty = 1 for a clock at the start of a frame, when everything is idle: the lines emptied, done back to 0.

module cache_fill (
    input wire clk,
    input wire empty,

    //===== The probe's answers =====
    input wire ans_valid,
    input wire ans_miss,
    input wire [9:0] ans_place,
`ifdef TX_EARLY
    input wire [15:0] ans_last,
    input wire [15:0] taken_c,
`endif
    input wire [24:0] ans_burst,
    output reg room = 1'b1,

    //===== The memory door (reads only) =====
    output wire req_valid,
    output wire [24:0] req_burst,
    input wire req_grant,
    input wire rd_valid,
    input wire [255:0] rd_data,

    //===== The front of the big queue =====
    input wire front_valid,
    input wire [15:0] front_count,

    //===== Into the cache's memories =====
    output reg fill_valid = 1'b0,
    output wire [9:0] fill_place,
    output wire [255:0] fill_data,
    input wire fill_done,

    output reg [15:0] done = 16'd0,
    output wire idle
);

`ifdef TX_MOST
//(TEXTURE SPEED STUDY) more bursts out at once; the burst line grows to match
localparam MOST_OUT = `TX_MOST;
localparam BURST_BITS = (`TX_MOST > 56) ? 7 : (`TX_MOST > 24) ? 6 : 5;
`else
localparam MOST_OUT = 6'd24;
localparam BURST_BITS = 5;
`endif

//===== The three lines =====
wire record_pop, request_pop, burst_pop;
wire record_valid;
wire [11:0] records_in_line;
`ifdef TX_EARLY
wire [26:0] record;                      //{last use 16, miss, place}
line_ram #(.WIDTH(27), .ADDR_BITS(11)) records (
    .clk(clk), .clear(empty), .push(ans_valid), .in({ans_last, ans_miss, ans_place}), .pop(record_pop),
`else
wire [10:0] record;
line_ram #(.WIDTH(11), .ADDR_BITS(11)) records (
    .clk(clk), .clear(empty), .push(ans_valid), .in({ans_miss, ans_place}), .pop(record_pop),
`endif
    .front(record), .front_valid(record_valid), .in_line(records_in_line)
);

wire request_valid;
wire [9:0] requests_in_line;
wire [24:0] request_front;              //the line's front request (it goes through the holding register below)
line_ram #(.WIDTH(25), .ADDR_BITS(9)) requests (
    .clk(clk), .clear(empty), .push(ans_valid && ans_miss), .in(ans_burst), .pop(request_pop),
    .front(request_front), .front_valid(request_valid), .in_line(requests_in_line)
);

wire burst_valid;
wire [BURST_BITS:0] bursts_in_line;
line_ram #(.WIDTH(256), .ADDR_BITS(BURST_BITS), .SMALL(1)) bursts (
    .clk(clk), .clear(empty), .push(rd_valid), .in(rd_data), .pop(burst_pop),
    .front(fill_data), .front_valid(burst_valid), .in_line(bursts_in_line)
);

always @(posedge clk) room <= (records_in_line < 12'd2032) && (requests_in_line < 10'd496);

//===== Asking =====
`ifdef TX_MOST
reg [7:0] out = 8'd0;                    //(TX_MOST: wider)
`else
reg [5:0] out = 6'd0;                    //bursts asked for and not yet put into the cache
`endif
`ifdef TX_SKID
//(TEXTURE SPEED STUDY) TWO holding registers: the line is popped into the second while the first is offered, so
//requests can go one a clock (the line's pop still depends only on registers, never on the grant)
reg hold_valid = 1'b0, hold2_valid = 1'b0;
reg [24:0] hold_burst, hold2_burst;
assign request_pop = request_valid && (out < MOST_OUT) && !hold2_valid;
assign req_valid = hold_valid;
assign req_burst = hold_burst;
always @(posedge clk) begin
    if (empty) begin hold_valid <= 1'b0; hold2_valid <= 1'b0; end
    else if (!hold_valid) begin
        hold_valid <= request_pop;
        hold_burst <= request_front;
    end else if (req_grant) begin
        hold_valid <= hold2_valid || request_pop;
        hold_burst <= hold2_valid ? hold2_burst : request_front;
        hold2_valid <= 1'b0;
    end else if (request_pop) begin
        hold2_valid <= 1'b1;
        hold2_burst <= request_front;
    end
end
`else
//2026-11-17 THE REQUEST'S HOP: a request leaves the line into a HOLDING REGISTER when that is empty, and is asked
//for from there. Before, "is there a request" (the line's two counters compared) went out to the memory door,
//through its choice and the GPU's outer door, and the grant came back to pop the line (its block RAM's read
//address) in the same clock: 17.7 ns in the whole GPU placed alone (the clock is 12.5). Now the door sees one
//register and its grant clears one register; the line is popped by what is here. The same requests in the same
//order; each a clock later, and at most one every second clock (a fill takes far longer than that).
//"out" counts a request from the clock it leaves the line (so the held one is counted, and idle stays 0).
reg hold_valid = 1'b0;
reg [24:0] hold_burst;
assign request_pop = request_valid && (out < MOST_OUT) && !hold_valid;
assign req_valid = hold_valid;
assign req_burst = hold_burst;
always @(posedge clk) begin
    if (empty) hold_valid <= 1'b0;
    else if (request_pop) hold_valid <= 1'b1;
    else if (req_grant) hold_valid <= 1'b0;
    if (request_pop) hold_burst <= request_front;
end
`endif

//===== Done, and the fills =====
wire record_miss = record[10];
assign fill_place = record[9:0];
wire [15:0] ahead = front_count - done;                       //how far the front quad's count is past done
wire asker_at_front = front_valid && !ahead[15] && (ahead != 16'd0);
wire there = record_valid && !record_miss && !fill_valid;
`ifdef TX_EARLY
//(TEXTURE SPEED STUDY) EARLY FILLS: the old block's last user has been taken (or the asker is at the front, as before)
//WRONG PICTURES (textured_frame_check: the frames of one run differ): probe_filter.v asks no question for a block the
//previous quad also had, so a run of quads can use a block without any question: "last use" misses them. No speed
//gain either (the cache's fill port is the limit after the runs). Kept only as the record of the experiment.
wire [15:0] since_last = taken_c - record[26:11];
wire last_gone = !since_last[15];
wire start_fill = record_valid && record_miss && !fill_valid && burst_valid && (asker_at_front || last_gone);
`else
wire start_fill = record_valid && record_miss && !fill_valid && burst_valid && asker_at_front;
`endif
wire end_fill = fill_valid && fill_done;
assign record_pop = there || end_fill;
assign burst_pop = end_fill;

always @(posedge clk) begin
    if (empty) begin
        fill_valid <= 1'b0;
        done <= 16'd0;
        out <= 0;
    end else begin
        if (start_fill) fill_valid <= 1'b1;
        if (end_fill) fill_valid <= 1'b0;
        if (there || end_fill) done <= done + 16'd1;
`ifdef TX_MOST
        out <= out + {7'd0, request_pop} - {7'd0, end_fill};
`else
        out <= out + {5'd0, request_pop} - {5'd0, end_fill};
`endif
    end
end

//(an answer shows in the lines' counts only on the second clock after it came: ans_before covers the clock between)
reg ans_before = 1'b0;
always @(posedge clk) ans_before <= ans_valid;
assign idle = !record_valid && !request_valid && (records_in_line == 12'd0) && (requests_in_line == 10'd0)
              && (out == 0) && !fill_valid && !ans_valid && !ans_before;

endmodule
