// spi_link.v
// The link to the ESP32-C6 radio co-chip (the C6 gathers the wireless controller inputs and is the SPI SLAVE).
// The hardware does the exact, fast part: shift N bytes out and N bytes in at the same time (full duplex) on 4 wires.
// Software does the rest: what the bytes mean (the messages), when to ask, and the C6's reset / boot pins.
//
// The CPU reaches it at 0xE806_0000 (device slot 6, through hardware/cpu/device_hub.v):
//
//   offset           name       what
//   0x0000           CONTROL    read/write: bit 0 = chip select (1 = CS asserted, the cs_n pin goes LOW)
//                                           bit 1 = c6_reset_n pin (1 = the C6 runs, 0 = held in reset). 1 after reset
//                                           bit 2 = c6_boot pin (1 = normal start, 0 = download mode). 1 after reset
//                                           bit 3 = interrupt enable (2026-12-08). 0 after reset: no interrupt.
//                                                   1 = the interrupt line is up while attn_seen is 1
//   0x0004           DIVIDER    read/write: SCLK half period in device clocks. 4 after reset (80 MHz / (2 x 4) = 10 MHz)
//                                           the smallest is 2 (a smaller value written becomes 2)
//   0x0008           LENGTH/GO  write: N (1 - 512) = exchange N bytes: byte i of the BUFFER goes out and the byte
//                                           that comes in replaces it. Any other N, or a write while busy, is ignored
//                               read:  the last N
//   0x000C           STATUS     read:  bit 0 = busy (wait until 0)
//                                      bit 1 = the attn wire now (1 = the C6 has messages)
//                                      bit 2 = attn_seen: attn went from 0 to 1 since this was last cleared
//                               write: bit 2 = 1 -> clear attn_seen
//   0x1000 - 0x11FF  BUFFER     read/write: 512 bytes as 128 words. Byte 0 is the low byte of the word at 0x1000
//                               (like sd_controller's block). Write the outgoing bytes before GO, read the incoming
//                               ones after. Don't touch it while busy
//
// The wires: SPI mode 0, most significant bit first. SCLK waits low. The controller changes MOSI just after SCLK
// falls (and puts the first bit out before the first rise); the C6 reads MOSI when SCLK rises. The C6 changes MISO
// after a fall. The controller keeps the bit it reads as the MISO level at the END of the high half: with MISO caught
// through 2 flip-flops, that is the level at the rise, even at the fastest divider (2).
// Chip select is not touched by GO: software sets CS, sends one or more exchanges, then clears CS.
//
// THE INTERRUPT LINE (2026-12-08): interrupt = attn_seen AND CONTROL bit 3, one clock later (it is a flip-flop, so the
// line never flickers). It is a LEVEL: it goes up when the C6 raises ATTN (if enabled) and STAYS up until software
// clears attn_seen (STATUS write, bit 2 = 1) or turns the enable off. console_top.v carries it to the CPU's interrupt
// controller (the PLIC). Old programs write CONTROL with bit 3 = 0, so for them nothing changes.

module spi_link (
    input wire clk,
    input wire reset,

    //===== The register port (from the device hub, slot 6) =====
    input wire write,
    input wire read,
    input wire [15:0] offset,
    input wire [31:0] wdata,
    output wire [31:0] rdata,

    //===== The C6's wires =====
    output reg sclk,
    output reg mosi,
    output reg cs_n,
    input wire miso,
    input wire attn,
    output reg c6_reset_n,
    output reg c6_boot,

    //===== To the CPU's interrupt controller: 1 = the C6 has raised ATTN and nobody has cleared attn_seen yet =====
    output reg interrupt,

    //===== 1 while an exchange runs (not used yet) =====
    output wire busy
);

//==================================================================================================================
//  Registers
//==================================================================================================================
localparam CONTROL = 16'h0000, DIVIDER = 16'h0004, LENGTH = 16'h0008, STATUS = 16'h000C;

