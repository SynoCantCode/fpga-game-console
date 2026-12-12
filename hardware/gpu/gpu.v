// gpu.v
// The whole GPU, as one block for the console: the command processor, the front half and the back half, with one
// door to memory.
//
//   COMMAND PROCESSOR:          reads the command list (matrices, shapes, END FRAME ...) from DDR3, runs the frames
//   FRONT HALF (per triangle):  shapes in 3D -> projection -> setup -> binning -> cards + shelves in DDR3
//   BACK HALF (tile by tile):   cards + shelves -> controller -> card prep -> raster -> tile memory -> write-out
//                               -> a frame buffer in DDR3
//
// The two halves work on different frames at the same time: while the back half draws frame N from one set of
// cards + shelves (A or B), the front half fills the other set with frame N + 1. The three frame buffers are kept by
// frame_buffers.v (in the display): the GPU draws into a free one; the TV shows the newest finished one.
//
// Using it: put a command list in DDR3, then write its address to the DOORBELL register (= "go"). The GPU then draws
// frame after frame, at the TV's pace, until the list says STOP (a list that JUMPs back to its top runs forever).
// The registers (gpu_registers.v): DOORBELL, FRAMES_DRAWN, ERRORS, NEAR_LIMIT, BACKGROUND, MISC.
// The lens is fixed (FOCAL: 738 pixels per unit at distance 1 = a 52-degree view); games zoom in their matrices.

module gpu #(
    parameter [24:0] SHELF_BURSTS = 25'd2048,
    parameter [15:0] FOCAL = 16'd738,
    parameter [24:0] CARDS_A = 25'd0,          //the two sets of cards and shelves, in bursts (see MAP.md)
    parameter [24:0] SHELVES_A = 25'd0,
    parameter [24:0] CARDS_B = 25'd0,
    parameter [24:0] SHELVES_B = 25'd0
) (
    input wire clk,
    input wire reset,

    //===== The registers (the CPU's device window later; the start-up loader for now) =====
    input wire reg_write,                    //1 for one clock: write reg_wdata to reg_offset
    input wire reg_read,                     //1 for one clock: reg_rdata shows reg_offset's value next clock
    input wire [5:0] reg_offset,
    input wire [31:0] reg_wdata,
    output wire [31:0] reg_rdata,
    output wire stopped,                     //1 = not running (not started, or a STOP was reached)

    //===== The frame buffers (frame_buffers.v) and the TV =====
    input wire buffer_ok,
    input wire [24:0] buffer_start,
    output wire buffer_begin,
    output wire buffer_end,
    input wire tv_frame,                     //1 for one clock: the TV started a new frame

    //===== How it's going =====
    output wire front_busy,
    output wire draw_busy,
    output wire [31:0] dropped_near,
    output wire [31:0] dropped_too_far_out,
    output wire [31:0] dropped_back,
    output wire [31:0] dropped_flat,
    output wire [31:0] dropped_off_screen,
    output wire [16:0] cards_made,
    output wire overflow,                    //too many triangles, or a full shelf (an error)

    //===== The arbiter's port 2 =====
    output wire mem_req,
    output wire [2:0] mem_cmd,
    output wire [28:0] mem_addr,
    output wire [255:0] mem_wr_data,
    output wire [31:0] mem_wr_mask,
    input wire mem_grant,
    input wire mem_rd_valid,
    input wire [255:0] mem_rd_data
);

