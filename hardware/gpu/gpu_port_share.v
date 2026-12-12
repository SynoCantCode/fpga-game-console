//(2026-12-11) the texture speed switch is ON in this build
`define TX_RUN 8
// gpu_port_share.v
// The GPU's back half has one door to memory (the arbiter's port 2, through gpu_memory_door.v). Three parts use it:
//   the controller:    READS shelves and cards
//   the write-out:     WRITES finished tiles
//   the texture path:  READS texture bursts (2026-11-17, textures; cache_fill.v inside texture_path.v)
// This passes one of them through at a time. All three hold their request until it's granted, so switching between
// them is safe on any tick.
// WHO GOES FIRST when more than one asks: the write-out (a finished tile must leave before the next one can be
// swapped in), then the texture path (the quad at the front of its queue is standing still until its burst is in),
// then the controller; except that the controller keeps going for a run of grants once it has started (RUNS, below),
// and that the texture path and the controller take turns when both ask (so neither keeps the other out).
//
// READ ANSWERS come back in the order the reads were granted. A note of who asked goes into a small line ("whose",
// 256 places: the controller has at most 128 reads out, the texture path 24); each answer goes to the part at the
// front of that line, one clock later, from registers (as gpu_memory_door.v does it: the lookup gets a clock of its
// own). The controller and the texture path share the answer's data wires; each has its own "valid".

module gpu_port_share (
    input wire clk,
    input wire reset,
    //The controller (reads)
    input wire ctrl_req,
    input wire [2:0] ctrl_cmd,
    input wire [28:0] ctrl_addr,
    output wire ctrl_grant,
    output reg ctrl_rd_valid,

    //The write-out (writes)
    input wire wo_req,
    input wire [2:0] wo_cmd,
    input wire [28:0] wo_addr,
    input wire [255:0] wo_data,
    input wire [31:0] wo_mask,
    output wire wo_grant,

    //The texture path (reads)
    input wire tex_req,
    input wire [28:0] tex_addr,
    output wire tex_grant,
    output reg tex_rd_valid,

    //The arbiter's port 2
    output wire req,
    output wire [2:0] cmd,
    output wire [28:0] addr,
    output wire [255:0] wr_data,
    output wire [31:0] wr_mask,
    input wire grant,
    input wire rd_valid,
    input wire [255:0] rd_data,
    output reg [255:0] answer_data           //the answer's data, beside ctrl_rd_valid / tex_rd_valid
);

localparam CMD_READ = 3'b001;

//RUNS (2026-11-13, more triangles; the same reason as the GPU's memory door): whoever had the last grant keeps going
//while it still asks, up to RUN grants in a row; otherwise the write-out first, as before. (Speed model: the back half
//18.9 -> 17.5 ms at 32,768 triangles.)
localparam RUN = 8;
reg last_ctrl;                     //the last grant went to the controller
reg [4:0] run_left;                //grants left in its run
wire stick_ctrl = last_ctrl && (run_left != 0) && ctrl_req;
//(the texture path and the controller take turns when both ask: after a texture grant the controller goes, and
// gets its run; so neither can keep the other out)
reg last_tex;                      //the last grant went to the texture path
`ifdef TX_RUN
//(TEXTURE SPEED STUDY) the texture path gets RUNS too: after a texture grant it keeps the door while it still asks, up
//to TX_RUN grants in a row, even when the write-out asks (each switch between the two is a DDR3 row change)
reg [5:0] tex_left;                //texture grants left in its run
reg tex_run;                       //the last grant went to the texture path (writes included)
`ifdef TX_TEXFIRST
//(TX_TEXFIRST) the texture path before the write-out: the tile being drawn waits on its texels, while the tile
//being written out only has to be gone by the end of this one
wire stick_tex = tex_req;
`else
wire stick_tex = tex_run && (tex_left != 0) && tex_req;
`endif
wire pick_writeout = wo_req && !stick_ctrl && !stick_tex;
wire pick_tex = tex_req && !stick_ctrl && (stick_tex || (!wo_req && !(last_tex && ctrl_req)));
always @(posedge clk) begin
    if (reset) begin tex_run <= 1'b0; tex_left <= 0; end
    else if (grant && req) begin
        tex_run <= pick_tex;
        tex_left <= (pick_tex && tex_run && tex_left != 0) ? tex_left - 1'b1 : (`TX_RUN - 1);
    end
end
`else
wire pick_writeout = wo_req && !stick_ctrl;
wire pick_tex = tex_req && !stick_ctrl && !wo_req && !(last_tex && ctrl_req);
`endif
wire pick_ctrl = !pick_writeout && !pick_tex;
always @(posedge clk) begin
    if (reset) begin
        last_ctrl <= 1'b0;
        last_tex <= 1'b0;
        run_left <= 0;
    end else if (grant && req) begin
        if (pick_tex) run_left <= 0;                                                //(the texture path: no runs)
        else if (pick_writeout == !last_ctrl && run_left != 0) run_left <= run_left - 1'b1;   //the same one again
        else run_left <= RUN - 1;                                                   //a new run
        last_ctrl <= pick_ctrl;
        if (!pick_writeout) last_tex <= pick_tex;      //(a write in between doesn't change whose turn it is)
    end
end

assign req      = ctrl_req || wo_req || tex_req;
assign cmd      = pick_writeout ? wo_cmd  : pick_tex ? CMD_READ : ctrl_cmd;
assign addr     = pick_writeout ? wo_addr : pick_tex ? tex_addr : ctrl_addr;
assign wr_data  = wo_data;
assign wr_mask  = wo_mask;

assign wo_grant   = grant && pick_writeout;
assign tex_grant  = grant && pick_tex;
assign ctrl_grant = grant && pick_ctrl;

//===== Whose read was it =====
reg whose [0:255];                 //1 = the texture path's
reg [7:0] w_in, w_out;
wire read_granted = grant && req && !pick_writeout;        //(the write-out never reads; the other two only read)
always @(posedge clk) begin
    if (reset) begin
        w_in <= 8'd0;
        w_out <= 8'd0;
        ctrl_rd_valid <= 1'b0;
        tex_rd_valid <= 1'b0;
    end else begin
        if (read_granted) begin
            whose[w_in] <= pick_tex;
            w_in <= w_in + 8'd1;
        end
        if (rd_valid) w_out <= w_out + 8'd1;
        ctrl_rd_valid <= rd_valid && !whose[w_out];
        tex_rd_valid <= rd_valid && whose[w_out];
    end
    answer_data <= rd_data;
end

endmodule
