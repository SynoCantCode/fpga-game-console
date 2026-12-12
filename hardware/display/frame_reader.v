//frame_reader.v
//The display's link to memory: reads the frame buffer from DDR3 and hands the display one pixel per tick.
//  MEMORY SIDE (mem_clk, 100 MHz): asks the arbiter (as port 1) for the frame buffer's bursts in order, 0 .. 115,199,
//    then again from 0, always ahead of the display, but only while the answers will fit in the FIFO.
//    The first burst of every frame is marked, so the display side can always find the start of a frame.
//    WHICH frame buffer it reads (there are three: triple buffering) is the "show_start" input. It is taken up only at
//    the top of the picture (when the reading wraps back to the first burst), so a frame is never half one buffer,
//    half another; "switched" says when that happened (frame_buffers.v keeps track of the three).
//  The FIFO (async_fifo): carries the bursts across from 100 MHz to the display's 74.17 MHz.
//  DISPLAY SIDE (pixel_clk): each visible pixel takes the next of the 8 pixels in the FIFO's front entry.
//    During the hidden rows below the picture, it throws away entries until the front one is a frame start
//    (so after any glitch the next frame is right again). A pixel needed while the FIFO is empty is shown
//    black and counted (an "underrun").
//Pixels are 0xAARRGGBB; a burst is 8 pixels, the leftmost in the lowest 32 bits.

module frame_reader #(
    parameter FRAME_BURSTS = 115_200              //bursts per frame: 1280 x 720 pixels / 8
) (
    //Memory side
    input wire mem_clk,
    input wire mem_reset,
    input wire [24:0] show_start,       //which frame buffer to show (where it starts in DDR3, in bursts of 32 bytes)
    output reg switched,                //1 for one tick: the reading just started a frame from show_start
    output reg req,                     //to the arbiter: asking for a read
    output wire [2:0] cmd,              //always a read
    output wire [28:0] addr,            //the next burst's address
    input wire grant,                   //from the arbiter: the read went out
    input wire rd_valid,                //from the arbiter: rd_data is our answer
    input wire [255:0] rd_data,

    //Display side
    input wire pixel_clk,
    input wire pixel_reset,
    input wire visible,                 //1 = a pixel is needed this tick
    input wire below_picture,           //1 = the hidden rows below the picture (a good moment to line up)
    output wire [7:0] red,
    output wire [7:0] green,
    output wire [7:0] blue,
    output reg [31:0] underruns         //pixels shown black because the FIFO was empty (should stay 0)
);

localparam CMD_READ = 3'b001;
localparam FIFO_ENTRIES = 256;

//===== Memory side =====
reg [24:0] next_burst;        //which burst of the frame to ask for next
reg [24:0] next_address;      //its address in DDR3 (kept in a register: the arbiter's path stays short)
reg [24:0] answer_burst;      //which burst of the frame the next answer is (answers come back in order)
reg [9:0] on_the_way;         //reads asked for whose answers haven't arrived yet
//(2026-12-05, fix S) "this burst is the frame's last one" as REGISTERS, worked out when each counter moves (the count
//after this one is the last when this one is FRAME_BURSTS - 2). Before, "next_burst == FRAME_BURSTS - 1" (a 25-bit
//compare) sat in front of the pick and the + 1 that grant waits on: 10 steps in a row in the synthesized design
//(tools/logic_depth.py), on the memory clock. The same counts on the same clocks.
reg next_is_last;             //next_burst == FRAME_BURSTS - 1
reg answer_is_last;           //answer_burst == FRAME_BURSTS - 1
wire [8:0] fifo_count;        //entries in the FIFO, as the memory side sees it

//Only ask if the answer will have room when it arrives: what's in the FIFO + what's on its way < its size.
//Decided one tick early and kept in a register (req), so this sum isn't part of the arbiter's long chain of logic.
//Because the decision is then a tick old, it keeps a few slots spare (SPARE) to stay safe.
//(2026-12-03, harden 2: the decision is now 3 ticks old, not 1; see below. SPARE 4 -> 6 covers the 2 extra ticks,
//in each of which at most one more read can be granted.)
localparam SPARE = 6;
//RUNS (2026-11-13, "more triangles": the board's DDR3 ran at ~7-15% of its speed, its row / read-write switching
//almost every command). Asking whenever there was room meant one read at a time, slipped in between the GPU's writes:
//a switch for DDR3 each time. Now a run starts only when there is room for RUN reads, and then keeps going until the
//FIFO is full (the same stop as before): the reads come as runs of about RUN neighbouring bursts (one DDR3 row).
localparam RUN = 8;
assign cmd = CMD_READ;
assign addr = {1'b0, next_address, 3'b000};

