//memory_benchmark.v
//THE DDR3 BENCHMARK (2026-11-13): times how fast Gowin's DDR3 controller handles each kind of access pattern, on the
//real chip. Gowin's controller is encrypted, and guessing its rules from the GPU's frame times went wrong (the bank
//swap: the model said +25%, the board said 0), so this measures them directly.
//
//It runs 16 tests, one after another, as soon as the controller has calibrated. Each test sends its commands as fast
//as the controller takes them and counts the ticks (clk_100) from the start until every command is taken and every
//read has been answered. ticks / commands = the cost of one burst in that pattern (the best possible is 1).
//
//The address is {rank, bank (3), row (15), column (10)}; a burst (32 bytes) is 8 columns, so a row holds 128 bursts.
//
//  test  pattern                                          commands   what it tells us
//   0    write, a straight line                           4,096      the best case for writes
//   1    read,  a straight line                           4,096      the best case for reads
//   2    write, every burst a new row, one bank           4,096      the cost of a row change (writes)
//   3    read,  every burst a new row, one bank           4,096      the cost of a row change (reads)
//   4    write, banks 0-7 in turn, the same row in each   4,096      does the controller keep each bank's row open?
//   5    read,  banks 0-7 in turn, the same row in each   4,096        (fast = yes; as slow as 2/3 = no)
//   6    write, TWO rows taking turns (A B A B ...)        4,096      does it reorder? (version 2, 2026-11-13: the
//   7    read,  two rows taking turns                     4,096        first version's 6/7, 10/11, 14/15 repeated others)
//   8    write, read, write, read ... (a straight line)   4,096      the cost of switching between reading and writing
//   9    8 writes, then 8 reads, ...                      4,096      how much grouping saves
//  10    read row X, write row Y, taking turns            4,096      two streams mixed (like the display + the GPU)
//  11    write, FOUR rows taking turns                    4,096      reordering across more rows
//  12    read,  ONE AT A TIME (waits for each answer)     1,024      the read latency (ticks / 1,024)
//  13    32 writes, then 32 reads, ...                    4,096      grouping, bigger groups
//  14    write, pairs of bursts, then another row         4,096      runs of 2 (like the GPU's write-out)
//  15    read,  runs of 8 bursts, then another row        4,096      runs of 8 (like the display's reads)
//(version 1's results, the same for every one of these: random = a new row every burst = banks in turn; a long
// straight line = the short one: hardware/memory/bench_results_2026-11-13_table.txt)
//
//Nothing else uses the memory in the benchmark's design, so every tick is the controller's own.

module memory_benchmark (
    input wire clk,                      //the memory controller's clk_out (100 MHz)
    input wire reset,

    //from / to the memory controller (the same door as memory_tester)
    input wire calibrated,
    input wire cmd_ready,
    output wire cmd_en,
    output wire [2:0] cmd,               //000 = write, 001 = read
    output wire [28:0] addr,             //{rank, bank, row, column}
    input wire wr_data_rdy,
    output wire wr_data_en,
    output wire wr_data_end,
    output wire [255:0] wr_data,
    output wire [31:0] wr_data_mask,
    input wire rd_data_valid,
    input wire [255:0] rd_data,

    //the results
    output wire done,                    //1 once all 16 tests have run
    output reg [32*16-1:0] results       //test k's ticks in bits k*32 .. k*32+31
);

localparam CMD_WRITE = 3'b000;
localparam CMD_READ  = 3'b001;
localparam TESTS = 16;

//===== The tests: how many commands, and what command number n is =====

//How many commands test t sends
function [16:0] commands_in(input [3:0] t);
    if (t == 12) commands_in = 17'd1024;
    else         commands_in = 17'd4096;
endfunction

//Is command n of test t a read? (otherwise a write)
function is_read_at(input [3:0] t, input [16:0] n);
    case (t)
        0, 2, 4, 6, 11, 14: is_read_at = 0;
        10:                 is_read_at = !n[0];       //read, write, read, write
        8:                  is_read_at = n[0];        //write, read, write, read
        9:                  is_read_at = n[3];        //8 writes, 8 reads
        13:                 is_read_at = n[5];        //32 writes, 32 reads
        default:            is_read_at = 1;
    endcase
endfunction

//An address from its parts: rank 0, bank, row, and which burst in the row (0-127)
function [28:0] place(input [2:0] bank, input [14:0] row, input [6:0] burst);
    place = {1'b0, bank, row, burst, 3'b000};
endfunction

