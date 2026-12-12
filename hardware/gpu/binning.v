// binning.v
// The front half's last step: puts each triangle's card NUMBER onto the SHELF of every tile its box touches.
// (The shelves are what the back half's controller reads, one per tile.)
//
//   card 7, box from pixel (100, 70) to (200, 90)  ->  tiles in row 1, columns 1 .. 3  ->  shelves 21, 22, 23 get "7"
//
// Collecting 8 per trip: a card number is 4 bytes, but a DDR3 trip moves 32. So each shelf has a TRAY of 8 spots
// inside the chip; numbers collect there, and a full tray goes to DDR3 in one trip (8 x fewer trips).
//
// Shelf layout in DDR3 (the same as the controller reads): word 0 = how many cards, words 1, 2, 3 ... = the numbers.
// So the shelf's first burst holds the count + 7 numbers, every later burst 8 numbers. Number i is word i + 1.
// The count changes all frame long, so it's kept inside the chip (a small block RAM) and written into word 0 at the
// end of the frame.
//
// A frame:
//   frame_begin  -> every count back to 0 (240 clocks: one count per clock)
//   cards        -> one tile per clock: the number into its tray, the count + 1; a tray that fills goes to DDR3
//   frame_end    -> every partly full tray goes to DDR3 (its empty spots masked off), and every shelf's count
//                   is written into its word 0; then "frame_finished"
// A shelf that is full (SHELF_BURSTS x 8 - 1 numbers) takes no more: the number is dropped and "overflow" is set.
//
// The walker is 2 stations, because the counts are in block RAM (a read takes a clock):
//   A  VISIT  which tile is next; ask the count memory for its count
//   B  ADD    the count has arrived: the number into the tray, count + 1 back into the memory
// FORWARDING: if two cards in a row touch the same tile, B's count read happened in the same clock as the write
// before it, so it's the old count: the count just written is used instead (the same trick as the raster).

module binning #(
    parameter [24:0] SHELF_BURSTS = 25'd2048,     //one shelf: 16,384 words x 4 bytes = 64 KB = 2,048 bursts
    parameter TILES_ACROSS = 20,
    parameter TILES = 460                         //20 across x 23 down (tiles are 64 x 32)
) (
    input wire clk,
    input wire reset,

    //===== Orders =====
    input wire frame_begin,                 //1 for one clock: a new frame's shelves start (all empty)
    input wire [24:0] shelves_start,        //  (with frame_begin) where the shelves begin in DDR3, in bursts
    input wire frame_end,                   //1 for one clock: no more cards this frame: finish the shelves
    output reg frame_finished,              //1 for one clock: every shelf is complete in DDR3
    output wire busy,
    output reg overflow,                    //1 = a shelf was full and a number was dropped this frame (an error)

    //===== Cards coming in (from setup): held while card_valid = 1, taken on a tick with card_ready = 1 =====
    input wire card_valid,
    output wire card_ready,
    input wire [16:0] card_number,
    input wire [15:0] box_left, box_right,  //the triangle's box on the screen, in pixels (already cut to the screen)
    input wire [15:0] box_top, box_bottom,

    //===== Writing DDR3 =====
    output reg mem_req,
    output wire [2:0] mem_cmd,
    output reg [28:0] mem_addr,
    output reg [255:0] mem_wr_data,
    output reg [31:0] mem_wr_mask,          //1 = DON'T write that byte
    input wire mem_grant
);

localparam CMD_WRITE = 3'b000;
localparam [15:0] CAPACITY = SHELF_BURSTS * 8 - 1;     //numbers a shelf can hold (word 0 is the count)
assign mem_cmd = CMD_WRITE;