reg [15:0] divider;
reg [9:0] length;
reg attn_seen;
reg interrupt_enable;

// the wires coming in, through 2 flip-flops each (attn_before is attn one clock older: for the rising edge)
reg miso_s1, miso_s2, attn_s1, attn_s2, attn_before;
always @(posedge clk) begin
    miso_s1 <= miso;
    miso_s2 <= miso_s1;
    attn_s1 <= attn;
    attn_s2 <= attn_s1;
    attn_before <= attn_s2;
end
wire attn_rises = attn_s2 && !attn_before;

//==================================================================================================================
//  The buffer (block RAM, 128 words): one write port, one read port
//==================================================================================================================
reg [31:0] buffer [0:127];

// the CPU's side
wire cpu_buffer = (offset[15:9] == 7'b0001_000);
wire [6:0] cpu_word = offset[8:2];

// the exchange's side (set further down)
reg [8:0] byte_index;
// 1 while the exchange stores a finished byte (STORE state, set further down): the word with the new byte in it
wire engine_writes;
wire [31:0] engine_value;
wire [6:0] engine_word = byte_index[8:2];

always @(posedge clk) begin
    if (engine_writes)
        buffer[engine_word] <= engine_value;
    else if (write && cpu_buffer && !busy)
        buffer[cpu_word] <= wdata;
end

// the read port: the exchange while it runs, the CPU otherwise
reg [31:0] buffer_out;
always @(posedge clk) begin
    buffer_out <= buffer[busy ? engine_word : cpu_word];
end

//==================================================================================================================
//  The exchange: one byte at a time, 8 bits each
//==================================================================================================================
localparam IDLE = 3'd0, FETCH1 = 3'd1, FETCH2 = 3'd2, LOAD = 3'd3, LOW = 3'd4, HIGH = 3'd5, STORE = 3'd6;

reg [2:0] state;
assign busy = (state != IDLE);

// the byte going out (shifts left) and the byte coming in (shifts left, the new bit enters at the bottom)
reg [7:0] tx;
reg [7:0] rx;
reg [2:0] bit_number;
// clocks LEFT in this half period, and "this is its last clock" as a REGISTER (worked out a clock ahead).
// (2026-12-05: before, a counter went up and was compared with DIVIDER - 1 in the same clock the exchange used the
// answer: the pattern that was 15 steps in a row in the I2C controller on the chip. The same half periods, clock for clock.)
reg [15:0] half_left;
reg half_over;
wire [15:0] half_start = divider - 16'd1;

// the byte at byte_index, picked out of the word the buffer shows
reg [7:0] out_byte;
always @(*) begin
    case (byte_index[1:0])
        2'd0: out_byte = buffer_out[7:0];
        2'd1: out_byte = buffer_out[15:8];
        2'd2: out_byte = buffer_out[23:16];
        default: out_byte = buffer_out[31:24];
    endcase
end

// the word with the received byte put in its place
reg [31:0] merged;
always @(*) begin
    merged = buffer_out;
    case (byte_index[1:0])
        2'd0: merged[7:0] = rx;
        2'd1: merged[15:8] = rx;
        2'd2: merged[23:16] = rx;
        default: merged[31:24] = rx;
    endcase
end

assign engine_writes = (state == STORE);
assign engine_value = merged;

wire go = write && offset == LENGTH && !busy && wdata[9:0] != 10'd0 && wdata[31:10] == 22'd0 && wdata[9:0] <= 10'd512;

always @(posedge clk) begin
    if (reset) begin
        state <= IDLE;
        sclk <= 1'b0;
        mosi <= 1'b0;
        byte_index <= 9'd0;
        half_left <= 16'd0;
        half_over <= 1'b0;
        bit_number <= 3'd0;
        tx <= 8'd0;
        rx <= 8'd0;
        length <= 10'd0;
    end else begin
        case (state)
            IDLE: begin
                if (go) begin
                    length <= wdata[9:0];
                    byte_index <= 9'd0;
                    state <= FETCH1;
                end
            end
            // ----- the buffer needs 2 clocks to show the byte (address, then data) -----
            FETCH1: state <= FETCH2;
            FETCH2: state <= LOAD;
            // ----- the byte's first bit goes on MOSI; SCLK stays low for a half period before the first rise -----
            LOAD: begin
                tx <= out_byte;
                mosi <= out_byte[7];
                bit_number <= 3'd0;
                half_left <= half_start;
                half_over <= (divider == 16'd1);
                state <= LOW;
            end
            // ----- SCLK low: at the end of the half it rises -----
            LOW: begin
                if (half_over) begin
                    sclk <= 1'b1;  // RISE
                    half_left <= half_start;
                    half_over <= (divider == 16'd1);
                    state <= HIGH;
                end else begin
                    half_left <= half_left - 16'd1;
                    half_over <= (half_left == 16'd1);
                end
            end
            // ----- SCLK high: at the end of the half it falls, the bit just read is kept, MOSI moves on -----
            HIGH: begin
                if (half_over) begin
                    rx <= {rx[6:0], miso_s2};  // SAMPLE
                    sclk <= 1'b0;
                    half_left <= half_start;
                    half_over <= (divider == 16'd1);
                    tx <= {tx[6:0], 1'b0};
                    mosi <= tx[6];
                    bit_number <= bit_number + 3'd1;
                    state <= (bit_number == 3'd7) ? STORE : LOW;
                end else begin
                    half_left <= half_left - 16'd1;
                    half_over <= (half_left == 16'd1);
                end
            end
            // ----- 8 bits are in: put the byte into the buffer, then the next byte or done -----
            STORE: begin
                if ({1'b0, byte_index} + 10'd1 == length)
                    state <= IDLE;
                else begin
                    byte_index <= byte_index + 9'd1;
                    state <= FETCH1;
                end
            end
            default: state <= IDLE;
        endcase
    end
end

//==================================================================================================================
//  The other registers
//==================================================================================================================
always @(posedge clk) begin
    if (reset) begin
        cs_n <= 1'b1;
        c6_reset_n <= 1'b1;
        c6_boot <= 1'b1;
        divider <= 16'd4;
        interrupt_enable <= 1'b0;
    end else if (write) begin
        if (offset == CONTROL) begin
            cs_n <= !wdata[0];
            c6_reset_n <= wdata[1];
            c6_boot <= wdata[2];
            interrupt_enable <= wdata[3];
        end
        if (offset == DIVIDER)
            divider <= (wdata[15:0] < 16'd2) ? 16'd2 : wdata[15:0];
    end
end

//===== attn_seen: set on a rising edge of attn (a set wins over a clear at the same moment) =====
always @(posedge clk) begin
    if (reset)
        attn_seen <= 1'b0;
    else if (attn_rises)
        attn_seen <= 1'b1;
    else if (write && offset == STATUS && wdata[2])
        attn_seen <= 1'b0;
end

//===== The interrupt line: attn_seen AND the enable, kept in a flip-flop =====
always @(posedge clk) begin
    if (reset)
        interrupt <= 1'b0;
    else
        interrupt <= attn_seen && interrupt_enable;
end

//===== Reads: the answer shows on the clock after read =====
reg [31:0] register_out;
reg reading_buffer;
assign rdata = reading_buffer ? buffer_out : register_out;

always @(posedge clk) begin
    if (read) begin
        reading_buffer <= cpu_buffer;
        case (offset)
            CONTROL: register_out <= {28'd0, interrupt_enable, c6_boot, c6_reset_n, !cs_n};
            DIVIDER: register_out <= {16'd0, divider};
            LENGTH:  register_out <= {22'd0, length};
            STATUS:  register_out <= {29'd0, attn_seen, attn_s2, busy};
            default: register_out <= 32'd0;
        endcase
    end
end

endmodule