//Where command n of test t goes (random: from the random number r)
function [28:0] address_at(input [3:0] t, input [16:0] n, input [31:0] r);
    case (t)
        0, 1, 12:         address_at = place(3'd0, {6'd0, n[15:7]}, n[6:0]);   //a straight line: row after row
        2, 3:             address_at = place(3'd0, n[14:0], 7'd0);            //a new row every time, bank 0
        4, 5:             address_at = place(n[2:0], 15'd0, n[9:3]);         //banks in turn, row 0 in each
        6, 7, 10:         address_at = place(3'd0, {n[0], 6'd0, n[15:8]}, n[7:1]);   //2 rows in turn (A: rows 0-15,
                                                                              // B: 16,384 up), each a straight line
        11:               address_at = place(3'd0, {n[1:0], 6'd0, n[15:9]}, n[8:2]); //4 rows in turn
        14:               address_at = place(3'd0, n[15:1], {6'd0, n[0]});    //2 bursts, then another row
        15:               address_at = place(3'd0, {2'd0, n[15:3]}, {4'd0, n[2:0]}); //8 bursts, then another row
        8:                address_at = place(3'd0, {7'd0, n[15:8]}, n[7:1]);  //the write and the read: the same burst
        9:                address_at = place(3'd0, {7'd0, n[15:8]}, {n[7:4], n[2:0]});
        13:               address_at = place(3'd0, {7'd0, n[15:8]}, {n[7:6], n[4:0]});
        default:          address_at = place(r[27:25], r[24:10], r[9:3]);    //(random: no test of version 2 uses it)
    endcase
endfunction

//What a written burst holds: its address and the command number (any data would do; this is easy to recognise)
function [255:0] data_for(input [28:0] a, input [16:0] n);
    data_for = {4{3'b000, a, 15'd0, n}};   //4 x 64 bits = 256
endfunction

//===== Where the benchmark is =====
localparam WAIT_CALIB = 2'd0;   //wait for the controller to calibrate
localparam GAP        = 2'd1;   //a short pause between tests (the controller finishes anything left over)
localparam RUN        = 2'd2;   //sending a test's commands and counting ticks
localparam FINISHED   = 2'd3;   //all 16 done: the results are ready

reg [1:0] state;
reg [3:0] test;                 //which test
reg [16:0] sent;                //commands taken by the controller so far in this test
reg [16:0] reads_sent;          //of those, reads
reg [16:0] answers;             //read answers received so far in this test
reg [31:0] ticks;               //ticks since the test started
reg [15:0] gap_ticks;           //the pause's count
reg [31:0] random;              //a random number (a 32-bit LFSR; version 1's random tests; unused now)

//The command this tick (if the controller takes it)
wire [16:0] n_cmds   = commands_in(test);
wire this_is_read    = is_read_at(test, sent);
wire [28:0] this_addr = address_at(test, sent, random);
wire one_at_a_time_ok = (test != 12) || (answers == reads_sent);   //test 12: only when the last read is answered
wire want_send = (state == RUN) && (sent < n_cmds) && one_at_a_time_ok;
wire send = want_send && cmd_ready && (this_is_read || wr_data_rdy);   //a write needs both: command and data

assign cmd_en       = send;
assign cmd          = this_is_read ? CMD_READ : CMD_WRITE;
assign addr         = this_addr;
assign wr_data_en   = send && !this_is_read;
assign wr_data_end  = send && !this_is_read;
assign wr_data      = data_for(this_addr, sent);
assign wr_data_mask = 32'd0;
assign done         = (state == FINISHED);

//Every command taken and every read answered (counting the answer arriving this tick)
wire [16:0] answers_now = answers + (rd_data_valid ? 17'd1 : 17'd0);
wire test_over = (sent == n_cmds) && (answers_now == reads_sent);

integer k;
always @(posedge clk) begin
    if (reset) begin
        state <= WAIT_CALIB;
        test <= 0;
        sent <= 0;
        reads_sent <= 0;
        answers <= 0;
        ticks <= 0;
        gap_ticks <= 0;
        random <= 32'hACE1_2468;
        results <= 0;
    end else begin
        case (state)
            WAIT_CALIB: if (calibrated) state <= GAP;

            GAP: begin
                //a pause of 1,000 ticks, then the next test starts from zero
                gap_ticks <= gap_ticks + 1;
                if (gap_ticks == 999) begin
                    gap_ticks <= 0;
                    sent <= 0;
                    reads_sent <= 0;
                    answers <= 0;
                    ticks <= 0;
                    state <= RUN;
                end
            end

            RUN: begin
                ticks <= ticks + 1;
                if (send) begin
                    sent <= sent + 1;
                    if (this_is_read) reads_sent <= reads_sent + 1;
                    random <= {random[30:0], random[31] ^ random[21] ^ random[1] ^ random[0]};
                end
                if (rd_data_valid) answers <= answers + 1;
                if (test_over) begin
                    //the test's result: its ticks, including this one (written with a fixed place per test)
                    for (k = 0; k < TESTS; k = k + 1)
                        if (k == test) results[k*32 +: 32] <= ticks + 1;
                    if (test == TESTS - 1) state <= FINISHED;
                    else begin
                        test <= test + 1;
                        state <= GAP;
                    end
                end
            end

            FINISHED: ;
        endcase
    end
end

endmodule
