// sd_controller4_tb.v (2026-12-05)
// Tests sd_controller.v with FOUR_BIT = 1 (controller B: the 4-bit breakout on PMOD 0) against a pretend SD card that
// really does 4-bit mode (written here separately, with its own CRC code: one CRC16 for EACH data wire).
//   Test 1: the start-up on 1 wire, as the board slot's test (sd_controller_tb.v)
//   Test 2: fast clock, still 1 wire: read a block (DAT1 - DAT3 must not be driven)
//   Test 3: ACMD6 switches the card, BUS = 1: read blocks on 4 wires; it must take about a quarter of the SD clocks
//   Test 4: write a block on 4 wires (the card checks all 4 CRCs), read it back
//   Test 5: errors on 4 wires: a bad CRC on each wire in turn must be caught; a refused write
//   Test 6: random blocks both ways; then back to 1 wire (ACMD6 with 0, BUS = 0) and a read
//   Test 7: MANY BLOCKS with one command (CMD18, data kind 3, MORE), on 1 wire and on 4: every block right, the SD
//           clock really stopped while a block waits, a bad CRC in the middle caught, CMD12 stops the card, and a
//           normal read works afterwards
//   Test 8: the interrupt (2026-12-11): IRQ_ENABLE, IRQ_STATUS, the line (sd_many_tests.vh)
//   Test 9: many blocks with one bank and with two (the double buffer, BUS bit 1) on 4 wires: slow and fast reader,
//           polling and the interrupt, a bad CRC in the middle (sd_many_tests.vh)
//   And all along: the controller and the card never drive the same wire at once

