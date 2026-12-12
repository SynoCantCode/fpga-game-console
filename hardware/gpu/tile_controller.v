// tile_controller.v
// The manager of the GPU's back half. It draws nothing itself: it fetches, prepares and gives orders.
// For each frame (after "frame_start"), for each of the 240 tiles, row by row:
//   1. read the tile's SHELF in DDR3: how many cards, then their numbers
//   2. for each card number: read the card (slots A and B: 128 bytes = 4 bursts; slot B holds a smooth triangle's
//      colour planes. Always fetched: simpler, and a small share of DDR3's traffic; main's 43f21cc, 2026-11-12)
//      from DDR3, have card_prep work out this
//      tile's starting numbers, hand the triangle to the raster
//   3. when every card is drawn (and the write-out has sent the tile before): SWAP the tile memory's sides, and tell
//      the write-out "send this tile"
//   4. next tile; after the last one, wait for its write-out, then "frame_done"
// At the very first frame it first wipes both sides of the tile memory (they hold leftovers after power-up).
//
// FETCHING AHEAD: asking DDR3 for a card and getting it back takes many clocks. So the controller works like an
// assembly line with three jobs running at the same time:
//   the FETCHER    walks the shelf and asks for cards, up to CARD_SLOTS cards ahead (not waiting for answers)
//   the ANSWERS    come back in the order they were asked; a small "what's coming" queue (tags) says whether each
//                  one is a shelf burst or the first or second half of a card. Whole cards wait in the WAITING ROOM
//   the SENDER     takes the next card from the waiting room, has card_prep prepare it, hands it to the raster
// So while the raster draws one triangle, the next cards are already on their way or waiting.
// (2026-12-11) The fetcher asks for the next card straight after a card's fourth burst, with no gap: its number and
// address are worked out ahead (the "pick2" registers). A gap ended the memory's run of reads and cost row changes.
//
// Where things are in DDR3 (addresses in bursts of 32 bytes, given at frame_start):
//   shelves: one per tile, SHELF_BURSTS long each, tile n's shelf at shelves_start + n x SHELF_BURSTS
//            word 0 = how many cards; words 1, 2, 3 ... = the card numbers (32 bits each, 8 words per burst)
//   cards:   256 bytes (8 bursts) each, card n at cards_start + n x 8

module tile_controller #(
    parameter [24:0] SHELF_BURSTS = 25'd2048,      //one shelf: 16,384 numbers x 4 bytes = 64 KB = 2,048 bursts
    parameter TILES_ACROSS = 20,
    parameter TILES_DOWN = 23,                     //tiles are 64 x 32: 720 / 32 = 22.5 (the last row 16 tall)
    parameter CARD_SLOTS = 16                      //how many cards may be on their way or waiting at once (a power of 2)
) (
    input wire clk,
    input wire reset,

    //===== Orders =====
    input wire frame_start,                 //1 for one clock: draw a frame
    input wire [24:0] shelves_start,        //  (with frame_start) where the shelves begin, in bursts
    input wire [24:0] cards_start,          //  where the cards begin
    input wire [24:0] frame_buffer_start,   //  where the frame buffer being drawn begins
    output reg frame_done,                  //1 for one clock: the whole frame is in the frame buffer
    output wire busy,
    output reg [3:0] perf_bits,             //(gpu_perf.v) {tile end, shelf wait, sender waiting for the raster, no card ready}

    //===== Reading DDR3 (through gpu_port_share) =====
    output reg mem_req,
    output wire [2:0] mem_cmd,
    output wire [28:0] mem_addr,
    input wire mem_grant,
    input wire mem_rd_valid,
    input wire [255:0] mem_rd_data,

    //===== card_prep =====
    output reg prep_start,
    output reg [1023:0] prep_card,          //slot A (bits 0 - 511) and slot B (512 - 1023)
    output wire [4:0] prep_tile_x,
    output wire [4:0] prep_tile_y,
    input wire prep_done,
    input wire prep_empty,

    //===== The raster =====
    output reg tri_valid,                   //the triangle from card_prep is ready for the raster
    input wire tri_ready,
    input wire raster_busy,

    //===== The tile memory and the write-out =====
    output reg swap,
    output reg wo_start,
    output reg wo_send,
    output wire [4:0] wo_tile_x,
    output wire [4:0] wo_tile_y,
    output wire [24:0] wo_frame_start,
    input wire wo_busy
);

localparam CMD_READ = 3'b001;
localparam TILES = TILES_ACROSS * TILES_DOWN;