//===== The frame's steps =====
localparam IDLE       = 4'd0;
localparam CLEARING   = 4'd1;     //frame_begin: every count back to 0, one per clock
localparam RUNNING    = 4'd2;     //taking cards
localparam END_WAIT   = 4'd3;     //frame_end came: let the last card and tray finish
localparam END_READ   = 4'd4;     //end of frame, one shelf at a time: read its count and tray...
localparam END_DATA   = 4'd5;     //...keep them...
localparam END_BUILD  = 4'd6;     //...put its last burst (and count) together...
localparam END_WRITE  = 4'd7;     //...and send it (and, if needed, the count separately)
localparam END_NEXT   = 4'd8;
reg [3:0] state;
wire walking_time = (state == RUNNING) || (state == END_WAIT);

reg [24:0] shelves;
reg frame_ending;                 //frame_end came while clearing (rare, but kept)

//Tile n's shelf, burst b: shelves start + n x SHELF_BURSTS + b   (x a power of 2: a shift)
function [24:0] shelf_burst(input [24:0] start, input [8:0] tile, input [12:0] b);
    shelf_burst = start + tile * SHELF_BURSTS + b;
endfunction

//==================================================================================================================
//  The counts: how many numbers each shelf has (a small block RAM: written one clock, read the next)
//==================================================================================================================
wire count_write;
wire [8:0] count_write_tile;
wire [16:0] count_write_value;     //{full, count}: see "FULL" below
wire count_read;                  //read only when the line moves (so a stalled station B keeps its answer)
wire [8:0] count_read_tile;
reg [16:0] count_answer;          //{full, count} of count_read_tile, one clock after asking

//FULL (2026-11-12): each entry also keeps a "this shelf is full" bit (bit 16), worked out when the count is WRITTEN
//(count == CAPACITY - 1 then: side by side with the add) instead of comparing all 16 bits with CAPACITY after the
//count comes out of the memory. That compare sat in the GPU's slowest path (count memory -> compare -> tray write),
//right at 80 MHz in one layout. A count is CAPACITY exactly when the count written was CAPACITY, so it's the same.
reg [16:0] counts [0:TILES-1];      //one {full, count} per tile (sized by TILES, so it follows the tile size)
//(COLLISION_JUNK, tests only: a read of the address being written on the same tick gives junk, as the chip may;
//see tile_bank.v. Nothing may use such a read: gate step 4 checks the pictures with it on)
always @(posedge clk) begin
    if (count_write) counts[count_write_tile] <= count_write_value;
`ifdef COLLISION_JUNK
    if (count_read) count_answer <= (count_write && count_write_tile == count_read_tile) ? $random : counts[count_read_tile];
`else
    if (count_read) count_answer <= counts[count_read_tile];
`endif
end

//==================================================================================================================
//  The trays: 8 banks (one per spot), each holding that spot for all 460 shelves (block RAM).
//  Separate banks so a whole tray can be read in one clock when it goes to DDR3.
//==================================================================================================================
wire tray_write;                  //(written on the same tick station B adds the number, so a full tray read right
wire [2:0] tray_write_spot;       // after always sees every number before it)
wire [8:0] tray_write_tile;
wire [31:0] tray_write_number;
wire [2:0] tray_count_low;        //the count's bottom 3 bits before this number (its spot is one more)
wire [8:0] tray_read_tile;
wire [255:0] tray_read;           //the 8 spots of tray_read_tile, one clock after asking

genvar s;
generate
    for (s = 0; s < 8; s = s + 1) begin : spot
        reg [31:0] bank [0:TILES-1];
        reg [31:0] answer;
        always @(posedge clk) begin
            //(spot = count + 1, so "spot is s" = "count's bottom 3 bits are s - 1": no add on this path, 2026-11-12)
            if (tray_write && tray_count_low == ((s + 7) % 8)) bank[tray_write_tile] <= tray_write_number;
`ifdef COLLISION_JUNK
            answer <= (tray_write && tray_count_low == ((s + 7) % 8) && tray_write_tile == tray_read_tile) ? $random
                                                                                                  : bank[tray_read_tile];
`else
            answer <= bank[tray_read_tile];
`endif
        end
        assign tray_read[s * 32 +: 32] = answer;
    end
