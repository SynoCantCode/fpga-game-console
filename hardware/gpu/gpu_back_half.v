// gpu_back_half.v
// The GPU's back half, wired together: it turns the frame's cards and shelves (in DDR3) into a finished picture
// (in the frame buffer in DDR3), tile by tile.
//
//            DDR3 (through the arbiter's port 2, shared by gpu_port_share)
//             │ shelves, cards                         ▲ finished tiles
//             ▼                                        │
//    tile_controller ──► card_prep ──► raster ──► texture_path ──► blend ──► tile_memory ──► tile_writeout
//    (texture_path: 2026-11-17: each quad's colour write goes through it; texture bursts come from DDR3 too)
//    (blend: 2026-11-19, transparency: each quad's colours are mixed with the tile memory's own there, or pass)
//     (the manager)      (this tile's    (inside?   (2 sides, block   (quads -> rows
//                         start numbers)  closer?)   RAM)              -> DDR3)
//
// The front half (projection, setup, binning) will write the cards and shelves; until it exists, they can be put in
// DDR3 by anything else (the test does it by hand).

module gpu_back_half #(
    parameter [24:0] SHELF_BURSTS = 25'd2048,
    parameter BLEND_DIRECT = 1               //(2026-11-19) 1 = blend.v with its one-clock loop (a mixed quad may come
                                             //right behind a quad with the same number); 0 = without it, and the
                                             //texture path holds such a quad back one clock instead (its BLEND_GAP)
) (
    input wire clk,
    input wire reset,

    //===== Orders =====
    input wire frame_start,
    input wire [24:0] shelves_start,
    input wire [24:0] cards_start,
    input wire [24:0] frame_buffer_start,
    input wire [31:0] clear_colour,          //the background every tile starts from (e.g. the sky)
    input wire [23:0] fog_colour,            //fog (fog.v, in the raster): its colour and the table's write port
    input wire fog_table_write,
    input wire [7:0] fog_table_row,
    input wire [15:0] fog_table_word,
    input wire texture_slot_write,           //the texture slots' write port (from gpu_registers: TEXTURE_SLOT)
    input wire [7:0] texture_slot_number,
    input wire [43:0] texture_slot_description,
    output wire texture_error,               //1 for a clock: a textured quad reached past 2 blocks (texture_path.v)
    input wire speed_a,                      //(2026-11-21) the raster's speed-ups: the group jump on (register MISC bit 0)
    input wire speed_b,                      //  coarse depth on (MISC bit 1)
    output wire frame_done,
    output wire busy,
    output wire [4:0] perf_bits,            //(gpu_perf.v) the controller's 4 state bits + the write-out busy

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

//===== The wires between the parts =====
//controller <-> card_prep
wire prep_start, prep_done, prep_empty;
wire [1023:0] prep_card;                   //slots A and B (B: a smooth triangle's colour planes)
wire [4:0] prep_tile_x;
wire [4:0] prep_tile_y;

//card_prep -> raster
wire [4:0] box_qx0, box_qx1, box_qy0, box_qy1;
wire signed [39:0] e0, e1, e2, a0, a1, a2, b0, b1, b2;
wire [31:0] z, colour;
wire signed [31:0] za, zb;
wire depth_test, depth_write, colour_write;
wire [1:0] blend_mode;                       //(transparency, 2026-11-19) the card's blend mode: card prep -> raster

//controller <-> raster
wire tri_valid, tri_ready, raster_busy;
wire raster_drawing;                    //the raster's own busy (raster_busy: with the texture path, below)

//raster <-> tile_memory (drawing side)
wire [9:0] draw_read_quad, draw_write_quad, colour_write_quad;
wire smooth;                                  //smooth shading: card prep -> raster
wire fogged;                                  //fog: card prep -> raster
wire [127:0] colour_p, colour_pa, colour_pb;
//(textures, 2026-11-16) card prep -> raster: the triangle's texture numbers
wire textured, texture_steep;
wire [7:0] texture_slot;
wire [4:0] texture_shift;
wire [26:0] tex_u, tex_v;
wire signed [26:0] tex_ua, tex_ub, tex_va, tex_vb;
wire [255:0] draw_read_colour, draw_read_depth, draw_write_colour, draw_write_depth;     //8 slots (2x anti-aliasing)
wire [7:0] colour_write_enable, depth_write_enable;
wire [3*8*28-1:0] slot_edge;                 //the slots' offsets, from card prep to the raster
wire [8*32-1:0] slot_depth;
wire signed [39:0] g0, g1, g2;               //(2026-11-21, the raster's speed-ups) the edges' reaches, card prep -> raster
wire [31:0] z_reach;                         //  the depth's reach
wire z_safe;                                 //  no depth wraps in this tile
wire [4:0] first_bits;                       //  the walker's first-quad bits (card prep's registers)
wire [161:0] tex_lane;                       //  the texture lane's numbers (card prep's registers)

//controller -> tile_memory, write-out
wire swap, wo_start, wo_send, wo_busy;
wire [3:0] ctrl_perf;                   //(the speed counters' bits from the controller)
wire [4:0] wo_tile_x;
wire [4:0] wo_tile_y;
wire [24:0] wo_frame_start;

//write-out <-> tile_memory (writing-out side)
wire [9:0] out_quad;
wire out_take;
wire [255:0] out_colour;

//controller, write-out <-> gpu_port_share
wire ctrl_req, ctrl_grant, wo_req, wo_grant;
wire [2:0] ctrl_cmd, wo_cmd;
wire [28:0] ctrl_addr, wo_addr;
wire [255:0] wo_data;
wire [31:0] wo_mask;
//read answers come through the door (gpu_port_share.v, below), which knows whose each one is
wire ctrl_rd_valid;                 //a read answer for the controller (answer_data beside it)
wire [255:0] answer_data;

//===== The parts =====
tile_controller #(.SHELF_BURSTS(SHELF_BURSTS)) controller (
    .clk(clk), .reset(reset),
    .frame_start(frame_start), .shelves_start(shelves_start), .cards_start(cards_start),
    .frame_buffer_start(frame_buffer_start), .frame_done(frame_done), .busy(busy),
    .mem_req(ctrl_req), .mem_cmd(ctrl_cmd), .mem_addr(ctrl_addr), .mem_grant(ctrl_grant),
    .mem_rd_valid(ctrl_rd_valid), .mem_rd_data(answer_data),     //(its own answers, from the door: gpu_port_share.v)
    .prep_start(prep_start), .prep_card(prep_card), .prep_tile_x(prep_tile_x), .prep_tile_y(prep_tile_y),
    .prep_done(prep_done), .prep_empty(prep_empty),
    .tri_valid(tri_valid), .tri_ready(tri_ready), .raster_busy(raster_busy),
    .swap(swap), .wo_start(wo_start), .wo_send(wo_send), .wo_tile_x(wo_tile_x), .wo_tile_y(wo_tile_y),
    .wo_frame_start(wo_frame_start), .wo_busy(wo_busy), .perf_bits(ctrl_perf)
);
assign perf_bits = {ctrl_perf, wo_busy};