//==================================================================================================================
//  The tile loop (and the fetcher, which runs inside it)
//==================================================================================================================
localparam IDLE          = 5'd0;
localparam WIPE_START    = 5'd1;    //start-up: the write-out wipes a side without sending it
localparam WIPE_GAP      = 5'd2;
localparam WIPE_WAIT     = 5'd3;
localparam WIPE_SWAP     = 5'd4;
localparam WIPE_SWAP_END = 5'd5;
localparam TILE_BEGIN    = 5'd6;    //a new tile: ask for the first burst of its shelf
localparam SHELF_ASK     = 5'd7;    //FETCHER: asking for a shelf burst
localparam SHELF_WAIT    = 5'd8;    //FETCHER: waiting for it (the next card numbers are in it)
localparam NEXT_CARD     = 5'd9;    //FETCHER: the next card on the shelf (or the shelf is done)
localparam CARD_ASK0     = 5'd10;   //FETCHER: asking for a card's first burst...
localparam CARD_ASK1     = 5'd11;   //...its second
localparam TILE_FINISH   = 5'd12;   //every card asked for: wait until all are drawn, and the write-out is free
localparam TILE_SWAP     = 5'd13;
localparam TILE_WRITEOUT = 5'd14;
localparam TILE_NEXT     = 5'd15;
localparam FRAME_FINISH  = 5'd16;   //wait for the last tile's write-out
localparam NEXT_PICK     = 5'd17;   //FETCHER: work out the next card's number and address (one clock ahead)
localparam CARD_ASK2     = 5'd18;   //...its third (slot B's first half)
localparam CARD_ASK3     = 5'd19;   //...and its fourth
reg [4:0] state;

//The frame's addresses (kept from frame_start)
reg [24:0] shelves, cards, frame_buffer;

//Where we are
reg [4:0] tile_x;
reg [4:0] tile_y;
reg [8:0] tile_index;        //0 .. 459: tile_y x 20 + tile_x
reg wiped;                   //the start-up wipe is done
reg wipe_round;              //which of the two sides is being wiped

//The shelf being read
reg [15:0] count;            //how many cards on this shelf
reg [15:0] entry;            //which of them the fetcher asks for next (0 = the first)
reg [255:0] shelf_burst;     //the shelf's burst we have (8 words)
reg [12:0] loaded_burst;     //which burst of the shelf that is
reg [12:0] asking_burst;     //which burst of the shelf is being fetched
reg shelf_arrived;           //the shelf burst being fetched has come back

//Card number "entry" sits at word entry + 1 of the shelf (word 0 is the count): burst (entry + 1) / 8, word (entry + 1) % 8
wire [15:0] entry_word = entry + 16'd1;
wire [12:0] needed_burst = entry_word[15:3];
wire [2:0] word_in_burst = entry_word[2:0];
wire [31:0] card_number = shelf_burst[word_in_burst * 32 +: 32];

reg [24:0] shelf_address;                                              //this tile's shelf: + one shelf per tile

reg [24:0] read_burst;       //the address being asked for

//Worked out in NEXT_PICK, used in NEXT_CARD (kept in registers: shorter paths)
reg pick_done;               //every card on the shelf has been asked for
reg pick_need_shelf;         //the next number is in a shelf burst we don't have yet
reg [12:0] pick_shelf_burst; //  which burst that is
reg [24:0] pick_shelf_address;
reg [24:0] pick_card_address;

