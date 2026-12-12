// gpu_memory_door.v
// The whole GPU has one door to memory (the arbiter's port 2). Four parts of it use DDR3:
//   the back half:          reads shelves and cards, writes finished tiles (it has its own share inside: gpu_port_share)
//   the command processor:  reads the command list and the shapes
//   binning:                writes shelves
//   setup:                  writes cards
// One request at a time is TAKEN INTO THE DOOR'S BUFFER (2 places, request_buffer.v; that is the part's "grant"); whose
// turn it is, is decided a clock ahead (see "WHOSE TURN" below), in this order: the back half (it's drawing the frame on its way to the screen), the command processor, binning, setup.
// The door offers the oldest one to the arbiter FROM THE BUFFER. Why the buffer: on the real chip, the GPU's parts
// chained straight into the arbiter (and the arbiter's "granted" straight back into them) were too slow for 100 MHz.
// Now the arbiter sees a request coming out of a register, and the parts' grant only depends on "is there room",
// which also comes out of a register. Requests still go through one per clock.
// Two parts READ, and answers come back in the order the arbiter took the reads. So for every read the arbiter takes,
// a note goes into a small queue ("whose read was it"); each answer goes to the reader at the front of the queue.
// The answers go out from registers (one clock later), so looking up "whose" gets a clock of its own and the readers'
// logic starts from a register.

module gpu_memory_door (
    input wire clk,
    input wire reset,

    //The back half
    input wire back_req,
    input wire [2:0] back_cmd,
    input wire [28:0] back_addr,
    input wire [255:0] back_data,
    input wire [31:0] back_mask,
    output wire back_grant,
    output reg back_rd_valid,

    //The command processor (reads only)
    input wire cp_req,
    input wire [2:0] cp_cmd,
    input wire [28:0] cp_addr,
    output wire cp_grant,
    output reg cp_rd_valid,

    //Binning
    input wire bin_req,
    input wire [2:0] bin_cmd,
    input wire [28:0] bin_addr,
    input wire [255:0] bin_data,
    input wire [31:0] bin_mask,
    output wire bin_grant,

    //Setup
    input wire setup_req,
    input wire [2:0] setup_cmd,
    input wire [28:0] setup_addr,
    input wire [255:0] setup_data,
    input wire [31:0] setup_mask,
    output wire setup_grant,

    //The arbiter's port 2
    output wire req,
    output wire [2:0] cmd,
    output wire [28:0] addr,
    output wire [255:0] wr_data,
    output wire [31:0] wr_mask,
    input wire grant,
    input wire rd_valid,
    input wire [255:0] rd_data,

    //The answer, a clock later, to both readers on the same wires (only the owner's rd_valid is 1)
    output reg [255:0] answer_data
);

localparam CMD_READ = 3'b001;

//===== The door's buffer: requests waiting for the arbiter =====
localparam ENTRY = 1 + 3 + 29 + 256 + 32;      //whose (1 = the command processor), cmd, addr, data, mask
wire room;                                     //the buffer can take a request this tick
wire [ENTRY-1:0] out_entry;
wire out_by_cp = out_entry[ENTRY-1];
wire [2:0] out_cmd = out_entry[ENTRY-2 -: 3];

//WHOSE TURN is decided a clock ahead, from who is asking now, and kept in a register (one bit per part). On the next
//tick the part whose turn it is goes in, if it's still asking. Why: deciding and steering in the same clock meant one
//part's request (e.g. the command processor's) decided whether ANOTHER part (setup) got its grant, and switched the
//selector for all 320 bits of the request: too long for 100 MHz on the chip. Now each part's grant depends only on
//its own request and two registers, and the selector is switched by a register.
//(The cost: when a part stops asking right after its turn was given, that next tick goes unused.)
reg turn_back, turn_cp, turn_bin, turn_setup;