`timescale 1ns/1ps

module sd_controller4_tb;

reg clk = 0;
// 80 MHz
always #6.25 clk = !clk;
reg reset = 1;

reg write = 0, read = 0;
reg [15:0] offset = 0;
reg [31:0] wdata = 0;
wire [31:0] rdata;

wire sd_clk, cmd_out, cmd_drive, dat0_out, dat0_drive, busy, irq;
wire dat_hi_drive;
wire [2:0] dat_hi_out;
reg bus_wide = 0;                    //what the test last wrote to BUS

// the card's side of the wires
reg card_cmd_drive = 0, card_cmd_out = 1;
reg card_dat0_drive = 0, card_dat0_out = 1;
reg card_hi_drive = 0;
reg [2:0] card_hi_out = 3'b111;        //DAT1 - DAT3 (bit 0 = DAT1)

// the wires: whoever drives, else the pull-up (1)
wire cmd_line = cmd_drive ? cmd_out : (card_cmd_drive ? card_cmd_out : 1'b1);
wire dat0_line = dat0_drive ? dat0_out : (card_dat0_drive ? card_dat0_out : 1'b1);
wire [2:0] dat_hi_line = dat_hi_drive ? dat_hi_out : (card_hi_drive ? card_hi_out : 3'b111);
wire [3:0] dat_line = {dat_hi_line, dat0_line};       //DAT3 DAT2 DAT1 DAT0

sd_controller #(.FOUR_BIT(1)) dut (
    .clk(clk), .reset(reset),
    .write(write), .read(read), .offset(offset), .wdata(wdata), .rdata(rdata),
    .sd_clk(sd_clk), .cmd_out(cmd_out), .cmd_drive(cmd_drive), .cmd_in(cmd_line),
    .dat0_out(dat0_out), .dat0_drive(dat0_drive), .dat0_in(dat0_line),
    .dat_hi_out(dat_hi_out), .dat_hi_drive(dat_hi_drive), .dat_hi_in(dat_hi_line), .interrupt(irq), .busy(busy)
);

integer errors = 0;

// never both driving a wire
always @(posedge clk) begin
    if (dat_hi_drive === 1'b1 && !bus_wide) begin
        if (errors < 10) $display("  FAIL: DAT1 - DAT3 driven in 1-bit mode at %0t", $time);
        errors = errors + 1;
    end
    if (dat_hi_drive && card_hi_drive) begin
        if (errors < 10) $display("  FAIL: both drive DAT1 - DAT3 at %0t", $time);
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

//===== The card's 4-wire side =====
reg card_wide = 0;                       //ACMD6 switched the card to 4 wires
integer card_bad_line = 0;               //with card_bad_read_crc: which wire's CRC the card sends wrong

function [15:0] card_crc16_bit(input [15:0] c_in, input b_in);
    reg b;
begin
    b = b_in ^ c_in[15];
    card_crc16_bit = {c_in[14:0], 1'b0} ^ (b ? 16'b0001_0000_0010_0001 : 16'd0);
end
endfunction

// 4 bits on the 4 wires at the next fall (DAT3 = the highest)
task card_nibble(input [3:0] v);
begin
    @(negedge sd_clk);
    card_dat0_drive = 1;  card_hi_drive = 1;
    card_dat0_out = v[0]; card_hi_out = v[3:1];
end
endtask

// send block n on 4 wires: start (all 0), 1024 x 4 bits (each byte's top 4 first), a CRC16 per wire, end (all 1)
task card_send_block4(input integer n);
    integer i, k;
    reg [15:0] c0, c1, c2, c3;
    reg [7:0] b;
begin
    c0 = 0; c1 = 0; c2 = 0; c3 = 0;
    repeat (5) @(negedge sd_clk);
    card_nibble(4'h0);
    for (i = 0; i < 512; i = i + 1) begin
        b = card_memory[n * 512 + i];
        card_nibble(b[7:4]);
        c3 = card_crc16_bit(c3, b[7]); c2 = card_crc16_bit(c2, b[6]); c1 = card_crc16_bit(c1, b[5]); c0 = card_crc16_bit(c0, b[4]);
        card_nibble(b[3:0]);
        c3 = card_crc16_bit(c3, b[3]); c2 = card_crc16_bit(c2, b[2]); c1 = card_crc16_bit(c1, b[1]); c0 = card_crc16_bit(c0, b[0]);
    end
    if (card_bad_read_crc) begin
        if (card_bad_line == 0) c0 = c0 ^ 16'h0100;
        if (card_bad_line == 1) c1 = c1 ^ 16'h0100;
        if (card_bad_line == 2) c2 = c2 ^ 16'h0100;
        if (card_bad_line == 3) c3 = c3 ^ 16'h0100;
    end
    for (k = 15; k >= 0; k = k - 1) card_nibble({c3[k], c2[k], c1[k], c0[k]});
    card_nibble(4'hF);
    @(negedge sd_clk);
    card_dat0_drive = 0;  card_hi_drive = 0;
end
endtask

// receive a block on 4 wires (read at each rise), check all 4 CRCs, answer on DAT0 only, then stay busy a while
task card_receive_block4(input integer n);
    integer i, k, wait_count;
    reg [15:0] c0, c1, c2, c3, g0, g1, g2, g3;
    reg [7:0] byte_in;
    reg [2:0] token;
    reg crc_ok;
begin
    wait_count = 0;
    @(posedge sd_clk);
    while (dat_line !== 4'h0 && wait_count < 1000) begin
        @(posedge sd_clk);
        wait_count = wait_count + 1;
    end
    if (wait_count >= 1000) begin
        $display("  FAIL: the card never saw the 4-wire block's start");
        errors = errors + 1;
    end else begin
        c0 = 0; c1 = 0; c2 = 0; c3 = 0;
        for (i = 0; i < 512; i = i + 1) begin
            @(posedge sd_clk); byte_in[7:4] = dat_line;
            @(posedge sd_clk); byte_in[3:0] = dat_line;
            received[i] = byte_in;
            c3 = card_crc16_bit(card_crc16_bit(c3, byte_in[7]), byte_in[3]);
            c2 = card_crc16_bit(card_crc16_bit(c2, byte_in[6]), byte_in[2]);
            c1 = card_crc16_bit(card_crc16_bit(c1, byte_in[5]), byte_in[1]);
            c0 = card_crc16_bit(card_crc16_bit(c0, byte_in[4]), byte_in[0]);
        end
        for (k = 15; k >= 0; k = k - 1) begin
            @(posedge sd_clk);
            g3[k] = dat_line[3]; g2[k] = dat_line[2]; g1[k] = dat_line[1]; g0[k] = dat_line[0];
        end
        @(posedge sd_clk);
        if (dat_line !== 4'hF) begin $display("  FAIL: 4-wire block's end bits not 1111"); errors = errors + 1; end
        crc_ok = (g0 == c0 && g1 == c1 && g2 == c2 && g3 == c3);
        token = (crc_ok && !card_refuses_write) ? 3'b010 : 3'b101;
        if (!crc_ok) begin $display("  FAIL: written 4-wire block: a CRC is wrong (%h %h %h %h, wanted %h %h %h %h)", g3, g2, g1, g0, c3, c2, c1, c0); errors = errors + 1; end
        if (token == 3'b010)
            for (i = 0; i < 512; i = i + 1) card_memory[n * 512 + i] = received[i];
        @(negedge sd_clk);
        card_dat0_bit(0);
        card_dat0_bit(token[2]);
        card_dat0_bit(token[1]);
        card_dat0_bit(token[0]);
        card_dat0_bit(1);
        for (k = 0; k < 30; k = k + 1) card_dat0_bit(0);
        @(negedge sd_clk);
        card_dat0_drive = 0;
    end
end
endtask

//===== The card's MANY-BLOCKS side (CMD18): block after block on the data wires until CMD12 =====
reg multi_on = 0;
integer multi_block = 0;
integer multi_bad_block = -1;            //the card sends THIS block with a wrong CRC (-1: none)
// one block of the stream, on 1 wire or 4; stops at once (and lets the wires go) when multi_on drops
task card_stream_block(input integer n);
    integer i, k;
    reg [15:0] c0, c1, c2, c3;
    reg [7:0] b;
begin : body
    c0 = 0; c1 = 0; c2 = 0; c3 = 0;
    repeat (4) begin @(negedge sd_clk); if (!multi_on) disable body; end
    if (card_wide) card_nibble(4'h0); else card_dat0_bit(0);
    for (i = 0; i < 512; i = i + 1) begin
        if (!multi_on) begin @(negedge sd_clk); card_dat0_drive = 0; card_hi_drive = 0; disable body; end
        b = card_memory[n * 512 + i];
        if (card_wide) begin
            card_nibble(b[7:4]);
            c3 = card_crc16_bit(c3, b[7]); c2 = card_crc16_bit(c2, b[6]); c1 = card_crc16_bit(c1, b[5]); c0 = card_crc16_bit(c0, b[4]);
            card_nibble(b[3:0]);
            c3 = card_crc16_bit(c3, b[3]); c2 = card_crc16_bit(c2, b[2]); c1 = card_crc16_bit(c1, b[1]); c0 = card_crc16_bit(c0, b[0]);
        end else begin
            for (k = 7; k >= 0; k = k - 1) begin card_dat0_bit(b[k]); c0 = card_crc16_bit(c0, b[k]); end
        end
    end
    if (n == multi_bad_block) c0 = c0 ^ 16'h0100;
    for (k = 15; k >= 0; k = k - 1)
        if (card_wide) card_nibble({c3[k], c2[k], c1[k], c0[k]}); else card_dat0_bit(c0[k]);
    if (card_wide) card_nibble(4'hF); else card_dat0_bit(1);
    @(negedge sd_clk);
    card_dat0_drive = 0;  card_hi_drive = 0;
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
            end else if (app_command && command[45:40] == 6'd6) begin
                // ACMD6: the bus width (argument 2 = 4 wires, 0 = 1 wire)
                app_command = 0;
                card_short_answer(6'd6, 32'h0000_0920, 0);
                card_wide = (command[9:8] == 2'b10);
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
                        if (card_wide) card_send_block4(command[39:8]); else card_send_block(command[39:8]);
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
                        if (card_wide) card_receive_block4(command[39:8]); else card_receive_block(command[39:8]);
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
integer i, tries, n_block;
reg [31:0] want;
reg [31:0] wrote [0:127];
integer sd_rises = 0, t0 = 0, one_wire_clocks = 0, four_wire_clocks = 0;
always @(posedge sd_clk) sd_rises = sd_rises + 1;

// MANY BLOCKS: CMD18 from block "first", "count" blocks; each must be right and the SD clock must stand still while
// it waits; then MORE = 2, CMD12, and the card's data wire free again. bad_at: the block whose CRC must be flagged
integer many_clocks = 0;
task read_many(input integer first, input integer count, input integer bad_at);
    integer b, rises_before, t_start;
begin
    write_reg(16'h0004, first);
    write_reg(16'h0000, {22'd0, 2'd3, 2'd1, 6'd18});
    t_start = sd_rises;
    for (b = 0; b < count; b = b + 1) begin
        read_reg(16'h0008);
        while (!got[11] && got[0]) read_reg(16'h0008);
        if (!got[11]) begin $display("  FAIL: many blocks: block %0d never came (STATUS %h)", first + b, got); errors = errors + 1; end
        if (b == count - 1) many_clocks = (sd_rises - t_start) / count;
        if ((first + b == bad_at) ? (got[5:1] !== 5'b01000) : (got[5:1] !== 5'b00000)) begin
            $display("  FAIL: many blocks: block %0d STATUS %h", first + b, got); errors = errors + 1;
        end
        rises_before = sd_rises;
        // a COMMAND written now must be ignored (busy)
        write_reg(16'h0000, {22'd0, 2'd0, 2'd1, 6'd13});
        if (first + b != bad_at) check_block(first + b);
        if (sd_rises != rises_before) begin $display("  FAIL: the SD clock moved while block %0d waited", first + b); errors = errors + 1; end
        write_reg(16'h0024, (b == count - 1) ? 32'd2 : 32'd1);
    end
    read_reg(16'h0008);
    if (got[0] || got[11]) begin $display("  FAIL: still busy after MORE = 2 (STATUS %h)", got); errors = errors + 1; end
    run(12, 0, SHORT, NO_DATA);
    check_status(0, "CMD12");
    repeat (40) @(posedge sd_clk);
    if (card_dat0_drive || card_hi_drive || multi_on) begin $display("  FAIL: the card still sends after CMD12"); errors = errors + 1; end
end
endtask

// the buffer must hold the card's block n, byte 0 in the low 8 bits of each word
task check_block(input integer n);
    integer w;
begin
    for (w = 0; w < 128; w = w + 1) begin
        read_reg(16'h1000 + w * 4);
        want = {card_memory[n * 512 + w * 4 + 3], card_memory[n * 512 + w * 4 + 2],
                card_memory[n * 512 + w * 4 + 1], card_memory[n * 512 + w * 4]};
        if (got !== want) begin
            if (errors < 10) $display("  FAIL: block %0d word %0d = %h, wanted %h", n, w, got, want);
            errors = errors + 1;
        end
    end
end
endtask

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

    // ----- Test 2: fast clock, still 1 wire -----
    $display("Test 2: fast clock, 1 wire: read block 5");
    write_reg(16'h000C, 1);
    repeat (40) @(posedge clk);
    read_reg(16'h0020);
    if (got !== 32'd0) begin $display("  FAIL: BUS after reset = %h", got); errors = errors + 1; end
    t0 = sd_rises;
    run(17, 5, SHORT, READ_BLOCK);
    one_wire_clocks = sd_rises - t0;
    check_status(0, "read block 5, 1 wire");
    check_block(5);

    // ----- Test 3: 4 wires -----
    $display("Test 3: ACMD6, BUS = 1: read blocks on 4 wires");
    run(55, 32'h1234_0000, SHORT, NO_DATA);
    run(6, 32'd2, SHORT, NO_DATA);
    check_status(0, "ACMD6");
    if (!card_wide) begin $display("  FAIL: the card did not switch to 4 wires"); errors = errors + 1; end
    write_reg(16'h0020, 1);  bus_wide = 1;
    read_reg(16'h0020);
    if (got !== 32'd1) begin $display("  FAIL: BUS = %h", got); errors = errors + 1; end
    t0 = sd_rises;
    run(17, 5, SHORT, READ_BLOCK);
    four_wire_clocks = sd_rises - t0;
    check_status(0, "read block 5, 4 wires");
    check_block(5);
    $display("  SD clocks for one block read: 1 wire %0d, 4 wires %0d", one_wire_clocks, four_wire_clocks);
    if (four_wire_clocks * 3 > one_wire_clocks) begin $display("  FAIL: 4 wires is not about 4 times faster"); errors = errors + 1; end
    run(17, 0, SHORT, READ_BLOCK);   check_status(0, "read block 0, 4 wires");   check_block(0);
    run(17, 15, SHORT, READ_BLOCK);  check_status(0, "read block 15, 4 wires");  check_block(15);

    // ----- Test 4: write on 4 wires, read back -----
    $display("Test 4: write block 9 on 4 wires, read it back");
    for (i = 0; i < 128; i = i + 1) write_reg(16'h1000 + i * 4, 32'hA1B2_0000 + i * 32'h0001_0203 + 1);
    run(24, 9, SHORT, WRITE_BLOCK);
    check_status(0, "write block 9, 4 wires");
    if (status[10:8] !== 3'b010) begin $display("  FAIL: write token %b", status[10:8]); errors = errors + 1; end
    for (i = 0; i < 128; i = i + 1) begin
        want = 32'hA1B2_0000 + i * 32'h0001_0203 + 1;
        if ({card_memory[9 * 512 + i * 4 + 3], card_memory[9 * 512 + i * 4 + 2],
             card_memory[9 * 512 + i * 4 + 1], card_memory[9 * 512 + i * 4]} !== want) begin
            if (errors < 10) $display("  FAIL: card's block 9 word %0d wrong", i);
            errors = errors + 1;
        end
    end
    run(17, 2, SHORT, READ_BLOCK);
    run(17, 9, SHORT, READ_BLOCK);
    check_status(0, "read block 9 back");
    check_block(9);

    // ----- Test 5: errors on 4 wires -----
    $display("Test 5: errors on 4 wires");
    card_bad_read_crc = 1;
    for (card_bad_line = 0; card_bad_line < 4; card_bad_line = card_bad_line + 1) begin
        run(17, 3, SHORT, READ_BLOCK);
        check_status(32'h10, "bad CRC on one wire");
    end
    card_bad_read_crc = 0;
    card_bad_line = 0;
    run(17, 3, SHORT, READ_BLOCK);
    check_status(0, "a good read clears the flag");
    card_refuses_write = 1;
    run(24, 4, SHORT, WRITE_BLOCK);
    check_status(32'h20, "refused write");
    if (status[10:8] !== 3'b101) begin $display("  FAIL: refused token %b", status[10:8]); errors = errors + 1; end
    card_refuses_write = 0;
    card_ignores = 1;
    run(13, 32'h1234_0000, SHORT, NO_DATA);
    check_status(32'h02, "no answer");
    card_ignores = 0;

    // ----- Test 6: random blocks both ways, then back to 1 wire -----
    $display("Test 6: random blocks on 4 wires, then back to 1 wire");
    for (m = 0; m < 8192; m = m + 1) card_memory[m] = $urandom;
    for (tries = 0; tries < 6; tries = tries + 1) begin
        i = $urandom % 16;
        run(17, i, SHORT, READ_BLOCK);
        check_status(0, "random read");
        check_block(i);
    end
    for (tries = 0; tries < 4; tries = tries + 1) begin
        n_block = $urandom % 16;
        for (i = 0; i < 128; i = i + 1) begin wrote[i] = $urandom; write_reg(16'h1000 + i * 4, wrote[i]); end
        run(24, n_block, SHORT, WRITE_BLOCK);
        check_status(0, "random write");
        for (i = 0; i < 128; i = i + 1)
            if ({card_memory[n_block * 512 + i * 4 + 3], card_memory[n_block * 512 + i * 4 + 2],
                 card_memory[n_block * 512 + i * 4 + 1], card_memory[n_block * 512 + i * 4]} !== wrote[i]) begin
                if (errors < 10) $display("  FAIL: random write, block %0d word %0d", n_block, i);
                errors = errors + 1;
            end
    end
    run(55, 32'h1234_0000, SHORT, NO_DATA);
    run(6, 32'd0, SHORT, NO_DATA);
    write_reg(16'h0020, 0);  bus_wide = 0;
    if (card_wide) begin $display("  FAIL: the card did not go back to 1 wire"); errors = errors + 1; end
    run(17, 7, SHORT, READ_BLOCK);
    check_status(0, "read block 7, 1 wire again");
    check_block(7);

    // ----- Test 7: many blocks with one command -----
    $display("Test 7: many blocks with one command (CMD18)");
    read_many(3, 3, -1);                                     // 1 wire (test 6 ended there)
    $display("  1 wire: SD clocks a block %0d", many_clocks);
    run(17, 11, SHORT, READ_BLOCK);  check_status(0, "a normal read after many, 1 wire");  check_block(11);
    run(55, 32'h1234_0000, SHORT, NO_DATA);
    run(6, 32'd2, SHORT, NO_DATA);
    write_reg(16'h0020, 1);  bus_wide = 1;
    read_many(2, 6, -1);                                     // 4 wires
    $display("  4 wires: SD clocks a block %0d (one command a block: %0d)", many_clocks, four_wire_clocks);
    if (many_clocks >= four_wire_clocks) begin $display("  FAIL: many blocks is not faster than one command a block"); errors = errors + 1; end
    multi_bad_block = 9;
    read_many(8, 3, 9);                                      // the middle block's CRC is wrong: flagged, the rest go on
    multi_bad_block = -1;
    run(17, 14, SHORT, READ_BLOCK);  check_status(0, "a normal read after many, 4 wires");  check_block(14);
    read_many(15, 1, -1);                                    // a single block the many-blocks way

    // ----- Test 8: the interrupt -----
    $display("Test 8: the interrupt");
    interrupt_tests;

    // ----- Test 9: many blocks, one bank and two, 4 wires -----
    $display("Test 9: many blocks, one bank and two (the double buffer), 4 wires");
    many_block_tests;

    if (bad_commands != 0) begin $display("  FAIL: the card saw %0d bad commands", bad_commands); errors = errors + 1; end

    if (errors == 0) $display("PASS: sd_controller, 4 wires");
    else $display("FAILED: %0d errors", errors);
    $finish;
end

endmodule
