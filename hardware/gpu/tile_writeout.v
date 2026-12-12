// tile_writeout.v
// The GPU's last step: takes a finished 64 x 32 tile out of tile_memory (its writing-out side) and writes it into
// the frame buffer in DDR3, through the GPU's door to memory (port 2). The tile is wiped as it's read (tile_memory
// does that on every "take"), so the side is clean for its next tile.
//
// tile_memory hands out QUADS (2 x 2 pixels, each with 2 anti-aliasing samples); DDR3 takes BURSTS (8 pixels side
// by side in one row, 32 bytes).
// RESOLVE (2x anti-aliasing; was 4x): each pixel's 2 sample colours become one: per channel (A, R, G, B) the 2 values are
// added, + 1, divided by 2 (a shift): the rounded average. An edge pixel half covered by a triangle comes out half
// its colour, half what's behind. (Adders only; done as the quad arrives, before it goes into a strip buffer.)
// So the write-out regroups: 4 quads side by side (a STRIP, 8 x 2 pixels) = 2 bursts: row y and row y + 1.
// A tile is 16 quad rows x 8 strips across = 128 strips = 256 bursts.
//
// Two workers at the same time (an assembly line), with two strip buffers that take turns:
//   READER: asks tile_memory for the 4 quads of the next strip (one per clock) into a free buffer
//   SENDER: writes a full buffer to DDR3 (top row's burst, then the bottom row's), then frees it
// So while one strip is being written, the next is already being read: about 4 clocks per strip.
//
// Rows below the screen (the bottom row of tiles is only 16 pixels tall: 720 = 22 x 32 + 16) are wiped but not
// written. "send_to_memory = 0" only wipes (used at start-up, when the tile memory holds leftovers).
// The frame buffer: 1280 x 720 pixels, 0xAARRGGBB, row after row from the top-left; a burst = 8 pixels, the
// leftmost in the lowest 32 bits (the layout the frame reader reads). Pixel (X, Y) is in burst Y x 160 + X / 8.

module tile_writeout (
    input wire clk,
    input wire reset,

    //===== Orders =====
    input wire start,                     //1 for one clock: begin on the tile in tile_memory's writing-out side
    input wire send_to_memory,            //  (with start) 1 = write it to the frame buffer, 0 = only wipe it
    input wire [4:0] tile_x,              //  (with start) which tile on the screen: 0 .. 19 across
    input wire [4:0] tile_y,              //                                         0 .. 22 down
    input wire [24:0] frame_start_burst,  //  (with start) where this frame buffer begins in DDR3, in bursts
    output wire busy,                     //1 = working on a tile
    output reg done,                      //1 for one clock: the tile is written and wiped

    //===== To tile_memory's writing-out side =====
    output wire [9:0] out_quad,
    output wire out_take,
    input wire [255:0] out_colour,      //a quad's 8 sample colours (pixel p's 2 samples at p x 64)

    //===== To the GPU's door to memory =====
    output reg req,
    output wire [2:0] cmd,
    output wire [28:0] addr,
    output wire [255:0] wr_data,
    output wire [31:0] wr_mask,
    input wire grant
);

localparam CMD_WRITE = 3'b000;
localparam SCREEN_HEIGHT = 720;

//===== The job (caught at start) =====
reg running;
reg [4:0] tx;
reg [4:0] ty;
reg [24:0] base;
reg sending;