//===== The registers =====
wire list_waiting, list_taken, switch_wanted, switch_done;
wire [24:0] next_list;
wire front_begin, draw_start;
wire [15:0] focal = FOCAL;
//(clipping, 2026-11-18) the side limits for the clipper: how far off the screen a corner may be, as |X| / Z, Q16.16
//= (21,760 - 64) x 4,096 / the zoom (test/clip/clip_model.py side_limit_k), held under 2^21. The zoom is fixed, so
//this is worked out when the chip is built: no divider. (738 -> 120,415 = 1.84; the screen's edge is at 0.87.)
localparam [26:0] SIDE_K_WHOLE = 27'd88866816 / FOCAL;
wire [20:0] side_k = (SIDE_K_WHOLE > 27'd2097151) ? 21'd2097151 : SIDE_K_WHOLE[20:0];
wire [31:0] clip_lost;                    //triangles the clipping really lost (none expected; proposed for ERRORS bit 2)
wire [31:0] near, clear_colour;
wire fogged;                              //the FOGGED switch, from the command processor (fog, 2026-11-13)
wire textured;                            //(textures, 2026-11-15) this triangle is textured: its slot, its corners' u, v
wire [7:0] texture_slot;
wire [191:0] uvs;
wire [23:0] fog_colour;                   //fog's settings, from the registers to the back half's raster
wire fog_table_write;
wire [7:0] fog_table_row;
wire [15:0] fog_table_word;
wire [1:0] lamp_table_write;              //(the lamps' fade tables, 2026-11-15)
wire [7:0] lamp_table_row;
wire [15:0] lamp_table_word;
wire [1:0] shine_table_write;             //(shine's tables and strengths, 2026-11-18: SHINE_TABLE -> the light unit)
wire [10:0] shine_table_row;
wire [15:0] shine_table_word;
wire [1:0] shine;                         //this triangle's shine kind (the SHINE command), to projection
wire [1:0] reflect;                       //(2026-11-20) its reflect kind (the REFLECT command), to projection
wire reflect_valid, reflect_ready;        //(2026-11-20) a REFLECT SETUP (its numbers ride on "lights": bits 0 - 171)

//The reset, one register copy per part (2026-11-12): one reset wire reaching every part across the chip was a
//slow path (reset -> the command processor, -0.06 ns). Each copy is one tick behind "reset", so every part still
//leaves reset on the same tick. syn_preserve: so the tool keeps them as separate copies.
(* syn_preserve = 1 *) reg [7:0] reset_c = 8'hFF;
always @(posedge clk) reset_c <= {8{reset}};

wire [2:0] perf_select;                  //(the speed counters: gpu_perf.v, register PERF 0x1C)
wire [31:0] perf_value;
wire [4:0] back_perf;

//the texture slots' write port: from the registers to the back half's texture_slots.v (2026-11-17)
wire texture_slot_write;
wire [7:0] texture_slot_number;
wire [43:0] texture_slot_description;      //(44 bits since 2026-11-20: + the reflection strength)
wire texture_error;                      //1 for a clock: the texture path met a wide quad (to ERRORS bit 4)
wire speed_a, speed_b;                   //(2026-11-21) the raster speed-ups' switches (register MISC): to the back half

gpu_registers registers (
    .clk(clk), .reset(reset_c[0]),
    .write(reg_write), .read(reg_read), .offset(reg_offset), .wdata(reg_wdata), .rdata(reg_rdata),
    .list_waiting(list_waiting), .next_list(next_list), .list_taken(list_taken),
    .switch_wanted(switch_wanted), .switch_done(switch_done),
    .front_begin(front_begin), .draw_begin(draw_start), .near(near), .clear_colour(clear_colour),
    .fog_colour(fog_colour), .fog_table_write(fog_table_write), .fog_table_row(fog_table_row), .fog_table_word(fog_table_word),
    .lamp_table_write(lamp_table_write), .lamp_table_row(lamp_table_row), .lamp_table_word(lamp_table_word),
    .shine_table_write(shine_table_write), .shine_table_row(shine_table_row), .shine_table_word(shine_table_word),
    .texture_slot_write(texture_slot_write), .texture_slot_number(texture_slot_number),
    .texture_slot_description(texture_slot_description), .speed_a(speed_a), .speed_b(speed_b),
    .stopped(stopped), .frame_finished(buffer_end), .overflow(overflow), .texture_error(texture_error),
    .dropped_near(dropped_near), .dropped_too_far_out(dropped_too_far_out),
    .perf_select(perf_select), .perf_value(perf_value)
);

//===== The command processor =====
wire matrix_valid, matrix_ready, tri_valid, tri_ready;
wire [415:0] matrix;                      //(+ the normal scale for lighting)
wire [89:0] normals;                      //(lighting, 2026-11-13)
wire lit, lights_valid, lights_ready;
wire [311:0] lights;
wire lamps_valid, lamps_ready;            //(the LAMPS command, 2026-11-15)
wire [255:0] lamps;
wire [287:0] corners;
wire [95:0] colour;                       //the 3 corners' colours (corner k at bits 32 x k)
wire [3:0] switches;
wire [1:0] blend;                         //(transparency, 2026-11-19) the triangle's blend mode, beside its switches
wire front_end;
reg front_done;
wire [24:0] front_cards, front_shelves;
wire draw_done;
wire [24:0] draw_cards, draw_shelves, frame_buffer;
wire [255:0] answer_data;                 //read answers, from the memory door (a clock after the arbiter's)
wire cp_req, cp_grant, cp_rd_valid;                 //the command processor's side of its request buffer
wire [2:0] cp_cmd;
wire [28:0] cp_addr;
wire door_cp_req, door_cp_grant;                    //the memory door's side
wire [2:0] door_cp_cmd;
wire [28:0] door_cp_addr;

//The back half's "busy", a tick late, from a register (2026-11-12, as main's e0b1f11): straight from the tile
//controller's state into the command processor's "start the next frame" decision (and its 25-bit frame_buffer load)
//was the GPU's slowest path at 80 MHz (0.07 ns to spare in layout 3). Safe a tick late: after starting a frame the
//command processor's own draw_start holds it back, and it can't try again before the front half finishes another
//whole frame; a finished frame's next start just comes 1 tick later.
reg draw_busy_late;
always @(posedge clk) draw_busy_late <= draw_busy;

command_processor #(.CARDS_A(CARDS_A), .SHELVES_A(SHELVES_A), .CARDS_B(CARDS_B), .SHELVES_B(SHELVES_B)) commands (
    .clk(clk), .reset(reset_c[1]),
    .list_waiting(list_waiting), .next_list(next_list), .list_taken(list_taken),
    .switch_wanted(switch_wanted), .switch_done(switch_done), .stopped(stopped),
    .mem_req(cp_req), .mem_cmd(cp_cmd), .mem_addr(cp_addr), .mem_grant(cp_grant),
    .mem_rd_valid(cp_rd_valid), .mem_rd_data(answer_data),
    .matrix_valid(matrix_valid), .matrix_ready(matrix_ready), .matrix(matrix),
    .tri_valid(tri_valid), .tri_ready(tri_ready), .corners(corners), .colour(colour), .switches(switches), .blend(blend),
    .normals(normals), .lit(lit), .shine(shine), .reflect(reflect), .reflect_valid(reflect_valid), .reflect_ready(reflect_ready), .fogged(fogged), .textured(textured), .texture_slot(texture_slot), .uvs(uvs), .lights_valid(lights_valid), .lights_ready(lights_ready), .lights(lights),
    .lamps_valid(lamps_valid), .lamps_ready(lamps_ready), .lamps(lamps),
    .front_begin(front_begin), .front_cards(front_cards), .front_shelves(front_shelves),
    .front_end(front_end), .front_done(front_done),
    .draw_start(draw_start), .draw_cards(draw_cards), .draw_shelves(draw_shelves), .frame_buffer(frame_buffer),
    .draw_done(draw_done), .draw_busy(draw_busy_late),
    .buffer_ok(buffer_ok), .buffer_start(buffer_start), .buffer_begin(buffer_begin), .buffer_end(buffer_end),
    .tv_frame(tv_frame)
);

