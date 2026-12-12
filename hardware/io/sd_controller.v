// sd_controller.v
// A micro SD card in SD mode. Two of these in the console (2026-12-05):
//   controller A (slot 4): the dock's own slot, 1 data wire (CLK V15, CMD Y16, DAT0 AA15). FOUR_BIT = 0
//   controller B (slot 13): the 4-bit breakout on PMOD 0 (CLK, CMD, DAT0 - DAT3). FOUR_BIT = 1: after the card is
//   switched to 4-bit (ACMD6), software sets BUS bit 0 and each SD clock moves 4 bits (4 times the speed)
// The hardware does the exact, fast part: send one command, receive its answer, move one 512-byte block, check
// every CRC. Software does the rest: the start-up sequence (once per card) and "read block N" / "write block N".
//
// The CPU reaches it at 0xE804_0000 (device slot 4, through hardware/cpu/device_hub.v):
//
//   offset           name       what
//   0x0000           COMMAND    write: starts a command. bits 5-0 = command number,
//                                      bits 7-6 = its answer: 0 none, 1 short (48 bits), 2 long (136 bits),
//                                      bits 9-8 = data: 0 none, 1 read a block, 2 write a block,
//                                                 3 read MANY blocks (with CMD18; see MORE below)
//   0x0004           ARGUMENT   read/write: the command's 32-bit value (e.g. the block number). Write it first
//   0x0008           STATUS     read: bit 0 = busy (wait until 0)
//                                     bit 1 = no answer (timeout)       bit 2 = answer's CRC wrong
//                                     bit 3 = no data (timeout)         bit 4 = data's CRC wrong
//                                     bit 5 = the card refused a written block
//                                     bit 6 = the DAT0 wire now (0 = the card is busy)
//                                     bits 10-8 = the card's answer to a written block (2 = accepted)
//                                     bit 11 = a block is ready (reading many blocks: see MORE)
//                                              (bit 4 then tells about THIS block; MORE = 1 clears it)
//                                     bit 12 = which bank holds the ready block (0: 0x1000, 1: 0x1200)
//                                              (always 0 unless BUS bit 1 = 1)
//                                     bit 13 = the other bank holds a ready block too (both full)
//                               bits 1-5 are cleared when the next command starts
//   0x000C           CLOCK      read/write: bit 0 = 0 slow (400 kHz, for the start-up), 1 fast (20 MHz)
//   0x0010 - 0x001C  RESPONSE   read: the card's answer. Short: 0x10 = its 32-bit value.
//                                     Long: 0x10 = bits 31-0, 0x14 = 63-32, 0x18 = 95-64, 0x1C = 127-96
//   0x0020           BUS        read/write: bit 0 = 1: blocks move on all 4 data wires (only with FOUR_BIT = 1;
//                               set it after ACMD6 has switched the card). 0 after reset: 1 wire
//                               bit 1 = 1: DOUBLE BUFFER for many-block reads (2026-12-11; see below). 0 after
//                               reset: one bank, exactly as before
//   0x0024           MORE       write (reading many blocks, while STATUS bit 11 = 1): 1 = I took the block, receive
//                               the next one; 2 = no more (then send CMD12, a normal command, to stop the card)
//   0x0028           IRQ_ENABLE read/write (2026-12-11): bit 0 = interrupt when a command finishes (busy falls)
//                                                         bit 1 = interrupt when a block arrives (many-block reads)
//                               0 after reset: no interrupt
//   0x002C           IRQ_STATUS read: bit 0 / bit 1 = that event happened since it was last cleared
//                               write: 1s clear those bits (an event on the same clock wins over the clear)
//   0x1000 - 0x11FF  BLOCK      read/write: the 512-byte block (bank 0). Byte 0 is the low byte of the word at
//                               0x1000 (so lw / lbu see the card's bytes in order). Don't touch it while busy
//   0x1200 - 0x13FF  BLOCK 1    read/write: bank 1, used only by double-buffered many-block reads
//
// THE INTERRUPT LINE (2026-12-11): interrupt = (IRQ_STATUS AND IRQ_ENABLE) != 0, kept in a flip-flop: a level that
// stays up until software clears the status bit (or turns the enable off). console_top.v carries it to the CPU.
// "A block arrives" fires once for EVERY block that lands in a bank (with one bank this is exactly "bit 11 rises").
// With two banks bit 11 can stay 1 from one block to the next, so a handler should clear IRQ_STATUS bit 1 first,
// then take blocks while STATUS bit 11 = 1.
//
// DOUBLE BUFFER (2026-12-11, BUS bit 1 = 1, many-block reads only): the card's blocks go into bank 0, bank 1, bank 0,
// ... in turn. While software (or the DMA) reads the ready bank, the next block comes into the other one. STATUS
// bit 12 says which bank to read (the oldest one not taken yet). MORE = 1 hands that bank back. The SD clock stops
// only when BOTH banks are full. With BUS bit 1 = 0 every many-block read uses bank 0 alone and stops after each
// block (today's kernel reads 0x1000 every time). Single-block reads and writes always use bank 0.
//
// Timing on the wires: the controller changes CMD / DAT0 just after SD CLK falls; the card reads them when CLK
// rises. The card answers just after a fall; the controller reads that at the next fall (most of a period later).
//
// MANY BLOCKS WITH ONE COMMAND (2026-12-05): with data kind 3 and CMD18 the card sends block after block. After each
// block the controller STOPS THE SD CLOCK (the card then waits: it only moves on clock edges), sets STATUS bit 11,
// and stays busy. Software takes the 512 bytes and writes MORE = 1 (the clock runs again, the next block comes in)
// or MORE = 2 (done: the clock runs again, the controller is idle; software sends CMD12 to stop the card).
// Why: one command per block costs the card's start-up delay every time (measured 2026-12-05: 283 us a block where
// the data itself takes ~60 us).
//
// 4 wires: each SD clock carries 4 bits, DAT3 the highest: a byte is 2 clocks (its top 4 bits first), a block is
// 1024 clocks instead of 4096. Each wire has its OWN 16-bit CRC (of the bits on that wire), sent at the end on that
// wire. A written block's answer (the token) and the card's busy signal stay on DAT0 only.