//RUNS AT THE DOOR (2026-11-13, more triangles): a part whose turn it is KEEPS it while it still asks, for up to RUN
//grants, then the order decides again. Why: Gowin's DDR3 controller keeps ONE row open (the DDR3 benchmark, on the
//board); each part's requests go along in order by themselves, but the door hopped between parts every burst, so
//almost every burst changed rows (~9 ticks for a write, ~6 for a read, against 1). The speed model: the front half
//21.75 -> 12.1 ms at 32,768 triangles. 8: longer runs gained almost nothing (16: 12.0).
//(2026-12-11, with setup's write queue: 16. The queue sends its bursts in runs of 8 or more; with RUN 8 each run was
//cut in two, and the back half came in between: one more row change each time. The speed model, the front half at
//32,768 triangles all on the screen: 9.99 -> 8.36 ms; at 41,472: 13.65 -> 13.07. The back half: +0.1 ms.)
localparam RUN = 16;
reg [4:0] run_left;
wire owner_asks = (turn_back && back_req) || (turn_cp && cp_req) || (turn_bin && bin_req) || (turn_setup && setup_req);
wire keep = (run_left != 0) && owner_asks;
always @(posedge clk) begin
    if (reset) begin
        turn_back <= 1'b0;  turn_cp <= 1'b0;  turn_bin <= 1'b0;  turn_setup <= 1'b0;
        run_left <= 0;
    end else if (keep) begin
        if (room) run_left <= run_left - 1'b1;
    end else begin
        turn_back  <= back_req;
        turn_cp    <= !back_req && cp_req;
        turn_bin   <= !back_req && !cp_req && bin_req;
        turn_setup <= !back_req && !cp_req && !bin_req && setup_req;
        run_left <= RUN - 1;
    end
end

wire pick_back  = turn_back  && back_req;
wire pick_cp    = turn_cp    && cp_req;
wire pick_bin   = turn_bin   && bin_req;
wire pick_setup = turn_setup && setup_req;

assign back_grant  = room && pick_back;
assign cp_grant    = room && pick_cp;
assign bin_grant   = room && pick_bin;
assign setup_grant = room && pick_setup;

request_buffer #(.WIDTH(ENTRY)) waiting (
    .clk(clk), .reset(reset),
    .in_valid(pick_back || pick_cp || pick_bin || pick_setup),
    .in_data({turn_cp,
              turn_back ? back_cmd  : turn_cp ? cp_cmd  : turn_bin ? bin_cmd  : setup_cmd,
              turn_back ? back_addr : turn_cp ? cp_addr : turn_bin ? bin_addr : setup_addr,
              turn_back ? back_data : turn_bin ? bin_data : setup_data,
              turn_back ? back_mask : turn_bin ? bin_mask : setup_mask}),
    .in_ready(room),
    .out_valid(req), .out_data(out_entry), .out_ready(grant)
);

assign cmd = out_cmd;
assign addr = out_entry[ENTRY-5 -: 29];
assign wr_data = out_entry[32 +: 256];
assign wr_mask = out_entry[31:0];

//===== Whose read was it: 1 = the command processor, 0 = the back half =====
reg whose [0:63];
reg [5:0] w_in, w_out;
wire read_sent = grant && req && (out_cmd == CMD_READ);

always @(posedge clk) begin
    if (reset) begin
        w_in <= 0;
        w_out <= 0;
    end else begin
        if (read_sent) begin
            whose[w_in] <= out_by_cp;
            w_in <= w_in + 1'b1;           //6 bits: wraps after 63 by itself
        end
        if (rd_valid) w_out <= w_out + 1'b1;
    end
end

always @(posedge clk) begin
    if (reset) begin
        cp_rd_valid <= 1'b0;
        back_rd_valid <= 1'b0;
    end else begin
        cp_rd_valid   <= rd_valid && whose[w_out];
        back_rd_valid <= rd_valid && !whose[w_out];
    end
    answer_data <= rd_data;
end

endmodule