//Burst number of row y, at this tile and strip: y x 160 + tile_x x 8 + strip (160 = 128 + 32: two shifts and adds)
function [24:0] burst_of(input [9:0] y, input [4:0] tile, input [2:0] strip);
    burst_of = ({15'd0, y} << 7) + ({15'd0, y} << 5) + {17'd0, tile, strip};
endfunction

//==================================================================================================================
//  RESOLVE: each pixel's 2 samples -> one colour (the rounded average, channel by channel: (a + b + 1) / 2)
//==================================================================================================================
function [31:0] average2(input [63:0] samples);
    integer c;
    reg [8:0] sum;
    begin
        for (c = 0; c < 4; c = c + 1) begin
            sum = samples[c * 8 +: 8] + samples[32 + c * 8 +: 8] + 9'd1;
            average2[c * 8 +: 8] = sum[8:1];
        end
    end
endfunction
wire [127:0] resolved = {average2(out_colour[255:192]), average2(out_colour[191:128]),
                         average2(out_colour[127:64]), average2(out_colour[63:0])};       //pixels 3, 2, 1, 0

//==================================================================================================================
//  BAND STORES (PROBE WS, 2026-12-11): no strip buffers
//  each quad goes straight into two LUT memories: its top 2 pixels into the top store and its bottom 2 into the
//  bottom store, at place {band parity, strip}, in the 64-bit column of its slot (quad 0-3 of the strip)
//  16 places = 2 bands: the reader fills one band while the sender sends the other
//  a band goes out as its 8 tops then its 8 bottoms (runs of neighbouring addresses)
//==================================================================================================================
reg [1:0] band_full;             //1 = this band's places hold a whole band waiting to be sent
reg [4:0] band_row0, band_row1;  //each band's quad row

//===== The READER =====
reg reading;
reg [4:0] quad_row;
reg [2:0] strip;
reg [1:0] q;
reg fill;                        //which band the reader fills

//a band may start only when its places are free
wire can_ask = reading && ((q != 0) || (strip != 0) || !band_full[fill]);
wire last_strip = (quad_row == 5'd15) && (strip == 3'd7);

assign out_quad = {quad_row, strip, q};
assign out_take = can_ask;

reg answer_coming;
reg [1:0] answer_slot;
reg answer_band;
reg [4:0] answer_row;
reg [2:0] answer_strip;

//===== The stores: 4 columns x 64 bits, top and bottom =====
reg [3:0] send_place;
(* syn_ramstyle = "distributed_ram" *) reg [63:0] tops0 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] bottoms0 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] tops1 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] bottoms1 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] tops2 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] bottoms2 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] tops3 [0:15];
(* syn_ramstyle = "distributed_ram" *) reg [63:0] bottoms3 [0:15];
always @(posedge clk) begin
    if (answer_coming && answer_slot == 2'd0) begin
        tops0[{answer_band, answer_strip}] <= resolved[63:0];
        bottoms0[{answer_band, answer_strip}] <= resolved[127:64];
    end
end
always @(posedge clk) begin
    if (answer_coming && answer_slot == 2'd1) begin
        tops1[{answer_band, answer_strip}] <= resolved[63:0];
        bottoms1[{answer_band, answer_strip}] <= resolved[127:64];
    end
end
always @(posedge clk) begin
    if (answer_coming && answer_slot == 2'd2) begin
        tops2[{answer_band, answer_strip}] <= resolved[63:0];
        bottoms2[{answer_band, answer_strip}] <= resolved[127:64];
    end
end
always @(posedge clk) begin
    if (answer_coming && answer_slot == 2'd3) begin
        tops3[{answer_band, answer_strip}] <= resolved[63:0];
        bottoms3[{answer_band, answer_strip}] <= resolved[127:64];
    end
end
wire [255:0] top_out = {tops3[send_place], tops2[send_place], tops1[send_place], tops0[send_place]};
wire [255:0] bottom_out = {bottoms3[send_place], bottoms2[send_place], bottoms1[send_place], bottoms0[send_place]};

//===== The SENDER =====
localparam SEND_IDLE    = 2'd0;
localparam SEND_TOPS    = 2'd1;
localparam SEND_BOTTOMS = 2'd2;
reg [1:0] sender;
reg send;                        //which band the sender sends
reg [2:0] k;                     //which strip of the band
reg [24:0] write_burst;
wire [4:0] send_row = send ? band_row1 : band_row0;
wire [9:0] top_y    = {ty, send_row[3:0], 1'b0};
wire [9:0] bottom_y = {ty, send_row[3:0], 1'b1};
always @(*) send_place = {send, k};

assign cmd = CMD_WRITE;
assign addr = {1'b0, write_burst, 3'b000};
assign wr_mask = 32'd0;
assign busy = running;
assign wr_data = (sender == SEND_BOTTOMS) ? bottom_out : top_out;

always @(posedge clk) begin
    if (reset) begin
        running <= 1'b0;
        reading <= 1'b0;
        band_full <= 2'b00;
        answer_coming <= 1'b0;
        sender <= SEND_IDLE;
        req <= 1'b0;
        done <= 1'b0;
    end else begin
        done <= 1'b0;

        //----- A new tile -----
        if (start && !running) begin
            tx <= tile_x;
            ty <= tile_y;
            base <= frame_start_burst;
            sending <= send_to_memory;
            running <= 1'b1;
            reading <= 1'b1;
            quad_row <= 0;  strip <= 0;  q <= 0;
            fill <= 1'b0;
            send <= 1'b0;
        end

        //----- READER -----
        answer_coming <= can_ask;
        answer_slot <= q;
        answer_band <= fill;
        answer_row <= quad_row;
        answer_strip <= strip;
        if (can_ask) begin
            q <= q + 1'b1;
            if (q == 2'd3) begin
                if (last_strip) reading <= 1'b0;
                else begin
                    strip <= strip + 1'b1;
                    if (strip == 3'd7) begin
                        quad_row <= quad_row + 1'b1;
                        fill <= !fill;
                    end
                end
            end
        end

        //----- the band's last quad arrives: the band is whole -----
        if (answer_coming && answer_slot == 2'd3 && answer_strip == 3'd7) begin
            band_full[answer_band] <= 1'b1;
            if (answer_band) band_row1 <= answer_row;
            else             band_row0 <= answer_row;
        end

        //----- SENDER -----
        case (sender)
            SEND_IDLE: begin
                if (band_full[send]) begin
                    k <= 3'd0;
                    req <= sending && (top_y < SCREEN_HEIGHT);
                    write_burst <= base + burst_of(top_y, tx, 3'd0);
                    sender <= SEND_TOPS;
                end
            end
            SEND_TOPS: begin
                if (!req || grant) begin
                    if (k == 3'd7) begin
                        k <= 3'd0;
                        req <= sending && (bottom_y < SCREEN_HEIGHT);
                        write_burst <= base + burst_of(bottom_y, tx, 3'd0);
                        sender <= SEND_BOTTOMS;
                    end else begin
                        k <= k + 1'b1;
                        req <= sending && (top_y < SCREEN_HEIGHT);
                        write_burst <= base + burst_of(top_y, tx, k + 3'd1);
                    end
                end
            end
            SEND_BOTTOMS: begin
                if (!req || grant) begin
                    if (k == 3'd7) begin
                        req <= 1'b0;
                        band_full[send] <= 1'b0;
                        send <= !send;
                        sender <= SEND_IDLE;
                    end else begin
                        k <= k + 1'b1;
                        req <= sending && (bottom_y < SCREEN_HEIGHT);
                        write_burst <= base + burst_of(bottom_y, tx, k + 3'd1);
                    end
                end
            end
            default: sender <= SEND_IDLE;
        endcase

        //----- The tile is done -----
        if (running && !reading && !answer_coming && band_full == 2'b00 && sender == SEND_IDLE && !(start && !running)) begin
            running <= 1'b0;
            done <= 1'b1;
        end
    end
end

endmodule