card_prep prep (
    .clk(clk), .start(prep_start), .card(prep_card), .tile_x(prep_tile_x), .tile_y(prep_tile_y),
    .done(prep_done), .empty(prep_empty),
    .box_qx0(box_qx0), .box_qx1(box_qx1), .box_qy0(box_qy0), .box_qy1(box_qy1),
    .e0(e0), .e1(e1), .e2(e2), .a0(a0), .a1(a1), .a2(a2), .b0(b0), .b1(b1), .b2(b2),
    .z(z), .za(za), .zb(zb), .colour(colour),
    .depth_test(depth_test), .depth_write(depth_write), .colour_write(colour_write), .blend(blend_mode),
    .slot_edge(slot_edge), .slot_depth(slot_depth),
    .smooth(smooth), .fogged(fogged), .colour_p(colour_p), .colour_pa(colour_pa), .colour_pb(colour_pb),
    .textured(textured), .texture_slot(texture_slot), .texture_shift(texture_shift), .texture_steep(texture_steep),
    .tex_u(tex_u), .tex_v(tex_v), .tex_ua(tex_ua), .tex_ub(tex_ub), .tex_va(tex_va), .tex_vb(tex_vb),
    .g0(g0), .g1(g1), .g2(g2), .z_reach(z_reach), .z_safe(z_safe), .first_bits(first_bits), .tex_lane(tex_lane)
);

//==================================================================================================================
//  THE TEXTURE PATH (2026-11-17, textures steps 6 + 7): between the raster and the colour write.
//  Every drawn quad leaves the raster on its texture outputs (its mask, number, one colour (all 4 pixels', 2026-11-17), and if its triangle
//  has a texture: the slot, the level, 4 x (u, v)). One clock on, with its slot's description read from the texture
//  slots, it goes into texture_path.v, which hands the colour write to tile_memory: at once for a quad without a
//  texture, after its texels are in the cache for one with. The order of the quads is kept.
//==================================================================================================================
wire [7:0] tex_drawn;
wire [9:0] tex_quad;
wire [31:0] tex_colour;
wire [31:0] tex_fog;                    //(2026-11-18) the fog's own part and the grey, beside the colour (fog.v, THE SPLIT)
wire tex_textured;
wire [1:0] tex_blend;                   //(2026-11-19) the quad's blend mode, beside its colour
wire [7:0] tex_slot;
wire [3:0] tex_level;
wire [87:0] tex_pu, tex_pv;
wire tex_pause, tex_idle;