//TIMING (2026-12-03, harden 2): the sum fifo_count + on_the_way and its two compares used to feed req directly, and
//req sits beside the arbiter, far from the FIFO (a 4.2 ns wire after an adder chain on clk_100). Now each step is a
//register next to the FIFO (in_use, then the two room bits), and only a finished 1-bit answer crosses the chip.
reg [9:0] in_use;             //fifo_count + on_the_way, a tick old
reg room_to_continue;         //room to keep a run going (under FIFO_ENTRIES - SPARE)
reg room_to_start;            //room for a whole new run (under FIFO_ENTRIES - SPARE - RUN)
always @(posedge mem_clk) begin
    if (mem_reset) begin
        in_use <= 0;
        room_to_continue <= 0;
        room_to_start <= 0;
    end else begin
        in_use <= fifo_count + on_the_way;
        room_to_continue <= in_use < (FIFO_ENTRIES - SPARE);
        room_to_start <= in_use < (FIFO_ENTRIES - SPARE - RUN);
    end
end

always @(posedge mem_clk) begin
    if (mem_reset) begin
        next_burst <= 0;
        next_address <= show_start;
        answer_burst <= 0;
        next_is_last <= (FRAME_BURSTS == 1);
        answer_is_last <= (FRAME_BURSTS == 1);
        on_the_way <= 0;
        req <= 0;
        switched <= 0;
    end else begin
        req <= req ? room_to_continue          //in a run: until full
                   : room_to_start;            //start: room for a whole run
        switched <= 0;
        if (grant) begin
            if (next_is_last) begin
                next_burst <= 0;                      //the top of the picture: start the next frame from show_start
                next_address <= show_start;
                next_is_last <= (FRAME_BURSTS == 1);
                switched <= 1;
            end else begin
                next_burst <= next_burst + 1;
                next_address <= next_address + 1;
                next_is_last <= (next_burst == FRAME_BURSTS - 2);
            end
        end
        if (rd_valid) begin
            answer_burst <= answer_is_last ? 0 : answer_burst + 1;
            answer_is_last <= answer_is_last ? (FRAME_BURSTS == 1) : (answer_burst == FRAME_BURSTS - 2);
        end
        on_the_way <= on_the_way + grant - rd_valid;
    end
end

//===== The FIFO: each entry = a burst + 1 bit "this is the first burst of a frame" =====
wire [256:0] front;           //the FIFO's front entry (display side)
wire fifo_empty;
wire take_entry;

async_fifo #(.WIDTH(257), .ADDR_BITS(8)) fifo (
    .write_clk(mem_clk), .write_reset(mem_reset),
    .write_en(rd_valid), .write_data({answer_burst == 0, rd_data}),
    .full(), .write_count(fifo_count),
    .read_clk(pixel_clk), .read_reset(pixel_reset),
    .read_en(take_entry), .read_data(front), .empty(fifo_empty)
);

//===== Display side =====
reg [2:0] pixel_in_entry;      //which of the front entry's 8 pixels comes next
wire frame_start_in_front = front[256];

//Below the picture: throw entries away until the front one starts a frame. In the picture: one pixel per tick
//TIMING (2026-12-03, IOB_r2: 4 pixel_clk paths 0.1 ns short): the throw-away decision used to go from the FIFO's
//block RAM output (the frame-start bit) through this logic into the RAM's next read address in ONE tick, over wires
//that crossed ~90 rows of the chip. Now it is DECIDED one tick (skip_decided, a register) and ACTED on the next,
//and only on every other tick (skip_phase), so the front entry it decided about is still the front entry when it
//acts: an entry taken on an acting tick shows up at the front on the next (non-acting) tick, which decides about it.
//Throwing away happens at half speed, only during the hidden rows below the picture: far more than enough.
reg skip_decided;
reg skip_phase;
wire skip_wanted = below_picture && !fifo_empty && !frame_start_in_front;
wire skipping = skip_decided && skip_phase && below_picture;
wire last_pixel_of_entry = (pixel_in_entry == 3'd7);
assign take_entry = skipping || (visible && !fifo_empty && last_pixel_of_entry);

always @(posedge pixel_clk) begin
    if (pixel_reset) begin
        skip_decided <= 1'b0;
        skip_phase <= 1'b0;
    end else begin
        //on an acting tick the front may change, so nothing is decided from it: decide only on the other ticks
        skip_decided <= skip_phase ? 1'b0 : skip_wanted;
        skip_phase <= !skip_phase;
    end
end

//The pixel: 32 bits out of the front entry, 0xAARRGGBB; black if there's nothing there
wire [31:0] pixel = front[pixel_in_entry*32 +: 32];
wire have_pixel = visible && !fifo_empty;
assign red   = have_pixel ? pixel[23:16] : 8'd0;
assign green = have_pixel ? pixel[15:8]  : 8'd0;
assign blue  = have_pixel ? pixel[7:0]   : 8'd0;

always @(posedge pixel_clk) begin
    if (pixel_reset) begin
        pixel_in_entry <= 0;
        underruns <= 0;
    end else begin
        if (below_picture)
            pixel_in_entry <= 0;                          //line up: the next frame starts at pixel 0 of an entry
        else if (have_pixel)
            pixel_in_entry <= pixel_in_entry + 1;         //3 bits: after 7 it wraps to 0 by itself
        if (visible && fifo_empty)
            underruns <= underruns + 1;
    end
end
//idsfbpiqsadndcusadca
endmodule
