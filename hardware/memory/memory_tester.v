//memory_tester.v
//The memory self-test: writes a pattern into DDR3 through Gowin's memory controller, reads it all back and checks it.
//Every 4-byte word gets its own word number as its value, so every word in the tested area is different:
//a wrong address, a stuck wire or a lost write all show up as a wrong value.
//Runs once, as soon as the memory controller has finished calibrating.

module memory_tester #(
    parameter BLOCKS = 32768             //how many 32-byte blocks to test (32,768 x 32 bytes = 1 MB)
) (
    input wire clk,                      //the memory controller's clk_out (100 MHz)
    input wire reset,

    //from / to the memory controller
    input wire calibrated,               //init_calib_complete: 1 = the memory controller is ready
    input wire cmd_ready,                //1 = it can take a command this tick
    output wire cmd_en,                  //1 = we give it a command this tick
    output wire [2:0] cmd,               //000 = write, 001 = read
    output wire [28:0] addr,             //{rank, bank, row, column}
    input wire wr_data_rdy,              //1 = it can take write data this tick
    output wire wr_data_en,              //1 = we give it write data this tick
    output wire wr_data_end,             //1 = that's the last piece (always: one 256-bit word is a whole burst)
    output wire [255:0] wr_data,         //the 32 bytes to write
    output wire [31:0] wr_data_mask,     //1 = DON'T write that byte
    input wire rd_data_valid,            //1 for one tick: rd_data holds the next answer
    input wire [255:0] rd_data,          //the 32 bytes read

    //the result
    output wire done,                    //1 once the test has finished
    output reg [31:0] errors             //how many blocks came back wrong (0 = passed)
);

//The memory controller's two commands
localparam CMD_WRITE = 3'b000;
localparam CMD_READ  = 3'b001;

//The steps of the test
localparam WAIT_CALIB = 2'd0;   //wait for the memory controller to finish calibrating
localparam WRITING    = 2'd1;   //write the pattern into every block
localparam READING    = 2'd2;   //read every block back and check it
localparam FINISHED   = 2'd3;   //done: the result is in errors

//Where a block lives: rank 0, then bank / row / column. A block is a burst = 8 columns, so its number goes above 3 zero bits
function [28:0] address_of(input [25:0] block);
    address_of = {1'b0, block[24:0], 3'b000};
endfunction

//What a block should hold: its 8 words, each one its own word number (block x 8 + 0 ... block x 8 + 7)
function [255:0] pattern_for(input [25:0] block);
    integer k;
    for (k = 0; k < 8; k = k + 1)
        pattern_for[k*32 +: 32] = {block, 3'b000} + k;
endfunction

//Where the test is
reg [1:0] state;
reg [25:0] writes_sent;    //blocks written so far
reg [25:0] reads_sent;     //read commands sent so far
reg [25:0] answers_seen;   //read answers checked so far

//Talking to the memory controller: something goes out only on a tick where it's ready for it
wire send_write = (state == WRITING) && cmd_ready && wr_data_rdy;          //a write: command + data together
wire send_read  = (state == READING) && (reads_sent < BLOCKS) && cmd_ready; //a read: just the command

assign cmd_en       = send_write || send_read;
assign cmd          = (state == WRITING) ? CMD_WRITE : CMD_READ;
assign addr         = (state == WRITING) ? address_of(writes_sent) : address_of(reads_sent);
assign wr_data_en   = send_write;
assign wr_data_end  = send_write;
assign wr_data      = pattern_for(writes_sent);
assign wr_data_mask = 32'd0;              //write all 32 bytes
assign done         = (state == FINISHED);

//The steps: move along, count what went out, and check every answer that comes back
always @(posedge clk) begin
    if (reset) begin
        state <= WAIT_CALIB;
        writes_sent <= 0;
        reads_sent <= 0;
        answers_seen <= 0;
        errors <= 0;
    end else begin
        case (state)
            WAIT_CALIB: begin
                if (calibrated)
                    state <= WRITING;
            end

            WRITING: begin
                if (send_write) begin
                    writes_sent <= writes_sent + 1;
                    if (writes_sent == BLOCKS - 1)
                        state <= READING;
                end
            end

            READING: begin
                if (send_read)
                    reads_sent <= reads_sent + 1;

                if (rd_data_valid) begin
                    if (rd_data != pattern_for(answers_seen))
                        errors <= errors + 1;
                    answers_seen <= answers_seen + 1;
                    if (answers_seen == BLOCKS - 1)
                        state <= FINISHED;
                end
            end

            FINISHED: begin
                //stay here: done = 1, and errors holds the result
            end
        endcase
    end
end

endmodule
