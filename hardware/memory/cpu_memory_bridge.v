//cpu_memory_bridge.v
//Connects the CPU's memory bus (64-bit AHB, the CPU is the master) to the memory arbiter (as a client: port 3).
//The CPU asks for small pieces (1, 2, 4 or 8 bytes, or bursts of 8-byte pieces for its 32-byte cache lines);
//memory works in 32-byte blocks. So:
//  READ:  a new read (NONSEQ) fetches the whole 32-byte block it's in; the rest of the same burst (SEQ, inside that
//         block) is answered from the fetched block straight away. The CPU waits (HREADY = 0) while memory works.
//  WRITE: each written piece goes to memory at once, as a 32-byte write with a byte mask that only lets the CPU's
//         bytes through (the mask was made for exactly this).
//Everything runs on one clock: the memory side's 100 MHz (we give the same clock to the CPU's memory bus).

module cpu_memory_bridge (
    input wire clk,                   //100 MHz: the memory side's clock (also the CPU's memory-bus clock)
    input wire reset,

    //The CPU's memory bus (AHB): the CPU asks, we answer
    input wire [31:0] haddr,          //which address
    input wire [1:0] htrans,          //00 idle, 01 busy (a pause), 10 a new transfer, 11 the next of a burst
    input wire hwrite,                //1 = write, 0 = read
    input wire [2:0] hsize,           //how many bytes: 0 = 1, 1 = 2, 2 = 4, 3 = 8
    input wire [63:0] hwdata,         //the data to write (during the data phase)
    output wire [63:0] hrdata,        //the data read
    output wire hready,               //1 = done; 0 = wait (the CPU holds still)
    output wire hresp,                //0 = okay (we never report errors)

    //To the memory arbiter (a client, like the frame reader)
    output wire req,
    output wire [2:0] cmd,
    output wire [28:0] addr,
    output wire [255:0] wr_data,
    output wire [31:0] wr_mask,
    input wire grant,
    input wire rd_valid,
    input wire [255:0] rd_data
);

localparam CMD_WRITE = 3'b000;
localparam CMD_READ  = 3'b001;
localparam TRANS_NONSEQ = 2'b10;
localparam TRANS_SEQ    = 2'b11;

//The steps
localparam READY       = 3'd0;  //no memory work pending: finish the current transfer, take the next one
localparam FETCH_ASK   = 3'd1;  //a read missed: asking the arbiter for the block
localparam FETCH_WAIT  = 3'd2;  //asked: waiting for the block to come back
localparam WRITING     = 3'd3;  //a write: waiting for the arbiter to take it
localparam WRITE_CATCH = 3'd4;  //a write's data phase: its data (and byte mask) are copied into registers first, so
                                //the arbiter only sees registers (the CPU's own outputs arrive late in the clock:
                                //straight through the arbiter they were too slow for 100 MHz). Costs a write 1 clock
localparam READ_CHECK  = 3'd5;  //a read: is it in the block we hold? Checked one clock after the CPU asked, on our
                                //own copy of its address (2026-11-12): checked on the CPU's address itself, in the
                                //tick it arrives, the 25-bit compare didn't fit after the CPU's late outputs (the one
                                //path that failed timing in every layout-2 build). Costs a read 1 clock

reg [2:0] state;
reg [63:0] write_data;          //the write's 8 bytes, caught in WRITE_CATCH
reg [31:0] write_mask;          //1 = DON'T write that byte

//The transfer being worked on (caught in its address phase)
reg [31:0] cur_addr;
reg cur_write;
reg [2:0] cur_size;

//The last block fetched (for the rest of a read burst)
reg [255:0] block;
reg [24:0] block_number;
reg block_valid;

//Which 32-byte block an address is in
function [24:0] block_of(input [31:0] a);
    block_of = a[29:5];
endfunction

//The bytes a transfer writes, as 32 enable bits for the whole block (1 = write this byte)
function [31:0] byte_enables(input [31:0] a, input [2:0] size);
    reg [15:0] in_piece;
    begin
        in_piece = ((16'd1 << (1 << size)) - 16'd1) << a[2:0];      //size bytes, starting at the address's byte
        byte_enables = {24'd0, in_piece[7:0]} << (a[4:3] * 8);       //moved to its 8-byte piece in the block
    end
endfunction

//===== The AHB side =====
assign hready = (state == READY);
assign hresp = 1'b0;
assign hrdata = block[cur_addr[4:3]*64 +: 64];        //the 8-byte piece the CPU asked for

//A transfer's address phase is taken on a tick where we're ready and the CPU is asking
wire taking = hready && htrans[1];
//(in READ_CHECK: the read, from our registers, is the rest of a burst inside the block we hold)
reg cur_seq;                    //the transfer being worked on was the next of a burst (SEQ)
wire read_hit = cur_seq && block_valid && (block_of(cur_addr) == block_number);

//===== The arbiter side =====
assign req = (state == FETCH_ASK) || (state == WRITING);
assign cmd = (state == WRITING) ? CMD_WRITE : CMD_READ;
assign addr = {1'b0, block_of(cur_addr), 3'b000};
assign wr_data = {4{write_data}};                      //the piece in every slot: the mask picks the right bytes
assign wr_mask = write_mask;
always @(posedge clk) begin
    if (reset) begin
        state <= READY;
        block_valid <= 0;
        cur_addr <= 0;
        cur_write <= 0;
        cur_size <= 0;
        cur_seq <= 0;
    end else begin
        case (state)
            READY: begin
                if (taking) begin
                    cur_addr <= haddr;
                    cur_write <= hwrite;
                    cur_size <= hsize;
                    cur_seq <= (htrans == TRANS_SEQ);
                    state <= hwrite ? WRITE_CATCH : READ_CHECK;   //(only registers decide what comes next)
                end
            end

            READ_CHECK: begin
                if (read_hit)
                    state <= READY;                    //a hit: the data is already in the block
                else
                    state <= FETCH_ASK;
            end

            FETCH_ASK: begin
                if (grant)
                    state <= FETCH_WAIT;
            end

            FETCH_WAIT: begin
                if (rd_valid) begin
                    block <= rd_data;
                    block_number <= block_of(cur_addr);
                    block_valid <= 1;
                    state <= READY;
                end
            end

            WRITE_CATCH: begin
                //the data phase: the CPU's bytes are on hwdata now (and stay while hready = 0)
                write_data <= hwdata;
                write_mask <= ~byte_enables(cur_addr, cur_size);
                state <= WRITING;
            end

            WRITING: begin
                if (grant) begin
                    block_valid <= 0;                   //the block in here may be out of date now
                    state <= READY;
                end
            end
        endcase
    end
end

endmodule