//===== projection -> setup =====
wire proj_valid, proj_ready, proj_busy;
wire signed [15:0] px0, py0, px1, py1, px2, py2;
wire [31:0] pz0, pz1, pz2;
wire [95:0] pcolour;                      //the 3 corners' colours, from projection
wire [3:0] pswitches;
wire [1:0] pblend;                        //the blend mode, from projection to setup
wire pfogged;                             //the fogged switch, from projection to setup
wire ptextured;                           //(textures, 2026-11-15) the texture numbers, from projection to setup
wire [7:0] ptexture_slot;
wire [191:0] puvs;

projection project (
    .clk(clk), .reset(reset_c[2]), .focal(focal), .near(near), .side_k(side_k),
    .matrix_valid(matrix_valid), .matrix_ready(matrix_ready), .matrix(matrix),
    .tri_valid(tri_valid), .tri_ready(tri_ready), .corners(corners), .colour_in(colour), .switches_in(switches), .blend_in(blend),
    .normals_in(normals), .lit_in(lit), .shine_in(shine), .fogged_in(fogged), .textured_in(textured), .texture_slot_in(texture_slot), .uvs_in(uvs), .lights_valid(lights_valid), .lights_ready(lights_ready), .lights(lights),
    .reflect_in(reflect), .reflect_valid(reflect_valid), .reflect_ready(reflect_ready), .reflect_setup(lights[171:0]),
    .lamps_valid(lamps_valid), .lamps_ready(lamps_ready), .lamps(lamps),
    .lamp_table_write(lamp_table_write), .lamp_table_row(lamp_table_row), .lamp_table_word(lamp_table_word),
    .shine_table_write(shine_table_write), .shine_table_row(shine_table_row), .shine_table_word(shine_table_word),
    .out_valid(proj_valid), .out_ready(proj_ready),
    .x0(px0), .y0(py0), .x1(px1), .y1(py1), .x2(px2), .y2(py2), .z0(pz0), .z1(pz1), .z2(pz2),
    .colour(pcolour), .switches(pswitches), .blend(pblend), .fogged(pfogged),
    .textured(ptextured), .texture_slot(ptexture_slot), .uvs(puvs),
    .busy(proj_busy), .dropped_near(dropped_near), .dropped_too_far_out(dropped_too_far_out), .clip_lost(clip_lost)
);