//The card after "entry", worked out ahead every tick
//(entry holds still for 3+ ticks while a card is asked for, so these are ready by CARD_ASK3)
wire [15:0] entry2_word = entry + 16'd2;
wire [31:0] card_number2 = shelf_burst[entry2_word[2:0] * 32 +: 32];
//no card after this one
reg pick2_done;
//its number is in a shelf burst we don't have
reg pick2_need_shelf;
reg [24:0] pick2_card_address;
always @(posedge clk) begin
    pick2_done <= (entry + 16'd1 == count);
    pick2_need_shelf <= (entry2_word[15:3] != loaded_burst);
    pick2_card_address <= cards + {card_number2[16:0], 3'b000};
end
assign mem_cmd = CMD_READ;
assign mem_addr = {1'b0, read_burst, 3'b000};

//==================================================================================================================
//  The "what's coming" queue: one tag per request, in order; answers come back in the same order
//==================================================================================================================
localparam TAG_SHELF  = 3'd0;
localparam TAG_CARD0  = 3'd1;        //a card's bursts 0, 1, 2, 3
localparam TAG_CARD1  = 3'd2;
localparam TAG_CARD2  = 3'd3;
localparam TAG_CARD3  = 3'd4;
//(64 slots: at most 16 cards x 2 halves + 1 shelf burst are ever on their way)
reg [2:0] tags [0:127];
reg [6:0] tag_in, tag_out;            //(7 bits: wrap around after 127 by themselves)
reg [7:0] tags_waiting;              //requests sent whose answers haven't come back

//A request is granted: remember what its answer will be (decided by the step the fetcher is on)
wire push_tag = mem_grant;           //(only the fetcher's steps ask, so every grant is one of these)
wire [2:0] new_tag = (state == CARD_ASK0) ? TAG_CARD0 : (state == CARD_ASK1) ? TAG_CARD1 :
                     (state == CARD_ASK2) ? TAG_CARD2 : (state == CARD_ASK3) ? TAG_CARD3 : TAG_SHELF;
wire [2:0] arriving_tag = tags[tag_out];

//==================================================================================================================
//  The waiting room: whole cards, in order, until the sender takes them
//==================================================================================================================
//(2026-11-16) In the chip's small LUT memories (16 entries of 4 bits in 4 LUTs), NOT block RAM: left to itself Gowin put
//these 16 cards into 24 wide block RAMs = 48 physical blocks, each 1/64 used (a block holds 1,024 x 18 bits; found with
//tools/bsram_report.py). A LUT memory is read without a clock; prep_card (a register) catches the card as before.
//(2026-11-17, the chip was too full) The room is FOUR memories, one per burst of a card (256 bits each). Each burst
//is written into its quarter of the card's slot as it arrives. Before, a card's first 3 bursts waited in registers
//(part_card: 768 flip-flops) and the whole card was written with its fourth; the same card is in the slot on the
//same clock either way: when the fourth burst arrives and room_in moves on. (A card's 4 bursts arrive in order with
//no other card's between them, and room_in only moves at the fourth: all four go to the same slot. The slot at
//room_in holds no waiting card: the room is never full while a card is on its way, because cards_out counts both.)
(* syn_ramstyle = "distributed_ram" *) reg [255:0] room0 [0:CARD_SLOTS-1];     //each card's burst 0 (bits 0 - 255)
(* syn_ramstyle = "distributed_ram" *) reg [255:0] room1 [0:CARD_SLOTS-1];     //  burst 1 (256 - 511)
(* syn_ramstyle = "distributed_ram" *) reg [255:0] room2 [0:CARD_SLOTS-1];     //  burst 2 (512 - 767)
(* syn_ramstyle = "distributed_ram" *) reg [255:0] room3 [0:CARD_SLOTS-1];     //  burst 3 (768 - 1023)
localparam SLOT_BITS = $clog2(CARD_SLOTS);
reg [SLOT_BITS-1:0] room_in, room_out;   //(wrap around after the last slot by themselves)
reg [SLOT_BITS:0] room_count;
reg [SLOT_BITS:0] cards_out;         //cards asked for (or waiting) that the sender hasn't taken yet
wire [1023:0] room_front = {room3[room_out], room2[room_out], room1[room_out], room0[room_out]};   //the next card out

//==================================================================================================================
//  The sender: waiting room -> card_prep -> raster
//==================================================================================================================
localparam SEND_IDLE = 2'd0;
localparam SEND_PREP = 2'd1;         //card_prep is working
localparam SEND_HAND = 2'd2;         //waiting for the raster to take it
reg [1:0] sender;
wire sender_takes = (sender == SEND_IDLE) && (room_count != 0);

assign prep_tile_x = tile_x;
assign prep_tile_y = tile_y;
assign wo_tile_x = tile_x;
assign wo_tile_y = tile_y;
assign wo_frame_start = frame_buffer;
assign busy = (state != IDLE);

//(the speed counters' bits, in registers: gpu_perf.v)
always @(posedge clk)
    perf_bits <= {state == TILE_FINISH, state == SHELF_WAIT, sender == SEND_HAND, (sender == SEND_IDLE) && (room_count == 0)};

//Everything for this tile is drawn: nothing asked for, waiting, being prepared or drawn
wire tile_drained = (cards_out == 0) && (tags_waiting == 0) && (sender == SEND_IDLE) && !raster_busy;

always @(posedge clk) begin
    if (reset) begin
        state <= IDLE;
        mem_req <= 1'b0;
        prep_start <= 1'b0;
        tri_valid <= 1'b0;
        swap <= 1'b0;
        wo_start <= 1'b0;
        wo_send <= 1'b0;
        frame_done <= 1'b0;
        wiped <= 1'b0;
        tag_in <= 0;  tag_out <= 0;  tags_waiting <= 0;
        room_in <= 0;  room_out <= 0;  room_count <= 0;
        cards_out <= 0;
        sender <= SEND_IDLE;
        shelf_arrived <= 1'b0;
    end else begin
        prep_start <= 1'b0;
        frame_done <= 1'b0;

        //---------------------------------------------------------------------------------------------------------
        //  ANSWERS: each one goes where its tag says
        //---------------------------------------------------------------------------------------------------------
        if (mem_rd_valid) begin
            tag_out <= tag_out + 1'b1;
            case (arriving_tag)
                TAG_SHELF: begin
                    shelf_burst <= mem_rd_data;
                    loaded_burst <= asking_burst;
                    if (asking_burst == 0) count <= mem_rd_data[15:0];          //word 0 of the shelf
                    shelf_arrived <= 1'b1;
                end
                TAG_CARD0: room0[room_in] <= mem_rd_data;
                TAG_CARD1: room1[room_in] <= mem_rd_data;
                TAG_CARD2: room2[room_in] <= mem_rd_data;
                default: begin                                               //TAG_CARD3: the card is whole
                    room3[room_in] <= mem_rd_data;
                    room_in <= room_in + 1'b1;
                end
            endcase
        end
        //(the tag queue and the waiting room count up and down below, all at once)

        //---------------------------------------------------------------------------------------------------------
        //  THE SENDER
        //---------------------------------------------------------------------------------------------------------
        case (sender)
            SEND_IDLE: begin
                if (sender_takes) begin
`ifdef COLLISION_JUNK
                    //(tests only: junk if this slot is being written on the same tick; see tile_bank.v)
                    prep_card <= (mem_rd_valid && arriving_tag != TAG_SHELF &&
                                  room_in == room_out) ? {32{$random}} : room_front;
`else
                    prep_card <= room_front;
`endif
                    room_out <= room_out + 1'b1;
                    prep_start <= 1'b1;
                    sender <= SEND_PREP;
                end
            end
            SEND_PREP: begin
                if (prep_done) begin
                    if (prep_empty) sender <= SEND_IDLE;        //nothing of it in this tile: skip
                    else begin
                        tri_valid <= 1'b1;
                        sender <= SEND_HAND;
                    end
                end
            end
            SEND_HAND: begin
                if (tri_ready) begin                            //the raster takes it on this tick
                    tri_valid <= 1'b0;
                    sender <= SEND_IDLE;
                end
            end
            default: sender <= SEND_IDLE;
        endcase

        //---------------------------------------------------------------------------------------------------------
        //  THE TILE LOOP AND THE FETCHER
        //---------------------------------------------------------------------------------------------------------
        case (state)
            IDLE: begin
                if (frame_start) begin
                    shelves <= shelves_start;
                    shelf_address <= shelves_start;
                    cards <= cards_start;
                    frame_buffer <= frame_buffer_start;
                    tile_x <= 0;  tile_y <= 0;  tile_index <= 0;
                    wipe_round <= 1'b0;
                    state <= wiped ? TILE_BEGIN : WIPE_START;
                end
            end

            //----- Start-up only: wipe both sides of the tile memory -----
            WIPE_START: begin
                wo_start <= 1'b1;
                wo_send <= 1'b0;                     //wipe, don't send
                state <= WIPE_GAP;
            end
            WIPE_GAP: begin
                wo_start <= 1'b0;
                state <= WIPE_WAIT;
            end
            WIPE_WAIT: begin
                if (!wo_busy) state <= WIPE_SWAP;
            end
            WIPE_SWAP: begin
                swap <= 1'b1;
                state <= WIPE_SWAP_END;
            end
            WIPE_SWAP_END: begin
                swap <= 1'b0;
                if (wipe_round) begin
                    wiped <= 1'b1;
                    state <= TILE_BEGIN;
                end else begin
                    wipe_round <= 1'b1;
                    state <= WIPE_START;
                end
            end

            //----- A tile: the fetcher starts with the shelf's first burst -----
            TILE_BEGIN: begin
                entry <= 0;
                count <= 0;
                asking_burst <= 0;
                read_burst <= shelf_address;
                shelf_arrived <= 1'b0;
                mem_req <= 1'b1;
                state <= SHELF_ASK;
            end
            SHELF_ASK: begin
                if (mem_grant) begin
                    mem_req <= 1'b0;
                    state <= SHELF_WAIT;
                end
            end
            SHELF_WAIT: begin
                if (shelf_arrived) state <= NEXT_PICK;
            end

            NEXT_PICK: begin
                pick_done <= (entry == count);
                pick_need_shelf <= (needed_burst != loaded_burst);
                pick_shelf_burst <= needed_burst;
                pick_shelf_address <= shelf_address + needed_burst;
                pick_card_address <= cards + {card_number[16:0], 3'b000};   //card n at cards_start + n x 8
                state <= NEXT_CARD;
            end
            NEXT_CARD: begin
                if (pick_done) begin
                    state <= TILE_FINISH;                                //every card on the shelf is asked for
                end else if (pick_need_shelf) begin
                    asking_burst <= pick_shelf_burst;                    //the number is in the shelf's next burst
                    read_burst <= pick_shelf_address;
                    shelf_arrived <= 1'b0;
                    mem_req <= 1'b1;
                    state <= SHELF_ASK;
                end else if (cards_out < CARD_SLOTS) begin               //room for one more card on its way
                    read_burst <= pick_card_address;
                    mem_req <= 1'b1;
                    state <= CARD_ASK0;
                end
                //(otherwise: all slots busy, wait here)
            end
            CARD_ASK0: begin
                if (mem_grant) begin
                    read_burst <= read_burst + 1'b1;                     //the card's second burst
                    state <= CARD_ASK1;
                end
            end
            CARD_ASK1: begin
                if (mem_grant) begin
                    read_burst <= read_burst + 1'b1;                     //slot B's first burst
                    state <= CARD_ASK2;
                end
            end
            CARD_ASK2: begin
                if (mem_grant) begin
                    read_burst <= read_burst + 1'b1;                     //slot B's second
                    state <= CARD_ASK3;
                end
            end
            CARD_ASK3: begin
                if (mem_grant) begin
                    entry <= entry + 1'b1;
                    //the next card is ready: ask for it at once (the request stays up)
                    if (!pick2_done && !pick2_need_shelf && cards_out < CARD_SLOTS) begin
                        read_burst <= pick2_card_address;
                        state <= CARD_ASK0;
                    //otherwise the slow way: shelf, last card or full slots
                    end else begin
                        mem_req <= 1'b0;
                        state <= NEXT_PICK;
                    end
                end
            end

            //----- The tile is drawn: swap, send it, next tile -----
            TILE_FINISH: begin
                if (tile_drained && !wo_busy) state <= TILE_SWAP;
            end
            TILE_SWAP: begin
                swap <= 1'b1;
                state <= TILE_WRITEOUT;
            end
            TILE_WRITEOUT: begin
                swap <= 1'b0;
                wo_start <= 1'b1;
                wo_send <= 1'b1;
                state <= TILE_NEXT;
            end
            TILE_NEXT: begin
                wo_start <= 1'b0;                                        //(the write-out took this tile's number)
                if (tile_index == TILES - 1) begin
                    state <= FRAME_FINISH;
                end else begin
                    tile_index <= tile_index + 1'b1;
                    shelf_address <= shelf_address + SHELF_BURSTS;
                    if (tile_x == TILES_ACROSS - 1) begin
                        tile_x <= 0;
                        tile_y <= tile_y + 1'b1;
                    end else
                        tile_x <= tile_x + 1'b1;
                    state <= TILE_BEGIN;
                end
            end
            FRAME_FINISH: begin
                if (!wo_busy) begin
                    frame_done <= 1'b1;
                    state <= IDLE;
                end
            end

            default: state <= IDLE;
        endcase

        //---------------------------------------------------------------------------------------------------------
        //  The counters (each may go up and down on the same tick)
        //---------------------------------------------------------------------------------------------------------
        if (push_tag) begin
            tags[tag_in] <= new_tag;
            tag_in <= tag_in + 1'b1;
        end
        tags_waiting <= tags_waiting + push_tag - mem_rd_valid;

        //the waiting room: + a card whose last burst arrived, - a card the sender took
        room_count <= room_count + (mem_rd_valid && arriving_tag == TAG_CARD3) - sender_takes;

        //cards out: + a card the fetcher starts asking for, - a card the sender took
        cards_out <= cards_out + (state == CARD_ASK0 && mem_grant) - sender_takes;
    end
end

endmodule
