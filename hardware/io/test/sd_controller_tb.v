// sd_controller_tb.v
// Tests sd_controller.v against a pretend SD card (written here separately, with its own CRC code).
//   Test 1: the slow clock (400 kHz) and the card's start-up sequence, the way the driver will do it:
//           CMD0, CMD8 (echo check), CMD55 + ACMD41 until ready, CMD2 (long answer), CMD3 (card address), CMD7
//   Test 2: the fast clock (20 MHz); read block 5: every byte in order, low byte first in each word
//   Test 3: write block 9 from the buffer: the card gets every byte, accepts the CRC; read it back
//   Test 4: errors: no answer, a read with a bad CRC, a written block the card refuses
//   Test 5: the interrupt (2026-12-11): IRQ_ENABLE, IRQ_STATUS, the line (sd_many_tests.vh)
//   Test 6: many blocks with CMD18, one bank and two (the double buffer, BUS bit 1; bit 0 stays 0 here): slow and
//           fast reader, polling and the interrupt, a bad CRC in the middle (sd_many_tests.vh)
//   And all along: the controller and the card never drive the same wire at once

`timescale 1ns/1ps

module sd_controller_tb;

reg clk = 0;
// 80 MHz
always #6.25 clk = !clk;
reg reset = 1;

reg write = 0, read = 0;
reg [15:0] offset = 0;
reg [31:0] wdata = 0;
wire [31:0] rdata;

wire sd_clk, cmd_out, cmd_drive, dat0_out, dat0_drive, busy, irq;
wire dat_hi_drive;                   //(must stay 0 with 1 data wire: checked below)

// the card's side of the wires
reg card_cmd_drive = 0, card_cmd_out = 1;
reg card_dat0_drive = 0, card_dat0_out = 1;

// the wires: whoever drives, else the pull-up (1)
wire cmd_line = cmd_drive ? cmd_out : (card_cmd_drive ? card_cmd_out : 1'b1);
wire dat0_line = dat0_drive ? dat0_out : (card_dat0_drive ? card_dat0_out : 1'b1);

sd_controller dut (
    .clk(clk), .reset(reset),
    .write(write), .read(read), .offset(offset), .wdata(wdata), .rdata(rdata),
    .sd_clk(sd_clk), .cmd_out(cmd_out), .cmd_drive(cmd_drive), .cmd_in(cmd_line),
    .dat0_out(dat0_out), .dat0_drive(dat0_drive), .dat0_in(dat0_line),
    .dat_hi_out(), .dat_hi_drive(dat_hi_drive), .dat_hi_in(3'b111), .interrupt(irq), .busy(busy)       //(the board slot: 1 data wire)
);

integer errors = 0;

// never both driving a wire
always @(posedge clk) begin
    if (dat_hi_drive === 1'b1) begin
        if (errors < 10) $display("  FAIL: DAT1 - DAT3 driven in 1-bit mode at %0t", $time);
        errors = errors + 1;
    end
    if (cmd_drive && card_cmd_drive) begin
        if (errors < 10) $display("  FAIL: both drive CMD at %0t", $time);
        errors = errors + 1;
    end
    if (dat0_drive && card_dat0_drive) begin
        if (errors < 10) $display("  FAIL: both drive DAT0 at %0t", $time);
        errors = errors + 1;
    end
end

//==================================================================================================================
//  CRCs, the card's own copy (bit by bit over a list of bits, top first)
//==================================================================================================================
function [6:0] card_crc7(input [135:0] bits, input integer how_many);
    integer k;
    reg [6:0] c;
    reg b;
begin
    c = 0;
    for (k = how_many - 1; k >= 0; k = k - 1) begin
        b = bits[k] ^ c[6];
        c = {c[5:0], 1'b0};
        if (b) c = c ^ 7'b0001001;
    end
    card_crc7 = c;
end
endfunction

function [15:0] card_crc16_byte(input [15:0] c_in, input [7:0] byte_in);
    integer k;
    reg [15:0] c;
    reg b;
begin
    c = c_in;
    for (k = 7; k >= 0; k = k - 1) begin
        b = byte_in[k] ^ c[15];
        c = {c[14:0], 1'b0};
        if (b) c = c ^ 16'b0001_0000_0010_0001;
    end
    card_crc16_byte = c;
end
endfunction

//==================================================================================================================
//  The pretend card
//==================================================================================================================
// 16 blocks of 512 bytes
reg [7:0] card_memory [0:8191];
integer m;
initial for (m = 0; m < 8192; m = m + 1) card_memory[m] = (m / 512) * 7 + (m % 512) * 13 + 1;

// test switches
reg card_ignores = 0;
reg card_bad_read_crc = 0;
reg card_refuses_write = 0;

reg app_command = 0;
integer ready_count = 0;
integer bad_commands = 0;
reg [127:0] cid = 128'h03_5344_534E_4D49_4E49_8012_3456_7891_A1;

// drive one bit on CMD at the next fall
task card_cmd_bit(input b);
begin
    @(negedge sd_clk);
    card_cmd_drive = 1;
    card_cmd_out = b;
end
endtask

task card_cmd_let_go;
begin
    @(negedge sd_clk);
    card_cmd_drive = 0;
end
endtask

// a short answer: start 0, 0, 6 bits, 32 bits, CRC7, end 1 (crc_ones: ACMD41's answer has 1111111 instead)
task card_short_answer(input [5:0] field, input [31:0] value, input crc_ones);
    reg [47:0] bits;
    integer k;
begin
    bits = {2'b00, field, value, 8'h01};
    bits[7:1] = crc_ones ? 7'h7F : card_crc7({88'd0, bits[47:8]}, 40);
    // 2 clocks before answering
    repeat (2) @(negedge sd_clk);
    for (k = 47; k >= 0; k = k - 1) card_cmd_bit(bits[k]);
    card_cmd_let_go;
end
endtask

// the long answer (CMD2): start 0, 0, 111111, CID with its CRC in bits 7-1, end 1
task card_long_answer;
    reg [135:0] bits;
    integer k;
begin
    bits = {2'b00, 6'b111111, cid};
    bits[7:1] = card_crc7({8'd0, cid[127:8]}, 120);
    bits[0] = 1;
    repeat (2) @(negedge sd_clk);
    for (k = 135; k >= 0; k = k - 1) card_cmd_bit(bits[k]);
    card_cmd_let_go;
end
endtask

task card_dat0_bit(input b);
begin
    @(negedge sd_clk);
    card_dat0_drive = 1;
    card_dat0_out = b;
end
endtask

// send block n on DAT0: start 0, 512 bytes top bit first, CRC16, end 1
task card_send_block(input integer n);
    integer i, k;
    reg [15:0] crc;
begin
    crc = 0;
    repeat (5) @(negedge sd_clk);
    card_dat0_bit(0);
    for (i = 0; i < 512; i = i + 1) begin
        crc = card_crc16_byte(crc, card_memory[n * 512 + i]);
        for (k = 7; k >= 0; k = k - 1) card_dat0_bit(card_memory[n * 512 + i][k]);
    end
    if (card_bad_read_crc) crc = crc ^ 16'h0100;
    for (k = 15; k >= 0; k = k - 1) card_dat0_bit(crc[k]);
    card_dat0_bit(1);
    @(negedge sd_clk);
    card_dat0_drive = 0;
end
endtask

// receive a block on DAT0 (the card reads at each rise), answer with the 3-bit token, then stay busy a while
reg [7:0] received [0:511];
task card_receive_block(input integer n);
    integer i, k, wait_count;
    reg [15:0] crc, crc_got;
    reg [7:0] byte_in;
    reg [2:0] token;
begin
    wait_count = 0;
    @(posedge sd_clk);
    while (dat0_line !== 1'b0 && wait_count < 1000) begin
        @(posedge sd_clk);
        wait_count = wait_count + 1;
    end
    if (wait_count >= 1000) begin
        $display("  FAIL: the card never saw the block's start bit");
        errors = errors + 1;
    end else begin
        crc = 0;
        for (i = 0; i < 512; i = i + 1) begin
            for (k = 7; k >= 0; k = k - 1) begin
                @(posedge sd_clk);
                byte_in[k] = dat0_line;
            end
            received[i] = byte_in;
            crc = card_crc16_byte(crc, byte_in);
        end
        for (k = 15; k >= 0; k = k - 1) begin
            @(posedge sd_clk);
            crc_got[k] = dat0_line;
        end
        @(posedge sd_clk);
        if (dat0_line !== 1'b1) begin $display("  FAIL: block's end bit not 1"); errors = errors + 1; end

        // accepted (010) only if the CRC matches and the test doesn't say refuse; else CRC error (101)
        token = (crc_got == crc && !card_refuses_write) ? 3'b010 : 3'b101;
        if (crc_got != crc) begin $display("  FAIL: written block's CRC wrong"); errors = errors + 1; end
        if (token == 3'b010)
            for (i = 0; i < 512; i = i + 1) card_memory[n * 512 + i] = received[i];

        @(negedge sd_clk);
        card_dat0_bit(0);
        card_dat0_bit(token[2]);
        card_dat0_bit(token[1]);
        card_dat0_bit(token[0]);
        card_dat0_bit(1);
        // busy while "writing"
        for (k = 0; k < 30; k = k + 1) card_dat0_bit(0);
        @(negedge sd_clk);
        card_dat0_drive = 0;
    end
end
endtask

//===== The card's MANY-BLOCKS side (CMD18): block after block on DAT0 until CMD12 =====
reg multi_on = 0;
integer multi_block = 0;
integer multi_bad_block = -1;            //the card sends THIS block with a wrong CRC (-1: none)
// one block of the stream; stops at once (and lets the wire go) when multi_on drops
task card_stream_block(input integer n);
    integer i, k;
    reg [15:0] c0;
    reg [7:0] b;
begin : body
    c0 = 0;
    repeat (4) begin @(negedge sd_clk); if (!multi_on) disable body; end
    card_dat0_bit(0);
    for (i = 0; i < 512; i = i + 1) begin
        if (!multi_on) begin @(negedge sd_clk); card_dat0_drive = 0; disable body; end
        b = card_memory[n * 512 + i];
        c0 = card_crc16_byte(c0, b);
        for (k = 7; k >= 0; k = k - 1) card_dat0_bit(b[k]);
    end
    if (n == multi_bad_block) c0 = c0 ^ 16'h0100;
    for (k = 15; k >= 0; k = k - 1) card_dat0_bit(c0[k]);
    card_dat0_bit(1);
    @(negedge sd_clk);
    card_dat0_drive = 0;
end
endtask
initial begin : streamer
    forever begin
        @(negedge sd_clk);
        if (multi_on) begin
            card_stream_block(multi_block);
            multi_block = multi_block + 1;
        end
    end
end

// listen for commands: start bit 0 on CMD at a rise, then 47 more bits
reg [47:0] command;
integer k_bits;
initial begin : card
    forever begin
        @(posedge sd_clk);
        if (!card_cmd_drive && cmd_line === 1'b0) begin
            command[47] = 0;
            for (k_bits = 46; k_bits >= 0; k_bits = k_bits - 1) begin
                @(posedge sd_clk);
                command[k_bits] = cmd_line;
            end

            if (command[46] !== 1'b1 || command[0] !== 1'b1 ||
                command[7:1] !== card_crc7({88'd0, command[47:8]}, 40)) begin
                bad_commands = bad_commands + 1;
            end else if (card_ignores) begin
                // no answer
            end else if (app_command && command[45:40] == 6'd41) begin
                // ACMD41: busy twice, then ready (bit 31) and high capacity (bit 30)
                ready_count = ready_count + 1;
                app_command = 0;
                card_short_answer(6'b111111, (ready_count >= 3) ? 32'hC0FF_8000 : 32'h00FF_8000, 1);
            end else begin
                app_command = 0;
                case (command[45:40])
                    0: ;
                    8: card_short_answer(6'd8, {20'd0, command[19:8]}, 0);
                    55: begin
                        app_command = 1;
                        card_short_answer(6'd55, 32'h0000_0120, 0);
                    end
                    2: card_long_answer;
                    3: card_short_answer(6'd3, 32'h1234_0500, 0);
                    7: begin
                        card_short_answer(6'd7, 32'h0000_0700, 0);
                        // busy for a moment after selecting
                        repeat (10) card_dat0_bit(0);
                        @(negedge sd_clk);
                        card_dat0_drive = 0;
                    end
                    17: begin
                        card_short_answer(6'd17, 32'h0000_0900, 0);
                        card_send_block(command[39:8]);
                    end
                    18: begin
                        card_short_answer(6'd18, 32'h0000_0900, 0);
                        multi_block = command[39:8];
                        multi_on = 1;
                    end
                    12: begin
                        multi_on = 0;
                        card_short_answer(6'd12, 32'h0000_0B00, 0);
                    end
                    24: begin
                        card_short_answer(6'd24, 32'h0000_0900, 0);
                        card_receive_block(command[39:8]);
                    end
                    default: card_short_answer(command[45:40], 32'h0000_0900, 0);
                endcase
            end
        end
    end
end

//==================================================================================================================
//  The CPU side
//==================================================================================================================
task write_reg(input [15:0] where, input [31:0] value);
begin
    @(posedge clk);
    write <= 1; offset <= where; wdata <= value;
    @(posedge clk);
    write <= 0;
end
endtask

reg [31:0] got;
task read_reg(input [15:0] where);
begin
    @(posedge clk);
    read <= 1; offset <= where;
    @(posedge clk);
    read <= 0;
    @(posedge clk);
    got = rdata;
end
endtask

// answer kinds and data kinds, as the COMMAND register wants them
localparam NONE = 0, SHORT = 1, LONG = 2;
localparam NO_DATA = 0, READ_BLOCK = 1, WRITE_BLOCK = 2;

// run one command and wait until it's done; the STATUS ends up in "status"
reg [31:0] status;
task run(input [5:0] number, input [31:0] argument, input [1:0] answer, input [1:0] data);
begin
    write_reg(16'h0004, argument);
    write_reg(16'h0000, {22'd0, data, answer, number});
    read_reg(16'h0008);
    while (got[0]) read_reg(16'h0008);
    status = got;
end
endtask

task check_status(input [31:0] want_bits_1_to_5, input [8*24-1:0] what);
begin
    if (status[5:1] !== want_bits_1_to_5[5:1]) begin
        $display("  FAIL: %0s: STATUS = %h", what, status);
        errors = errors + 1;
    end
end
endtask

// the clock's period, in 80 MHz clocks
integer last_rise = 0, period = 0, clocks = 0;
always @(posedge clk) clocks = clocks + 1;
always @(posedge sd_clk) begin
    period = clocks - last_rise;
    last_rise = clocks;
end

//==================================================================================================================
//  The tests
//==================================================================================================================
integer i, tries;
reg [31:0] want;
// (the board slot has 1 data wire: BUS bit 0 stays 0)
reg bus_wide = 0;
integer sd_rises = 0;
always @(posedge sd_clk) sd_rises = sd_rises + 1;

`include "sd_many_tests.vh"