//===== The TRIANGLE BUFFER between projection and setup (2026-12-03, harden 4: timing rule 4, a register at the boundary) =====
//Setup's "I can take a triangle" (h_free) comes from its pass counter and the card side's advance; projection's
//handing-on logic used it the same tick, and setup's triangle registers (81 of them on one enable) were loaded from
//the answer: in every IOB build h_pass -> issue -> projection -> setup's tu/tv enables was a top failing path
//(H1_r2: -0.50 ns at the 12.0 ns target, with a 3.7 ns wire at the end). With 2 places in between, projection sees
//"room" straight from a register and setup sees a triangle straight from a register. One tick later per triangle;
//still one triangle a tick.
wire st_valid, st_ready;                  //setup's side of the buffer
wire signed [15:0] sx0, sy0, sx1, sy1, sx2, sy2;
wire [31:0] sz0, sz1, sz2;
wire [95:0] scolour;
wire [3:0] sswitches;
wire [1:0] sblend;
wire sfogged;
wire stextured;
wire [7:0] stexture_slot;
wire [191:0] suvs;

request_buffer #(.WIDTH(6 * 16 + 3 * 32 + 96 + 4 + 2 + 1 + 1 + 8 + 192)) triangle_buffer (
    .clk(clk), .reset(reset_c[3]),
    .in_valid(proj_valid), .in_ready(proj_ready),
    .in_data({px0, py0, px1, py1, px2, py2, pz0, pz1, pz2, pcolour, pswitches, pblend, pfogged, ptextured, ptexture_slot, puvs}),
    .out_valid(st_valid), .out_ready(st_ready),
    .out_data({sx0, sy0, sx1, sy1, sx2, sy2, sz0, sz1, sz2, scolour, sswitches, sblend, sfogged, stextured, stexture_slot, suvs})
);

//===== setup -> binning =====
reg setup_end, bin_end;
wire setup_flushed, setup_busy, setup_overflow;
wire card_valid, card_ready;                       //setup's side of the card buffer
wire [16:0] card_number;
wire [15:0] box_left, box_right, box_top, box_bottom;
wire bin_card_valid, bin_card_ready;               //binning's side
wire [16:0] bin_card_number;
wire [15:0] bin_box_left, bin_box_right, bin_box_top, bin_box_bottom;
wire setup_req, setup_grant;
wire [2:0] setup_cmd;
wire [28:0] setup_addr;
wire [255:0] setup_data;
wire [31:0] setup_mask;

setup make_cards (
    .clk(clk), .reset(reset_c[3]),
    .frame_begin(front_begin), .cards_start(front_cards), .frame_end(setup_end),
    .frame_flushed(setup_flushed), .busy(setup_busy), .overflow(setup_overflow), .cards_made(cards_made),
    .dropped_back(dropped_back), .dropped_flat(dropped_flat), .dropped_off_screen(dropped_off_screen),
    .tri_valid(st_valid), .tri_ready(st_ready),
    .x0(sx0), .y0(sy0), .x1(sx1), .y1(sy1), .x2(sx2), .y2(sy2), .z0(sz0), .z1(sz1), .z2(sz2),
    .colour(scolour), .switches(sswitches), .blend(sblend), .fogged(sfogged),   //(all 3 corners': setup makes smooth triangles' colour planes)
    .textured(stextured), .texture_slot(stexture_slot), .uvs(suvs),     //(textures: setup makes the U and V planes)
    .card_valid(card_valid), .card_ready(card_ready), .card_number(card_number),
    .box_left(box_left), .box_right(box_right), .box_top(box_top), .box_bottom(box_bottom),
    .mem_req(setup_req), .mem_cmd(setup_cmd), .mem_addr(setup_addr), .mem_wr_data(setup_data),
    .mem_wr_mask(setup_mask), .mem_grant(setup_grant)
);

