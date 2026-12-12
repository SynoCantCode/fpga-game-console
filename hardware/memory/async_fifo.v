//async_fifo.v
//A FIFO whose two sides run on different, unrelated clocks: data goes in on write_clk and comes out on read_clk.
//First use: carrying pixels from the memory side (100 MHz) to the display (74.17 MHz). The classic design:
//  - the data sits in block RAM with two doors, one per clock
//  - each side keeps its own pointer; a pointer crosses to the other clock in Gray code (only one bit changes per
//    step, so a pointer caught mid-change reads as the old or the new value, never nonsense), through 2 flip-flops
//  - "full" is worked out on the write side, "empty" on the read side, each from a slightly old copy of the other
//    side's pointer: always the safe direction (it may look a tick fuller or emptier than it is, never the reverse)

module async_fifo #(
    parameter WIDTH = 256,                  //bits per entry (256 = one 32-byte burst = 8 pixels)
    parameter ADDR_BITS = 8,                //2^8 = 256 entries
    parameter SMALL = 0                     //1 = keep the entries in LUT memories, not block RAM (see "The storage")
) (
    //The write side
    input wire write_clk,
    input wire write_reset,
    input wire write_en,                    //1 = put write_data in this tick (only while not full)
    input wire [WIDTH-1:0] write_data,
    output wire full,                       //1 = no room: don't write
    output wire [ADDR_BITS:0] write_count,  //how many entries are in, as the write side sees it

    //The read side
    input wire read_clk,
    input wire read_reset,
    input wire read_en,                     //1 = take the oldest entry this tick (only while not empty)
    output wire [WIDTH-1:0] read_data,      //the oldest entry (valid while not empty)
    output wire empty                       //1 = nothing to read
);

localparam DEPTH = 1 << ADDR_BITS;

//Gray code: from a normal number, and back
function [ADDR_BITS:0] to_gray(input [ADDR_BITS:0] number);
    to_gray = number ^ (number >> 1);
endfunction

function [ADDR_BITS:0] from_gray(input [ADDR_BITS:0] gray);
    integer i;
    begin
        from_gray[ADDR_BITS] = gray[ADDR_BITS];
        for (i = ADDR_BITS - 1; i >= 0; i = i - 1)
            from_gray[i] = from_gray[i+1] ^ gray[i];
    end
endfunction

//===== The pointers that cross between the two sides (in Gray code) =====
reg [ADDR_BITS:0] write_ptr_gray;     //the write pointer, in Gray code: the read side looks at this
reg [ADDR_BITS:0] read_ptr_gray;      //the read pointer, in Gray code: the write side looks at this (set in piece 3)

//===== The write side: everything here runs on write_clk =====
reg [ADDR_BITS:0] write_ptr;                  //where the next entry goes (the top bit counts laps)
reg [ADDR_BITS:0] read_gray_1, read_gray_2;   //the read side's pointer, caught by 2 flip-flops

//where the reader was, a couple of ticks ago: converted from Gray code INTO A REGISTER (timing, 2026-11-12, as main's
//557af04: the conversion is a chain of XORs; straight into "full" and the RAM's enable it was too slow for 100 MHz in
//the crossing's 128-place answer FIFO). A tick older = the safe direction: the FIFO only looks a tick fuller
reg [ADDR_BITS:0] read_ptr_seen;

assign write_count = write_ptr - read_ptr_seen;   //entries in: how far the writer is ahead of the reader
assign full = (write_count == DEPTH);             //a whole lap ahead = no room

//Moving the pointer, and catching the read side's pointer
always @(posedge write_clk) begin
    if (write_reset) begin
        write_ptr <= 0;
        write_ptr_gray <= 0;
        read_gray_1 <= 0;
        read_gray_2 <= 0;
        read_ptr_seen <= 0;
    end else begin
        read_ptr_seen <= from_gray(read_gray_2);
        if (write_en && !full) begin
            write_ptr <= write_ptr + 1;
            write_ptr_gray <= to_gray(write_ptr + 1);   //what the read side will see
        end
        read_gray_1 <= read_ptr_gray;    //flip-flop 1: may catch it mid-change...
        read_gray_2 <= read_gray_1;      //flip-flop 2: ...it has a whole tick to settle before we use it
    end