//the slot's description, one clock after the slot's number (a block RAM read)
wire [43:0] tex_description;
texture_slots slots (
    .clk(clk), .write(texture_slot_write), .write_slot(texture_slot_number), .write_description(texture_slot_description),
    .read_slot(tex_slot), .description(tex_description)
);
//the quad waits that clock in registers
reg q_valid;
reg [7:0] q_drawn;
reg [9:0] q_quad;
reg [31:0] q_colour;
reg [31:0] q_fog;
reg q_textured;
reg [1:0] q_blend;
reg [7:0] q_slot;
reg [3:0] q_level;
reg [87:0] q_pu, q_pv;
always @(posedge clk) begin
    q_valid <= reset ? 1'b0 : (tex_drawn != 8'd0);
    q_drawn <= tex_drawn;
    q_quad <= tex_quad;
    q_colour <= tex_colour;
    q_fog <= tex_fog;
    q_textured <= tex_textured;
    q_blend <= tex_blend;
    q_slot <= tex_slot;
    q_level <= tex_level;
    q_pu <= tex_pu;
    q_pv <= tex_pv;
end

wire tex_req, tex_grant, tex_rd_valid;
wire [24:0] tex_burst;
wire path_valid;
wire [9:0] path_quad;
wire [7:0] path_mask;
wire [127:0] path_colours;
wire [1:0] path_mode;                   //(2026-11-19) the quad's blend mode, out of the texture path with its colours
texture_path #(.BLEND_GAP(BLEND_DIRECT ? 0 : 1)) path (
    .clk(clk), .empty(frame_start),          //(a new frame: the cache's tags are emptied; nothing is on its way then)
    .valid(q_valid), .quad(q_quad), .mask(q_drawn), .colour(q_colour), .fog_term(q_fog[23:0]), .fog_grey(q_fog[31:24]),
    .blend(q_blend), .textured(q_textured), .slot(q_slot),
    .description(tex_description), .level(q_level), .u(q_pu), .v(q_pv), .pause(tex_pause),
    .req_valid(tex_req), .req_burst(tex_burst), .req_grant(tex_grant), .rd_valid(tex_rd_valid), .rd_data(answer_data),
    .out_valid(path_valid), .out_quad(path_quad), .out_mask(path_mask), .out_colours(path_colours), .out_blend(path_mode),
    .wide(texture_error), .idle(tex_idle)
);
//the quad's colour write: which of its slots (each pixel's colour goes to its samples' slots, 2 a pixel)
wire [7:0] path_enable = path_valid ? path_mask : 8'd0;

//==================================================================================================================
//  TRANSPARENCY (2026-11-19): blend.v, between the texture path and the colour write.
//  Every quad the texture path hands over goes through it: 4 clocks, mixed with what its slots hold (read from the
//  tile memory's colour banks through their own read quad) or, with the mode OFF, as it came. The colour write into
//  tile memory is blend.v's output now (it was the texture path's).
//  THE MODE comes with each quad: the card's bits 422 - 423 -> card prep -> the raster (it waits beside the quad's
//  colour) -> the row above -> the texture path (in its queue with the quad) -> here.
//==================================================================================================================
wire [9:0] blend_read_quad, blend_write_quad;
wire [7:0] blend_write_enable;
wire [255:0] blend_write_colour;
wire blend_busy;
blend #(.DIRECT(BLEND_DIRECT)) mix (
    .clk(clk), .reset(reset),
    .in_enable(path_enable), .in_quad(path_quad), .in_colours(path_colours), .in_mode(path_mode),
    .read_quad(blend_read_quad), .read_colour(draw_read_colour),
    .write_quad(blend_write_quad), .write_enable(blend_write_enable), .write_colour(blend_write_colour),
    .busy(blend_busy)
);
//the controller may swap the tile only when no quad is on its way any more: not in the raster, not in the row
//above, not in the texture path, not in blend.v (2026-11-19: its last quad is written 4 clocks after the texture
//path let it go; a swap before that would put it into the next tile)
assign raster_busy = raster_drawing || q_valid || !tex_idle || blend_busy;