module sd_controller #(
    // SD CLK half periods, in clocks of the 80 MHz device clock
    // slow: 80 MHz / (2 x 100) = 400 kHz    fast: 80 MHz / (2 x 2) = 20 MHz
    parameter SLOW_HALF = 8'd100,
    parameter FAST_HALF = 8'd2,
    // how many SD clocks to wait for an answer / for data (or for the card to finish writing)
    parameter ANSWER_WAIT = 16'd256,
    parameter DATA_WAIT = 24'd8000000,
    // 1 = DAT1 - DAT3 are wired (the 4-bit breakout): the BUS register can switch blocks to 4 wires
    parameter FOUR_BIT = 0
) (
    input wire clk,
    input wire reset,

    //===== The register port (from the device hub, slot 4) =====
    input wire write,
    input wire read,
    input wire [15:0] offset,
    input wire [31:0] wdata,
    output wire [31:0] rdata,

    //===== The card's wires (the in/out switching for CMD and DAT0 is in console_top) =====
    output reg sd_clk,
    output reg cmd_out,
    output reg cmd_drive,
    input wire cmd_in,
    output reg dat0_out,
    output reg dat0_drive,
    input wire dat0_in,
    // DAT1 - DAT3 (bit 0 = DAT1). One drive switch for all three. Unused with FOUR_BIT = 0 (tie the input high)
    output reg [2:0] dat_hi_out,
    output reg dat_hi_drive,
    input wire [2:0] dat_hi_in,

    //===== To the CPU's interrupt controller: 1 = an enabled event happened and is not cleared yet =====
    output reg interrupt,
    output wire busy
);

//==================================================================================================================
//  Registers
//==================================================================================================================
localparam COMMAND = 16'h0000, ARGUMENT = 16'h0004, STATUS = 16'h0008, CLOCK = 16'h000C,
           RESPONSE0 = 16'h0010, RESPONSE1 = 16'h0014, RESPONSE2 = 16'h0018, RESPONSE3 = 16'h001C,
           BUS = 16'h0020, MORE = 16'h0024, IRQ_ENABLE = 16'h0028, IRQ_STATUS = 16'h002C;

reg [31:0] argument;
reg fast;
// 1 = blocks on 4 wires (BUS bit 0; always 0 when FOUR_BIT = 0)
reg wide;
// 1 = many-block reads use both banks (BUS bit 1)
reg double_on;
// the interrupt: which events may raise the line, which happened
reg [1:0] irq_enable;
reg [1:0] irq_status;
reg [5:0] command_number;
reg [1:0] answer_kind;
reg [1:0] data_kind;
// a command was written and hasn't started yet
reg start_waiting;