end

//===== The read side: everything here runs on read_clk =====
reg [ADDR_BITS:0] read_ptr;                    //the next entry to take (the top bit counts laps)
reg [ADDR_BITS:0] write_gray_1, write_gray_2;  //the write side's pointer, caught by 2 flip-flops
reg [WIDTH-1:0] read_data_reg;

//where the writer was, a couple of ticks ago (into a register, as read_ptr_seen: a tick older = it only looks a tick
//emptier; an entry shows up 3+ read ticks after its write)
reg [ADDR_BITS:0] write_ptr_seen;

assign empty = (read_ptr == write_ptr_seen);   //same slot, same lap = nothing waiting

wire take = read_en && !empty;                                 //an entry is taken this tick
wire [ADDR_BITS:0] read_ptr_next = read_ptr + take;            //where the pointer will be after this tick

//===== The storage: a write door (on write_clk) and a read door (on read_clk) =====
//Writing: an entry goes into the slot the write pointer's bottom bits pick. Reading: always the slot the read pointer
//is about to be on goes into read_data_reg, so read_data is ready the moment the pointer gets there.
//  SMALL = 0: block RAM. Right for hundreds of entries (the display's 256, the crossing's 128 answers).
//  SMALL = 1 (2026-11-16): the chip's small LUT memories (16 entries of 4 bits in 4 LUTs). Right for a FEW entries: on
//  this chip a block RAM holds 1,024 x 18 bits and a wide entry takes one block per 18 bits, so the GPU crossing's
//  16-entry request FIFO (324 bits) took 18 whole blocks, each 1/64 used (found with tools/bsram_report.py).
//  A LUT memory is read without a clock; read_data_reg is what catches it, exactly as it catches the block RAM's
//  answer. It only ever matters for a slot written at least 3 read ticks before "empty" lets go of it (the pointers'
//  crossing takes that long), so the slot is long settled; while the FIFO is empty the register may catch a slot in
//  the middle of being written, and nothing looks at it then.
//(The same two blocks twice: only the memory's kind differs.)
generate
    if (SMALL) begin : small_storage
        (* syn_ramstyle = "distributed_ram" *) reg [WIDTH-1:0] ram [0:DEPTH-1];
        always @(posedge write_clk) begin
            if (write_en && !full)
                ram[write_ptr[ADDR_BITS-1:0]] <= write_data;
        end
        always @(posedge read_clk)
            read_data_reg <= ram[read_ptr_next[ADDR_BITS-1:0]];
    end else begin : block_storage
        reg [WIDTH-1:0] ram [0:DEPTH-1];
        always @(posedge write_clk) begin
            if (write_en && !full)
                ram[write_ptr[ADDR_BITS-1:0]] <= write_data;
        end
        always @(posedge read_clk)
            read_data_reg <= ram[read_ptr_next[ADDR_BITS-1:0]];
    end
endgenerate

assign read_data = read_data_reg;

//Moving the pointer, and catching the write side's pointer
always @(posedge read_clk) begin
    if (read_reset) begin
        read_ptr <= 0;
        read_ptr_gray <= 0;
        write_gray_1 <= 0;
        write_gray_2 <= 0;
        write_ptr_seen <= 0;
    end else begin
        write_ptr_seen <= from_gray(write_gray_2);
        read_ptr <= read_ptr_next;
        read_ptr_gray <= to_gray(read_ptr_next);   //what the write side will see
        write_gray_1 <= write_ptr_gray;            //flip-flop 1: may catch it mid-change...
        write_gray_2 <= write_gray_1;              //flip-flop 2: ...settled before we use it
    end
end

endmodule