raster raster (
    .clk(clk), .reset(reset),
    .tri_valid(tri_valid), .tri_ready(tri_ready),
    .box_qx0(box_qx0), .box_qx1(box_qx1), .box_qy0(box_qy0), .box_qy1(box_qy1),
    .e0(e0), .e1(e1), .e2(e2), .a0(a0), .a1(a1), .a2(a2), .b0(b0), .b1(b1), .b2(b2),
    .z(z), .za(za), .zb(zb), .colour(colour),
    .depth_test(depth_test), .depth_write(depth_write), .colour_write(colour_write), .blend(blend_mode),
    .slot_edge(slot_edge), .slot_depth(slot_depth),
    .smooth(smooth), .colour_p(colour_p), .colour_pa(colour_pa), .colour_pb(colour_pb),
    .fogged(fogged), .fog_colour(fog_colour), .fog_table_write(fog_table_write), .fog_table_row(fog_table_row),
    .fog_table_word(fog_table_word),
    .textured(textured), .texture_slot(texture_slot), .texture_shift(texture_shift), .texture_steep(texture_steep),
    .tex_u(tex_u), .tex_v(tex_v), .tex_ua(tex_ua), .tex_ub(tex_ub), .tex_va(tex_va), .tex_vb(tex_vb),
    //(each quad's u, v and level: for the texture unit, textures step 7: nothing takes them yet)
    .tex_drawn(tex_drawn), .tex_quad(tex_quad), .tex_colour(tex_colour), .tex_fog(tex_fog), .tex_blend(tex_blend), .tex_textured(tex_textured),
    .tex_slot(tex_slot), .tex_level(tex_level), .tex_pu(tex_pu), .tex_pv(tex_pv),
    .pause(tex_pause),               //(the texture path's queue is nearly full)
    .g0(g0), .g1(g1), .g2(g2), .z_reach(z_reach), .z_safe(z_safe), .first_bits(first_bits), .tex_lane(tex_lane),     //(the speed-ups, 2026-11-21: from card prep,
    .speed_a(speed_a), .speed_b(speed_b), .swap(swap),                 // the switches; the swap starts a new tile)
    .busy(raster_drawing),
    .draw_read_quad(draw_read_quad), .draw_read_depth(draw_read_depth),
    .draw_write_quad(draw_write_quad), .colour_write_quad(colour_write_quad), .colour_write_enable(colour_write_enable),
    .depth_write_enable(depth_write_enable), .draw_write_colour(draw_write_colour),
    .draw_write_depth(draw_write_depth)
);

tile_memory tiles (
    .clk(clk), .reset(reset), .swap(swap), .clear_colour(clear_colour),
    .draw_read_quad(draw_read_quad), .draw_read_depth(draw_read_depth),
    .colour_read_quad(blend_read_quad), .draw_read_colour(draw_read_colour),
    .draw_write_quad(draw_write_quad), .colour_write_quad(blend_write_quad), .colour_write_enable(blend_write_enable),
    .depth_write_enable(depth_write_enable), .draw_write_colour(blend_write_colour),
    .draw_write_depth(draw_write_depth),
    .out_quad(out_quad), .out_take(out_take), .out_colour(out_colour)
);

tile_writeout writeout (
    .clk(clk), .reset(reset),
    .start(wo_start), .send_to_memory(wo_send), .tile_x(wo_tile_x), .tile_y(wo_tile_y),
    .frame_start_burst(wo_frame_start), .busy(wo_busy), .done(),
    .out_quad(out_quad), .out_take(out_take), .out_colour(out_colour),
    .req(wo_req), .cmd(wo_cmd), .addr(wo_addr), .wr_data(wo_data), .wr_mask(wo_mask), .grant(wo_grant)
);

gpu_port_share door (
    .clk(clk), .reset(reset),
    .ctrl_req(ctrl_req), .ctrl_cmd(ctrl_cmd), .ctrl_addr(ctrl_addr), .ctrl_grant(ctrl_grant),
    .wo_req(wo_req), .wo_cmd(wo_cmd), .wo_addr(wo_addr), .wo_data(wo_data), .wo_mask(wo_mask), .wo_grant(wo_grant),
    //(the texture path: its bursts and their answers; an address is in 4-byte units: a burst x 8)
    .tex_req(tex_req), .tex_addr({1'b0, tex_burst, 3'b000}), .tex_grant(tex_grant), .tex_rd_valid(tex_rd_valid),
    .ctrl_rd_valid(ctrl_rd_valid), .rd_valid(mem_rd_valid), .rd_data(mem_rd_data), .answer_data(answer_data),
    .req(mem_req), .cmd(mem_cmd), .addr(mem_addr), .wr_data(mem_wr_data), .wr_mask(mem_wr_mask), .grant(mem_grant)
);

endmodule