endgenerate

//==================================================================================================================
//  The walker, station A: VISIT (one tile per clock)
//==================================================================================================================
reg walking;
//(2026-12-05, fix W) "the box is not empty" from KEPT copies of the box and two kept compares. The box comes through
//the card buffer's pick (slot 0 or slot 1), and Gowin folded that pick into the two 16-bit compares: no adder cells,
//10 - 14 steps in a row in the synthesized design (tools/logic_depth.py: binning walking). The same logic: only wires.
wire [15:0] box_left_kept /* synthesis syn_keep = 1 */;
wire [15:0] box_right_kept /* synthesis syn_keep = 1 */;
wire [15:0] box_top_kept /* synthesis syn_keep = 1 */;
wire [15:0] box_bottom_kept /* synthesis syn_keep = 1 */;
assign box_left_kept = box_left;    assign box_right_kept = box_right;
assign box_top_kept = box_top;      assign box_bottom_kept = box_bottom;
wire box_wide /* synthesis syn_keep = 1 */;
wire box_tall /* synthesis syn_keep = 1 */;
assign box_wide = (box_left_kept <= box_right_kept);
assign box_tall = (box_top_kept <= box_bottom_kept);
reg [4:0] tx, first_tx, last_tx;
reg [4:0] ty, last_ty;
reg [16:0] number;
wire [8:0] tile_a = {ty, 4'd0} + {ty, 2'd0} + tx;        //ty x 20 + tx  (x16 + x4: shifts and an add)
wire last_tile = (tx == last_tx) && (ty == last_ty);

//==================================================================================================================
//  The walker, station B: ADD
//==================================================================================================================
reg b_full;
reg [8:0] b_tile;
reg [16:0] b_number;

//The last count written (for forwarding)
reg last_valid;
reg [8:0] last_tile_written;
reg [16:0] last_count;            //{full, count}
reg b_forward;                    //b_tile is the tile written last: use last_count, not the count memory's (old) answer.
                                  //Worked out a clock ahead, when the tile moves into station B (a ready-made bit:
                                  //comparing tile numbers here too made the walker's chain too long for 100 MHz)