// the error flags
reg no_answer, answer_crc_bad, no_data, data_crc_bad, write_refused;
// reading many blocks: which bank holds a block not taken yet, its CRC result, where the next block goes, which
// bank software reads next. Separate registers, not lists
reg bank_full0, bank_full1;
reg bank_bad0, bank_bad1;
reg fill_bank;
reg take_bank;
// this command is a many-block read with both banks
reg double_run;
// the SD clock is stopped until MORE is written (one bank: after each block; two banks: when both are full)
reg clock_stopped;
reg [2:0] write_token;

// the card's answer, shifted in bit by bit (a long answer fills all 136 bits)
reg [135:0] answer;
reg answer_long;

// the wires coming in, through 2 flip-flops each
reg cmd_s1, cmd_s2, dat0_s1, dat0_s2;
reg [2:0] dat_hi_s1, dat_hi_s2;
always @(posedge clk) begin
    cmd_s1 <= cmd_in;
    cmd_s2 <= cmd_s1;
    dat0_s1 <= dat0_in;
    dat0_s2 <= dat0_s1;
    dat_hi_s1 <= dat_hi_in;
    dat_hi_s2 <= dat_hi_s1;
end
// the 4 data wires as one number: DAT3 DAT2 DAT1 DAT0 (DAT3 carries the highest bit)
wire [3:0] nibble_in = {dat_hi_s2, dat0_s2};
// a block's length in SD clocks: 4096 data bits on 1 wire, or 1024 clocks of 4 bits; then 16 CRC clocks
wire [12:0] data_clocks = wide ? 13'd1024 : 13'd4096;
wire [12:0] crc_end = data_clocks + 13'd16;

//==================================================================================================================
//  The SD clock: flips every SLOW_HALF or FAST_HALF clocks; "falls" is 1 for one clock after each fall
//==================================================================================================================
reg [7:0] half_count;
reg falls;
wire [7:0] half_length = fast ? FAST_HALF : SLOW_HALF;