initial begin
    repeat (10) @(posedge clk);
    reset <= 0;

    // ----- Test 1: slow clock + start-up -----
    $display("Test 1: slow clock and start-up");
    repeat (2000) @(posedge clk);
    if (period != 200) begin $display("  FAIL: slow clock period %0d, wanted 200", period); errors = errors + 1; end

    run(0, 0, NONE, NO_DATA);
    check_status(0, "CMD0");

    run(8, 32'h1AA, SHORT, NO_DATA);
    check_status(0, "CMD8");
    read_reg(16'h0010);
    if (got !== 32'h1AA) begin $display("  FAIL: CMD8 echo = %h", got); errors = errors + 1; end

    tries = 0;
    got = 0;
    while (!got[31] && tries < 10) begin
        run(55, 0, SHORT, NO_DATA);
        // ACMD41's answer has no real CRC: only "no answer" matters
        run(41, 32'h40FF_8000, SHORT, NO_DATA);
        if (status[1]) begin $display("  FAIL: ACMD41 no answer"); errors = errors + 1; end
        read_reg(16'h0010);
        tries = tries + 1;
    end
    if (!got[31] || tries != 3) begin $display("  FAIL: ready after %0d tries (wanted 3), %h", tries, got); errors = errors + 1; end
    if (!got[30]) begin $display("  FAIL: not high capacity"); errors = errors + 1; end

    run(2, 0, LONG, NO_DATA);
    check_status(0, "CMD2");
    read_reg(16'h001C); if (got !== cid[127:96]) begin $display("  FAIL: CID 127-96 = %h", got); errors = errors + 1; end
    read_reg(16'h0018); if (got !== cid[95:64])  begin $display("  FAIL: CID 95-64 = %h", got); errors = errors + 1; end
    read_reg(16'h0014); if (got !== cid[63:32])  begin $display("  FAIL: CID 63-32 = %h", got); errors = errors + 1; end
    read_reg(16'h0010);
    // bits 7-1 are the CRC the card computed, bit 0 the end bit
    if (got[31:8] !== cid[31:8]) begin $display("  FAIL: CID 31-0 = %h", got); errors = errors + 1; end

    run(3, 0, SHORT, NO_DATA);
    check_status(0, "CMD3");
    read_reg(16'h0010);
    if (got[31:16] !== 16'h1234) begin $display("  FAIL: card address %h", got[31:16]); errors = errors + 1; end

    run(7, 32'h1234_0000, SHORT, NO_DATA);
    check_status(0, "CMD7");
    // wait until the card stops being busy (DAT0 high)
    read_reg(16'h0008);
    while (!got[6]) read_reg(16'h0008);
    $display("  start-up done (ACMD41 tries: %0d, bad commands seen by the card: %0d)", tries, bad_commands);

    // ----- Test 2: fast clock, read block 5 -----
    $display("Test 2: fast clock, read block 5");
    write_reg(16'h000C, 1);
    repeat (40) @(posedge clk);
    if (period != 4) begin $display("  FAIL: fast clock period %0d, wanted 4", period); errors = errors + 1; end
    run(17, 5, SHORT, READ_BLOCK);
    check_status(0, "read block 5");
    for (i = 0; i < 128; i = i + 1) begin
        read_reg(16'h1000 + i * 4);
        want = {card_memory[5 * 512 + i * 4 + 3], card_memory[5 * 512 + i * 4 + 2],
                card_memory[5 * 512 + i * 4 + 1], card_memory[5 * 512 + i * 4]};
        if (got !== want) begin
            if (errors < 10) $display("  FAIL: word %0d = %h, wanted %h", i, got, want);
            errors = errors + 1;
        end
    end

    // ----- Test 3: write block 9, read it back -----
    $display("Test 3: write block 9, read it back");
    for (i = 0; i < 128; i = i + 1) write_reg(16'h1000 + i * 4, 32'hA1B2_0000 + i * 32'h0001_0203 + 1);
    run(24, 9, SHORT, WRITE_BLOCK);
    check_status(0, "write block 9");
    if (status[10:8] !== 3'b010) begin $display("  FAIL: write token %b", status[10:8]); errors = errors + 1; end
    for (i = 0; i < 128; i = i + 1) begin
        want = 32'hA1B2_0000 + i * 32'h0001_0203 + 1;
        if ({card_memory[9 * 512 + i * 4 + 3], card_memory[9 * 512 + i * 4 + 2],
             card_memory[9 * 512 + i * 4 + 1], card_memory[9 * 512 + i * 4]} !== want) begin
            if (errors < 10) $display("  FAIL: card's block 9 word %0d wrong", i);
            errors = errors + 1;
        end
    end
    // wipe the buffer with a read of another block, then read 9 back
    run(17, 2, SHORT, READ_BLOCK);
    run(17, 9, SHORT, READ_BLOCK);
    check_status(0, "read block 9 back");
    for (i = 0; i < 128; i = i + 1) begin
        read_reg(16'h1000 + i * 4);
        if (got !== 32'hA1B2_0000 + i * 32'h0001_0203 + 1) begin
            if (errors < 10) $display("  FAIL: read-back word %0d = %h", i, got);
            errors = errors + 1;
        end
    end

    // ----- Test 4: errors -----
    $display("Test 4: errors");
    card_ignores = 1;
    run(13, 32'h1234_0000, SHORT, NO_DATA);
    check_status(32'h02, "no answer");
    card_ignores = 0;

    card_bad_read_crc = 1;
    run(17, 3, SHORT, READ_BLOCK);
    check_status(32'h10, "bad read CRC");
    card_bad_read_crc = 0;

    card_refuses_write = 1;
    run(24, 4, SHORT, WRITE_BLOCK);
    check_status(32'h20, "refused write");
    if (status[10:8] !== 3'b101) begin $display("  FAIL: refused token %b", status[10:8]); errors = errors + 1; end
    card_refuses_write = 0;

    // and a normal command clears the flags
    run(13, 32'h1234_0000, SHORT, NO_DATA);
    check_status(0, "flags cleared");

    // ----- Test 5: the interrupt -----
    $display("Test 5: the interrupt");
    interrupt_tests;

    // ----- Test 6: many blocks, one bank and two -----
    $display("Test 6: many blocks, one bank and two (the double buffer), 1 wire");
    // BUS bit 0 cannot be set on this controller; bit 1 can
    write_reg(16'h0020, 3);
    read_reg(16'h0020);
    if (got !== 32'd2) begin $display("  FAIL: BUS = %h after writing 3, wanted 2", got); errors = errors + 1; end
    write_reg(16'h0020, 0);
    many_block_tests;

    if (bad_commands != 0) begin $display("  FAIL: the card saw %0d bad commands", bad_commands); errors = errors + 1; end

    if (errors == 0) $display("PASS: sd_controller");
    else $display("FAILED: %0d errors", errors);
    $finish;
end

endmodule