wire [16:0] count_full_now = b_forward ? last_count : count_answer;   //{full, count}
wire [15:0] count_now = count_full_now[15:0];
wire [15:0] next_word = count_now + 16'd1;               //where this number goes on the shelf (word 0 is the count)
wire [2:0] spot_now = next_word[2:0];                    //its spot in the tray
wire [12:0] burst_now = next_word[15:3];                 //which burst of the shelf the tray is
wire shelf_full = count_full_now[16];                    //(stored: see FULL above)
wire fills_shelf = (count_now == CAPACITY - 16'd1);      //this number is the shelf's last: it becomes full
//the tray's last spot: it goes to DDR3 now. (count + 1)'s bottom 3 bits are 7 exactly when count's are 6: so no add in
//this chain (it decides the stall, which decides whether the next card is taken; the later branch's b3f2b26)
wire tray_fills = (count_now[2:0] == 3'd6);

//The tray sender: a full tray is read (1 clock), then waits for its DDR3 trip
reg sending_read;                 //reading a full tray this clock
reg [24:0] send_shelf;            //where that shelf starts (worked out a clock early: shorter paths)
reg [12:0] send_burst;
reg [31:0] send_last;             //the number that filled it (the bank still has the old value this clock)
wire sender_busy = sending_read || mem_req;

//A number that fills a tray must wait while the previous full tray hasn't left yet; then the whole walker waits.
//(It also waits when the shelf is full and the number will be dropped anyway: harmless, and it keeps the 16-bit
//"full?" compare out of this chain, which enables much of the walker)
wire stall = b_full && tray_fills && sender_busy;
wire advance = walking_time && !stall;
wire b_adds = b_full && advance;                         //station B adds its number this clock

//The tray and the count, written on this very tick
assign tray_write = b_adds && !shelf_full;
assign tray_write_spot = spot_now;
assign tray_count_low = count_now[2:0];
assign tray_write_tile = b_tile;
assign tray_write_number = {15'd0, b_number};

reg [8:0] clear_tile;
assign count_write = (state == CLEARING) || (b_adds && !shelf_full);
assign count_write_tile = (state == CLEARING) ? clear_tile : b_tile;
assign count_write_value = (state == CLEARING) ? 17'd0 : {fills_shelf, next_word};

//==================================================================================================================
//  End of frame: one shelf at a time
//==================================================================================================================
reg [8:0] end_tile;
reg [24:0] end_shelf;             //where this shelf starts (kept ready in a register)
reg [15:0] end_count;
reg [255:0] end_tray;
reg [2:0] end_filled;             //words used in the shelf's last burst
reg [12:0] end_burst;             //which burst that is
reg count_left;                   //the count still needs its own write (word 0 of the shelf's first burst)
wire [15:0] end_next = count_answer[15:0] + 16'd1;
//bytes to write for words 0 .. k-1 (as a mask: 1 = don't write)
function [31:0] mask_for_words(input [3:0] k);
    mask_for_words = ~((32'd1 << (k * 4)) - 32'd1);
endfunction

assign count_read = walking_time ? advance : (state == END_READ);
assign count_read_tile = walking_time ? tile_a : end_tile;
assign tray_read_tile = walking_time ? b_tile : end_tile;

assign card_ready = (state == RUNNING) && (!walking || (advance && last_tile));
wire take_card = card_valid && card_ready;
assign busy = (state != IDLE);

always @(posedge clk) begin
    if (reset) begin
        state <= IDLE;
        walking <= 1'b0;
        b_full <= 1'b0;
        last_valid <= 1'b0;
        b_forward <= 1'b0;
        sending_read <= 1'b0;
        mem_req <= 1'b0;
        frame_finished <= 1'b0;
        frame_ending <= 1'b0;
        overflow <= 1'b0;
    end else begin
        frame_finished <= 1'b0;
        sending_read <= 1'b0;

        //----- A full tray: one clock after reading it, its 8 numbers go out in one trip -----
        if (sending_read) begin
            mem_wr_data <= {send_last, tray_read[223:0]};                 //spots 0 .. 6 from the tray, 7 = the last
            mem_wr_mask <= (send_burst == 0) ? 32'h0000_000F : 32'h0;     //first burst: word 0 is the count, later
            mem_addr <= {1'b0, send_shelf + send_burst, 3'b000};
            mem_req <= 1'b1;
        end
        if (mem_req && mem_grant && state != END_WRITE) mem_req <= 1'b0;

        case (state)
            IDLE: begin
                if (frame_begin) begin
                    shelves <= shelves_start;
                    overflow <= 1'b0;
                    clear_tile <= 0;
                    last_valid <= 1'b0;
                    b_forward <= 1'b0;
                    frame_ending <= 1'b0;
                    state <= CLEARING;
                end
            end

            CLEARING: begin
                if (frame_end) frame_ending <= 1'b1;
                clear_tile <= clear_tile + 1'b1;
                if (clear_tile == TILES - 1) state <= frame_ending ? END_WAIT : RUNNING;
            end

            RUNNING, END_WAIT: begin
                if (advance) begin
                    //----- station B: ADD (this tile gets the number) -----
                    if (b_full) begin
                        //the count as it is after this clock (unchanged when the shelf is full), for forwarding
                        last_valid <= 1'b1;
                        last_tile_written <= b_tile;
                        last_count <= shelf_full ? count_full_now : {fills_shelf, next_word};
                        if (shelf_full)
                            overflow <= 1'b1;                                   //no room: dropped (an error)
                        if (tray_fills) begin                                   //the tray is full: send it
                            sending_read <= !shelf_full;                        //(its spots are read this clock)
                            send_shelf <= shelf_burst(shelves, b_tile, 13'd0);  //(set either way: only used when
                            send_burst <= burst_now;                            // sending_read says so)
                            send_last <= {15'd0, b_number};
                        end
                    end
                    //is the next tile in station B the one written last?
                    b_forward <= (b_full || last_valid) && ((b_full ? b_tile : last_tile_written) == tile_a);

                    //----- station A -> B: the tile being visited moves on; the walker steps -----
                    b_full <= walking;
                    b_tile <= tile_a;
                    b_number <= number;
                    if (walking) begin
                        if (last_tile) walking <= 1'b0;
                        else if (tx == last_tx) begin
                            tx <= first_tx;
                            ty <= ty + 1'b1;
                        end else
                            tx <= tx + 1'b1;
                    end
                end

                //----- a new card: its box -> tiles (pixel / 64 = drop the bottom 6 bits) -----
                if (take_card) begin
                    number <= card_number;
                    first_tx <= box_left[10:6];  tx <= box_left[10:6];  last_tx <= box_right[10:6];
                    ty <= box_top[9:5];  last_ty <= box_bottom[9:5];          //(tiles are 32 pixels tall)
                    walking <= box_wide && box_tall;       //= (box_left <= box_right) && (box_top <= box_bottom)
                end

                if (state == RUNNING && frame_end) state <= END_WAIT;
                if (state == END_WAIT && !walking && !b_full && !sender_busy) begin
                    end_tile <= 0;
                    state <= END_READ;
                end
            end

            //----- End of frame: each shelf's last burst + its count -----
            END_READ: begin
                end_shelf <= shelf_burst(shelves, end_tile, 13'd0);
                state <= END_DATA;                       //(its count and tray are read this clock)
            end
            END_DATA: begin
                end_count <= count_answer[15:0];         //(kept in registers: the next step has all clock long)
                end_tray <= tray_read;
                end_filled <= end_next[2:0];
                end_burst <= end_next[15:3];
                state <= END_BUILD;
            end
            END_BUILD: begin
                if (end_burst == 0) begin
                    //everything is in the first burst: the count in word 0, the numbers after it
                    mem_wr_data <= {end_tray[255:32], 16'd0, end_count};
                    mem_wr_mask <= mask_for_words({1'b0, end_filled});
                    mem_addr <= {1'b0, end_shelf, 3'b000};
                    count_left <= 1'b0;
                end else if (end_filled != 0) begin
                    //a partly full later burst, then the count separately
                    mem_wr_data <= end_tray;
                    mem_wr_mask <= mask_for_words({1'b0, end_filled});
                    mem_addr <= {1'b0, end_shelf + end_burst, 3'b000};
                    count_left <= 1'b1;
                end else begin
                    //the last burst already went out full: only the count
                    mem_wr_data <= {224'd0, 16'd0, end_count};
                    mem_wr_mask <= mask_for_words(4'd1);
                    mem_addr <= {1'b0, end_shelf, 3'b000};
                    count_left <= 1'b0;
                end
                mem_req <= 1'b1;
                state <= END_WRITE;
            end
            END_WRITE: begin
                if (mem_grant) begin
                    if (count_left) begin
                        mem_wr_data <= {224'd0, 16'd0, end_count};
                        mem_wr_mask <= mask_for_words(4'd1);
                        mem_addr <= {1'b0, end_shelf, 3'b000};
                        count_left <= 1'b0;                              //(mem_req stays up for this one)
                    end else begin
                        mem_req <= 1'b0;
                        state <= END_NEXT;
                    end
                end
            end
            END_NEXT: begin
                if (end_tile == TILES - 1) begin
                    frame_finished <= 1'b1;
                    state <= IDLE;
                end else begin
                    end_tile <= end_tile + 1'b1;
                    state <= END_READ;
                end
            end

            default: state <= IDLE;
        endcase
    end
end

endmodule