always @(posedge clk) begin
    if (reset) begin
        half_count <= 8'd0;
        sd_clk <= 1'b0;
        falls <= 1'b0;
    end else if (clock_stopped) begin
        // (many blocks) between two blocks: SD CLK stays low, nothing "falls". The stop begins on the clock after a
        // fall, so the half period just started is kept and goes on from where it was
        falls <= 1'b0;
    end else if (half_count >= half_length - 8'd1) begin
        half_count <= 8'd0;
        sd_clk <= !sd_clk;
        falls <= sd_clk;
    end else begin
        half_count <= half_count + 8'd1;
        falls <= 1'b0;
    end
end

//==================================================================================================================
//  CRC helpers: one bit in, the CRC so far out
//==================================================================================================================
// CRC7 (commands and answers): x^7 + x^3 + 1
function [6:0] crc7_add(input [6:0] crc, input bit_in);
    reg feedback;
begin
    feedback = bit_in ^ crc[6];
    crc7_add = {crc[5:0], 1'b0} ^ (feedback ? 7'h09 : 7'h00);
end
endfunction

// CRC16 (data blocks): x^16 + x^12 + x^5 + 1
function [15:0] crc16_add(input [15:0] crc, input bit_in);
    reg feedback;
begin
    feedback = bit_in ^ crc[15];
    crc16_add = {crc[14:0], 1'b0} ^ (feedback ? 16'h1021 : 16'h0000);
end
endfunction

// the card sends byte 0 first; the CPU wants byte 0 in the low 8 bits of the word
function [31:0] swap_bytes(input [31:0] w);
    swap_bytes = {w[7:0], w[15:8], w[23:16], w[31:24]};
endfunction

//==================================================================================================================
//  The block buffer (one block RAM, 256 words = two banks of 128): one write port, one read port
//  word address = bank (top bit), then the word in the block
//==================================================================================================================
reg [31:0] block [0:255];

// the CPU's side: 0x1000 - 0x13FF (offset bit 9 = the bank)
wire cpu_block = (offset[15:10] == 6'b0001_00);
wire [7:0] cpu_word = offset[9:2];

// the receiver writes finished words; the sender reads them (set further down)
reg receiver_writes;
reg [7:0] receiver_word;
reg [31:0] receiver_value;
wire sending;
wire [7:0] sender_word;

always @(posedge clk) begin
    if (receiver_writes)
        block[receiver_word] <= receiver_value;
    else if (write && cpu_block)
        block[cpu_word] <= wdata;
end

// the read port: the sender while it sends, the CPU otherwise
reg [31:0] block_out;
always @(posedge clk) begin
    block_out <= block[sending ? sender_word : cpu_word];
end

//==================================================================================================================
//  Register writes and reads
//==================================================================================================================
reg [31:0] register_out;
reg reading_block;
assign rdata = reading_block ? block_out : register_out;

always @(posedge clk) begin
    if (reset) begin
        argument <= 32'd0;
        fast <= 1'b0;
        wide <= 1'b0;
        double_on <= 1'b0;
        irq_enable <= 2'd0;
    end else if (write) begin
        if (offset == ARGUMENT) argument <= wdata;
        if (offset == CLOCK) fast <= wdata[0];
        if (offset == BUS) wide <= wdata[0] && (FOUR_BIT != 0);
        if (offset == BUS) double_on <= wdata[1];
        if (offset == IRQ_ENABLE) irq_enable <= wdata[1:0];
    end
end

// what STATUS shows about many-block reads (set further down)
wire block_ready_now;
wire both_full;
wire crc_bad_now;

always @(posedge clk) begin
    if (read) begin
        reading_block <= cpu_block;
        case (offset)
            ARGUMENT:   register_out <= argument;
            STATUS:     register_out <= {18'd0, both_full, take_bank, block_ready_now, write_token, 1'b0, dat0_s2,
                                         write_refused, crc_bad_now, no_data, answer_crc_bad, no_answer, busy};
            CLOCK:      register_out <= {31'd0, fast};
            RESPONSE0:  register_out <= answer_long ? answer[31:0] : answer[39:8];
            RESPONSE1:  register_out <= answer[63:32];
            RESPONSE2:  register_out <= answer[95:64];
            RESPONSE3:  register_out <= answer[127:96];
            BUS:        register_out <= {30'd0, double_on, wide};
            IRQ_ENABLE: register_out <= {30'd0, irq_enable};
            IRQ_STATUS: register_out <= {30'd0, irq_status};
            default:    register_out <= 32'd0;
        endcase
    end
end

//==================================================================================================================
//  The data receiver (a block read): runs beside the command part, on DAT0
//==================================================================================================================
localparam R_IDLE = 2'd0, R_WAIT = 2'd1, R_RECEIVE = 2'd2;
reg [1:0] r_state;
reg [12:0] r_count;
reg [23:0] r_timer;
reg [31:0] r_shift;
reg [15:0] r_crc, r_crc_got;
// (4 wires) DAT1 - DAT3's own CRCs: worked out / received. Separate registers, not a list (a list of registers can be
// merged into a register RAM by Gowin's synthesis)
reg [15:0] r_crc1, r_crc2, r_crc3, r_crc_got1, r_crc_got2, r_crc_got3;
// set by the command part when a read command starts / is given up
reg r_arm, r_cancel;

always @(posedge clk) begin
    receiver_writes <= 1'b0;
    if (reset) begin
        r_state <= R_IDLE;
    end else if (r_cancel) begin
        r_state <= R_IDLE;
    end else if (r_arm) begin
        r_state <= R_WAIT;
        r_timer <= 24'd0;
    end else if (falls) begin
        case (r_state)
            R_WAIT: begin
                // the start bit is a 0
                if (dat0_s2 == 1'b0) begin
                    r_state <= R_RECEIVE;
                    r_count <= 13'd0;
                    r_crc <= 16'd0;
                    r_crc1 <= 16'd0;
                    r_crc2 <= 16'd0;
                    r_crc3 <= 16'd0;
                end else if (r_timer == DATA_WAIT) begin
                    r_state <= R_IDLE;
                end else begin
                    r_timer <= r_timer + 24'd1;
                end
            end

            R_RECEIVE: begin
                if (r_count < data_clocks && wide) begin
                    // 4 data bits: into the word and each wire's CRC; every 8th clock finishes a word
                    r_shift <= {r_shift[27:0], nibble_in};
                    r_crc <= crc16_add(r_crc, nibble_in[0]);
                    r_crc1 <= crc16_add(r_crc1, nibble_in[1]);
                    r_crc2 <= crc16_add(r_crc2, nibble_in[2]);
                    r_crc3 <= crc16_add(r_crc3, nibble_in[3]);
                    if (r_count[2:0] == 3'd7) begin
                        receiver_writes <= 1'b1;
                        receiver_word <= {fill_bank, r_count[9:3]};
                        receiver_value <= swap_bytes({r_shift[27:0], nibble_in});
                    end
                end else if (r_count < data_clocks) begin
                    // a data bit: into the word and the CRC; every 32nd finishes a word
                    r_shift <= {r_shift[30:0], dat0_s2};
                    r_crc <= crc16_add(r_crc, dat0_s2);
                    if (r_count[4:0] == 5'd31) begin
                        receiver_writes <= 1'b1;
                        receiver_word <= {fill_bank, r_count[11:5]};
                        receiver_value <= swap_bytes({r_shift[30:0], dat0_s2});
                    end
                end else if (r_count < crc_end) begin
                    // the card's 16 CRC bits (on every wire in use)
                    r_crc_got <= {r_crc_got[14:0], dat0_s2};
                    r_crc_got1 <= {r_crc_got1[14:0], nibble_in[1]};
                    r_crc_got2 <= {r_crc_got2[14:0], nibble_in[2]};
                    r_crc_got3 <= {r_crc_got3[14:0], nibble_in[3]};
                end else begin
                    // the end bit: done
                    r_state <= R_IDLE;
                end
                r_count <= r_count + 13'd1;
            end

            default: ;
        endcase
    end
end

// the receiver's results, seen by the command part when it finishes
wire r_timed_out = (r_state == R_WAIT) && falls && (dat0_s2 == 1'b1) && (r_timer == DATA_WAIT);
wire r_finished = (r_state == R_RECEIVE) && falls && (r_count == crc_end);
wire r_crc_wrong = (r_crc_got != r_crc) ||
                   (wide && (r_crc_got1 != r_crc1 || r_crc_got2 != r_crc2 || r_crc_got3 != r_crc3));

//==================================================================================================================
//  The command part: send a command, receive the answer, then (a write) send the block
//==================================================================================================================
localparam IDLE = 4'd0, SEND = 4'd1, ANSWER_WAIT_STATE = 4'd2, ANSWER_IN = 4'd3, READ_WAIT = 4'd4,
           WRITE_GAP = 4'd5, WRITE_SEND = 4'd6, TOKEN_WAIT = 4'd7, TOKEN_IN = 4'd8, CARD_BUSY = 4'd9,
           MANY_HOLD = 4'd10;
reg [3:0] state;
reg [12:0] count;
reg [23:0] timer;
reg [47:0] command_bits;
reg [6:0] crc7;
reg [15:0] crc16;
// (4 wires) DAT1 - DAT3's own CRCs while sending
reg [15:0] crc16_1, crc16_2, crc16_3;
reg [31:0] send_shift;
// the word to send next, bytes in the card's order
wire [31:0] block_swapped = swap_bytes(block_out);

assign busy = (state != IDLE) || start_waiting;
assign sending = (state == WRITE_GAP) || (state == WRITE_SEND);
// (writes always send bank 0)
assign sender_word = {1'b0, wide ? count[9:3] : count[11:5]};

//==================================================================================================================
//  Many blocks: the two banks (with BUS bit 1 = 0 only bank 0 is used and the clock stops after every block)
//==================================================================================================================
assign block_ready_now = bank_full0 || bank_full1;
assign both_full = bank_full0 && bank_full1;
// STATUS bit 4: two banks: the CRC result of the block software reads now; one bank: as always
wire take_bank_bad = take_bank ? (bank_full1 && bank_bad1) : (bank_full0 && bank_bad0);
assign crc_bad_now = double_run ? take_bank_bad : data_crc_bad;

// MORE is heard while the controller holds a block (one bank), or any time during the read (two banks)
wire in_many = (state == MANY_HOLD) || (double_run && state == READ_WAIT);
wire more_write = write && (offset == MORE) && in_many;
// MORE = 1: the ready block is taken; MORE = 2: the read is over
wire took_block = more_write && (wdata[1:0] == 2'd1) && block_ready_now;
wire many_done = more_write && (wdata[1:0] == 2'd2);
// a block's end bit has just arrived
wire block_lands = r_finished && (data_kind == 2'd3) && (state == READ_WAIT);
// two banks: the bank after this one is free (or is handed back on this same clock)
wire other_bank_full = fill_bank ? bank_full0 : bank_full1;
wire other_bank_taken = took_block && (take_bank != fill_bank);
wire next_bank_free = double_run && (!other_bank_full || other_bank_taken);

// the answer's length in bits, and which of its bits the CRC covers
wire [7:0] answer_length = answer_long ? 8'd136 : 8'd48;
wire crc_covers = answer_long ? (count >= 13'd8 && count < 13'd128) : (count < 13'd40);

always @(posedge clk) begin
    r_arm <= 1'b0;
    r_cancel <= 1'b0;

    if (reset) begin
        state <= IDLE;
        start_waiting <= 1'b0;
        cmd_drive <= 1'b0;
        cmd_out <= 1'b1;
        dat0_drive <= 1'b0;
        dat0_out <= 1'b1;
        dat_hi_drive <= 1'b0;
        dat_hi_out <= 3'b111;
        no_answer <= 1'b0;
        answer_crc_bad <= 1'b0;
        no_data <= 1'b0;
        data_crc_bad <= 1'b0;
        write_refused <= 1'b0;
        write_token <= 3'd0;
        answer_long <= 1'b0;
        answer <= 136'd0;
        clock_stopped <= 1'b0;
        bank_full0 <= 1'b0;
        bank_full1 <= 1'b0;
        bank_bad0 <= 1'b0;
        bank_bad1 <= 1'b0;
        fill_bank <= 1'b0;
        take_bank <= 1'b0;
        double_run <= 1'b0;
    end else begin
        // ----- the CPU starts a command (it waits for the next fall) -----
        if (write && offset == COMMAND && !busy) begin
            start_waiting <= 1'b1;
            command_number <= wdata[5:0];
            answer_kind <= wdata[7:6];
            data_kind <= wdata[9:8];
        end

        // the read receiver's results
        if (r_timed_out) no_data <= 1'b1;
        // (two banks: each bank keeps its own block's CRC result instead, below)
        if (r_finished && r_crc_wrong && !double_run) data_crc_bad <= 1'b1;

        if (falls) begin
            case (state)
                IDLE: begin
                    if (start_waiting) begin
                        start_waiting <= 1'b0;
                        // a fresh start: clear the errors
                        no_answer <= 1'b0;
                        answer_crc_bad <= 1'b0;
                        no_data <= 1'b0;
                        data_crc_bad <= 1'b0;
                        write_refused <= 1'b0;
                        // start bit 0, "from the controller" 1, the number, the argument (CRC + end bit added later)
                        command_bits <= {1'b0, 1'b1, command_number, argument, 8'hFF};
                        crc7 <= 7'd0;
                        count <= 13'd0;
                        answer_long <= (answer_kind == 2'd2);
                        // many blocks: both banks empty, the first block goes into bank 0
                        bank_full0 <= 1'b0;
                        bank_full1 <= 1'b0;
                        bank_bad0 <= 1'b0;
                        bank_bad1 <= 1'b0;
                        fill_bank <= 1'b0;
                        take_bank <= 1'b0;
                        double_run <= double_on && (data_kind == 2'd3);
                        if (data_kind == 2'd1 || data_kind == 2'd3) r_arm <= 1'b1;
                        state <= SEND;
                    end
                end

                // ----- 48 bits out on CMD -----
                SEND: begin
                    if (count < 13'd40) begin
                        cmd_drive <= 1'b1;
                        cmd_out <= command_bits[47];
                        crc7 <= crc7_add(crc7, command_bits[47]);
                        command_bits <= command_bits << 1;
                    end else if (count < 13'd47) begin
                        cmd_out <= crc7[6];
                        crc7 <= crc7 << 1;
                    end else if (count == 13'd47) begin
                        // the end bit
                        cmd_out <= 1'b1;
                    end else begin
                        // all sent: let go of CMD so the card can answer
                        cmd_drive <= 1'b0;
                        timer <= 24'd0;
                        state <= (answer_kind == 2'd0) ? IDLE : ANSWER_WAIT_STATE;
                    end
                    count <= count + 13'd1;
                end

                // ----- wait for the answer's start bit -----
                ANSWER_WAIT_STATE: begin
                    if (cmd_s2 == 1'b0) begin
                        answer <= 136'd0;
                        // the start bit counts in the short answer's CRC
                        crc7 <= crc7_add(7'd0, 1'b0);
                        count <= 13'd1;
                        state <= ANSWER_IN;
                    end else if (timer == ANSWER_WAIT) begin
                        no_answer <= 1'b1;
                        r_cancel <= 1'b1;
                        state <= IDLE;
                    end else begin
                        timer <= timer + 24'd1;
                    end
                end

                // ----- the rest of the answer -----
                ANSWER_IN: begin
                    answer <= {answer[134:0], cmd_s2};
                    if (crc_covers) crc7 <= crc7_add(crc7, cmd_s2);
                    count <= count + 13'd1;
                    if (count == answer_length - 8'd1) begin
                        // the last bit (the end bit): the 7 before it are the card's CRC
                        if (answer[6:0] != crc7) answer_crc_bad <= 1'b1;
                        if (data_kind == 2'd2) begin
                            count <= 13'd0;
                            state <= WRITE_GAP;
                        end else if (data_kind == 2'd1 || data_kind == 2'd3) begin
                            state <= READ_WAIT;
                        end else begin
                            state <= IDLE;
                        end
                    end
                end

                // ----- a read: wait for the receiver -----
                READ_WAIT: begin
                    if (r_state == R_IDLE && !r_arm) state <= IDLE;
                end

                // ----- a write: 2 high bits, then the start bit -----
                WRITE_GAP: begin
                    dat0_drive <= 1'b1;
                    dat0_out <= (count == 13'd2) ? 1'b0 : 1'b1;
                    // (4 wires: the same gap and start bit on DAT1 - DAT3)
                    dat_hi_drive <= wide;
                    dat_hi_out <= (count == 13'd2) ? 3'b000 : 3'b111;
                    count <= count + 13'd1;
                    if (count == 13'd2) begin
                        count <= 13'd0;
                        crc16 <= 16'd0;
                        crc16_1 <= 16'd0;
                        crc16_2 <= 16'd0;
                        crc16_3 <= 16'd0;
                        state <= WRITE_SEND;
                    end
                end

                // ----- 4096 data bits, 16 CRC bits, the end bit -----
                WRITE_SEND: begin
                    if (count < data_clocks && wide) begin
                        // 4 bits a clock: a new word every 8 clocks, its byte 0 first, top 4 bits first
                        if (count[2:0] == 3'd0) begin
                            {dat_hi_out, dat0_out} <= block_swapped[31:28];
                            crc16 <= crc16_add(crc16, block_swapped[28]);
                            crc16_1 <= crc16_add(crc16_1, block_swapped[29]);
                            crc16_2 <= crc16_add(crc16_2, block_swapped[30]);
                            crc16_3 <= crc16_add(crc16_3, block_swapped[31]);
                            send_shift <= block_swapped << 4;
                        end else begin
                            {dat_hi_out, dat0_out} <= send_shift[31:28];
                            crc16 <= crc16_add(crc16, send_shift[28]);
                            crc16_1 <= crc16_add(crc16_1, send_shift[29]);
                            crc16_2 <= crc16_add(crc16_2, send_shift[30]);
                            crc16_3 <= crc16_add(crc16_3, send_shift[31]);
                            send_shift <= send_shift << 4;
                        end
                    end else if (count < data_clocks) begin
                        if (count[4:0] == 5'd0) begin
                            // a new word: its byte 0 goes first, top bit first
                            dat0_out <= block_swapped[31];
                            crc16 <= crc16_add(crc16, block_swapped[31]);
                            send_shift <= block_swapped << 1;
                        end else begin
                            dat0_out <= send_shift[31];
                            crc16 <= crc16_add(crc16, send_shift[31]);
                            send_shift <= send_shift << 1;
                        end
                    end else if (count < crc_end) begin
                        // each wire's own CRC on that wire
                        dat0_out <= crc16[15];
                        crc16 <= crc16 << 1;
                        dat_hi_out <= {crc16_3[15], crc16_2[15], crc16_1[15]};
                        crc16_1 <= crc16_1 << 1;
                        crc16_2 <= crc16_2 << 1;
                        crc16_3 <= crc16_3 << 1;
                    end else if (count == crc_end) begin
                        dat0_out <= 1'b1;
                        dat_hi_out <= 3'b111;
                    end else begin
                        // let go of the data wires: the card answers on DAT0
                        dat0_drive <= 1'b0;
                        dat_hi_drive <= 1'b0;
                        timer <= 24'd0;
                        state <= TOKEN_WAIT;
                    end
                    count <= count + 13'd1;
                end

                // ----- the card's answer to the block: 0, 3 bits, 1 -----
                TOKEN_WAIT: begin
                    if (dat0_s2 == 1'b0) begin
                        count <= 13'd0;
                        state <= TOKEN_IN;
                    end else if (timer == ANSWER_WAIT) begin
                        write_refused <= 1'b1;
                        state <= IDLE;
                    end else begin
                        timer <= timer + 24'd1;
                    end
                end

                TOKEN_IN: begin
                    if (count < 13'd3)
                        write_token <= {write_token[1:0], dat0_s2};
                    count <= count + 13'd1;
                    // after the 3 bits comes the end bit; then the card holds DAT0 low while it writes
                    if (count == 13'd3) begin
                        if (write_token != 3'b010) write_refused <= 1'b1;
                        timer <= 24'd0;
                        state <= CARD_BUSY;
                    end
                end

                // ----- wait while the card writes (DAT0 low) -----
                CARD_BUSY: begin
                    // (the first 2 clocks are skipped: the card may not have pulled DAT0 low yet)
                    if (timer >= 24'd2 && dat0_s2 == 1'b1) begin
                        state <= IDLE;
                    end else if (timer == DATA_WAIT) begin
                        no_data <= 1'b1;
                        state <= IDLE;
                    end else begin
                        timer <= timer + 24'd1;
                    end
                end

                // ----- many blocks: a block is ready and the SD clock is stopped; MORE decides (below) -----
                MANY_HOLD: ;

                default: state <= IDLE;
            endcase
        end

        // ----- reading many blocks -----
        // a block just ended (its end bit, on this clock): it fills its bank. Then either the next block comes into
        // the other bank (two banks, that one free), or the SD clock stops before its next rise until MORE
        if (block_lands) begin
            if (fill_bank) begin
                bank_full1 <= 1'b1;
                bank_bad1 <= r_crc_wrong;
            end else begin
                bank_full0 <= 1'b1;
                bank_bad0 <= r_crc_wrong;
            end
            if (double_run) fill_bank <= !fill_bank;
            if (next_bank_free) begin
                r_arm <= 1'b1;
            end else begin
                clock_stopped <= 1'b1;
                state <= MANY_HOLD;
            end
        end
        // the CPU's answer: 1 = I took the ready block (that bank is free again), 2 = done
        if (took_block) begin
            if (take_bank) bank_full1 <= 1'b0;
            else bank_full0 <= 1'b0;
            if (double_run) take_bank <= !take_bank;
            // each block's CRC flag is its own: the one just taken no longer counts
            data_crc_bad <= 1'b0;
            if (state == MANY_HOLD) begin
                // the clock runs again; the receiver waits for the next start bit (into the bank just freed)
                clock_stopped <= 1'b0;
                r_arm <= 1'b1;
                state <= READ_WAIT;
            end
        end
        if (many_done) begin
            bank_full0 <= 1'b0;
            bank_full1 <= 1'b0;
            fill_bank <= 1'b0;
            take_bank <= 1'b0;
            clock_stopped <= 1'b0;
            // (two banks: the receiver may be part way into the next block)
            r_arm <= 1'b0;
            r_cancel <= 1'b1;
            state <= IDLE;
        end
    end
end

//==================================================================================================================
//  The interrupt: two events, their status bits, the line
//==================================================================================================================
// a command finished: busy was 1 and is 0 now
reg busy_before;
always @(posedge clk) begin
    busy_before <= busy;
end
wire command_done_event = busy_before && !busy;
// the events this clock: bit 0 command finished, bit 1 a block arrived
wire [1:0] irq_events = {block_lands, command_done_event};
// software clears with 1s written to IRQ_STATUS
wire [1:0] irq_clears = (write && offset == IRQ_STATUS) ? wdata[1:0] : 2'd0;

always @(posedge clk) begin
    if (reset) begin
        irq_status <= 2'd0;
    end else begin
        // an event wins over a clear on the same clock
        irq_status <= (irq_status & ~irq_clears) | irq_events;
    end
end

// the line: status AND enable, kept in a flip-flop
always @(posedge clk) begin
    if (reset) interrupt <= 1'b0;
    else interrupt <= |(irq_status & irq_enable);
end

endmodule