//===== The CARD BUFFER between setup and binning (2026-11-13, timing rule 4: a register at the boundary) =====
//Binning's "I can take a card" comes from its walker (the counts' block RAM -> "the tray fills" -> stall -> advance);
//straight into setup's card registers it was the GPU's worst path in two builds (shelves -> make_cards). Now setup only
//sees the buffer's "room" (a register) and binning only sees the buffer's "a card is here" (a register). A card can
//wait here, so the frame's end waits for the buffer to be empty too (below: a card left in it would be lost).
request_buffer #(.WIDTH(17 + 64)) card_buffer (
    .clk(clk), .reset(reset_c[4]),
    .in_valid(card_valid), .in_data({card_number, box_left, box_right, box_top, box_bottom}), .in_ready(card_ready),
    .out_valid(bin_card_valid),
    .out_data({bin_card_number, bin_box_left, bin_box_right, bin_box_top, bin_box_bottom}),
    .out_ready(bin_card_ready)
);

wire bin_finished, bin_busy, bin_overflow;
wire bin_req, bin_grant;
wire [2:0] bin_cmd;
wire [28:0] bin_addr;
wire [255:0] bin_data;
wire [31:0] bin_mask;

binning #(.SHELF_BURSTS(SHELF_BURSTS)) shelves (
    .clk(clk), .reset(reset_c[4]),
    .frame_begin(front_begin), .shelves_start(front_shelves), .frame_end(bin_end),
    .frame_finished(bin_finished), .busy(bin_busy), .overflow(bin_overflow),
    .card_valid(bin_card_valid), .card_ready(bin_card_ready), .card_number(bin_card_number),
    .box_left(bin_box_left), .box_right(bin_box_right), .box_top(bin_box_top), .box_bottom(bin_box_bottom),
    .mem_req(bin_req), .mem_cmd(bin_cmd), .mem_addr(bin_addr), .mem_wr_data(bin_data), .mem_wr_mask(bin_mask),
    .mem_grant(bin_grant)
);

//===== Finishing the front half's frame: projection empties -> setup finishes -> binning finishes =====
localparam F_IDLE = 2'd0, F_WAIT_PROJECTION = 2'd1, F_WAIT_SETUP = 2'd2, F_WAIT_BINNING = 2'd3;
reg [1:0] finishing;
reg setup_done_seen;          //setup said "flushed"; binning's end waits until the card buffer is empty as well
//Projection's "busy" (an OR of all its stations) and "a triangle is offered", one clock late, in registers (straight
//into the state machine was too long for 100 MHz). Still exact: if projection was empty a clock ago and no triangle
//was offered then or now, it's empty now and stays empty.
reg proj_busy_late, tri_valid_late;
//(harden 4) and the triangle buffer: setup's frame end only once it is empty as well (now and a clock ago)
reg buffer_valid_late;
always @(posedge clk) begin
    proj_busy_late <= proj_busy;
    tri_valid_late <= tri_valid;
    buffer_valid_late <= proj_valid || st_valid;
end
always @(posedge clk) begin
    if (reset_c[7]) begin
        finishing <= F_IDLE;
        setup_done_seen <= 1'b0;
        setup_end <= 1'b0;
        bin_end <= 1'b0;
        front_done <= 1'b0;
    end else begin
        setup_end <= 1'b0;
        bin_end <= 1'b0;
        front_done <= 1'b0;
        case (finishing)
            F_IDLE:            if (front_end) finishing <= F_WAIT_PROJECTION;
            F_WAIT_PROJECTION: if (!proj_busy_late && !tri_valid_late && !tri_valid && !buffer_valid_late && !proj_valid && !st_valid) begin setup_end <= 1'b1; finishing <= F_WAIT_SETUP; end
            F_WAIT_SETUP: begin
                if (setup_flushed) setup_done_seen <= 1'b1;
                //every card handed on AND none left waiting in the card buffer
                if ((setup_flushed || setup_done_seen) && !bin_card_valid) begin
                    bin_end <= 1'b1;
                    setup_done_seen <= 1'b0;
                    finishing <= F_WAIT_BINNING;
                end
            end
            F_WAIT_BINNING:    if (bin_finished) begin front_done <= 1'b1; finishing <= F_IDLE; end
        endcase
    end
end
assign front_busy = proj_busy || setup_busy || bin_card_valid || bin_busy || (finishing != F_IDLE);
assign overflow = setup_overflow || bin_overflow;

//===== The back half =====
wire back_req, back_grant, back_rd_valid;
wire [2:0] back_cmd;
wire [28:0] back_addr;
wire [255:0] back_data;
wire [31:0] back_mask;

gpu_back_half #(.SHELF_BURSTS(SHELF_BURSTS)) back_half (
    .clk(clk), .reset(reset_c[5]),
    .frame_start(draw_start), .shelves_start(draw_shelves), .cards_start(draw_cards),
    .frame_buffer_start(frame_buffer), .clear_colour(clear_colour), .frame_done(draw_done), .busy(draw_busy),
    .fog_colour(fog_colour), .fog_table_write(fog_table_write), .fog_table_row(fog_table_row), .fog_table_word(fog_table_word),
    .mem_req(back_req), .mem_cmd(back_cmd), .mem_addr(back_addr), .mem_wr_data(back_data), .mem_wr_mask(back_mask),
    .texture_slot_write(texture_slot_write), .texture_slot_number(texture_slot_number),
    .texture_slot_description(texture_slot_description),
    .texture_error(texture_error),   //(to ERRORS bit 4, 2026-11-18)
    .speed_a(speed_a), .speed_b(speed_b),     //(the raster speed-ups' switches, 2026-11-21)
    .mem_grant(back_grant), .mem_rd_valid(back_rd_valid), .mem_rd_data(answer_data), .perf_bits(back_perf)
);

//===== The speed counters (2026-11-13; gpu_perf.v): what the GPU does with its ticks, for the CPU to read =====
gpu_perf perf (
    .clk(clk), .reset(reset_c[0]),
    .draw_start(draw_start), .draw_done(draw_done), .front_begin(front_begin), .front_done(front_done),
    .state_bits(back_perf), .select(perf_select), .value(perf_value)
);

//===== The command processor's REQUEST BUFFER (2026-11-13, timing rule 4: a register at the boundary) =====
//Its read requests went straight to the memory door, and the door's grant came straight back into its counters
//(outstanding, discard): the GPU's worst path in one build (commands/streaming -> the door -> commands/discard). Now
//each side sees only registers. A read waiting here counts as "asked for": its answer can't arrive before it goes
//out, and after a redirect it still comes back and is thrown away (discard), as before.
request_buffer #(.WIDTH(3 + 29)) cp_requests (
    .clk(clk), .reset(reset_c[6]),
    .in_valid(cp_req), .in_data({cp_cmd, cp_addr}), .in_ready(cp_grant),
    .out_valid(door_cp_req), .out_data({door_cp_cmd, door_cp_addr}), .out_ready(door_cp_grant)
);

//===== One door to memory =====
gpu_memory_door door (
    .clk(clk), .reset(reset_c[6]),
    .back_req(back_req), .back_cmd(back_cmd), .back_addr(back_addr), .back_data(back_data), .back_mask(back_mask),
    .back_grant(back_grant), .back_rd_valid(back_rd_valid),
    .cp_req(door_cp_req), .cp_cmd(door_cp_cmd), .cp_addr(door_cp_addr), .cp_grant(door_cp_grant),
    .cp_rd_valid(cp_rd_valid),
    .bin_req(bin_req), .bin_cmd(bin_cmd), .bin_addr(bin_addr), .bin_data(bin_data), .bin_mask(bin_mask),
    .bin_grant(bin_grant),
    .setup_req(setup_req), .setup_cmd(setup_cmd), .setup_addr(setup_addr), .setup_data(setup_data),
    .setup_mask(setup_mask), .setup_grant(setup_grant),
    .req(mem_req), .cmd(mem_cmd), .addr(mem_addr), .wr_data(mem_wr_data), .wr_mask(mem_wr_mask), .grant(mem_grant),
    .rd_valid(mem_rd_valid), .rd_data(mem_rd_data), .answer_data(answer_data)
);

endmodule
