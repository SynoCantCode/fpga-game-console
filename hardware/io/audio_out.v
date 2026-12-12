// audio_out.v
// Sound out: the CPU writes finished stereo samples into a buffer; this part sends them to the board's
// PT8211 DAC on 3 wires (I2S), 48,000 samples a second. The DAC drives the 3.5 mm jack (the Pebbles).
// The CPU mixes all sound itself (music + effects); this part only plays the result.
//
// The CPU reaches it at 0xE809_0000 (device slot 9, through hardware/cpu/device_hub.v; slot 5 is the screen check):
//
//   offset           name       what
//   0x0000           CONTROL    read/write: bit 0 = play (1) / silence (0). Turning play on starts at sample 0
//                                          bit 1 = the dock's speaker amp on (1) / off (0), off after reset.
//                                          (2026-12-03: the 3.5 mm jack is quiet with the amp off: Sipeed's
//                                          example keeps it on. Its pin PA_EN is 0 = on: see amp_on below)
//   0x0004           STATUS     read:  bit 0 = which half is playing now (0 or 1)
//                                      bit 1 = half 0 is filled (waiting or playing)
//                                      bit 2 = half 1 is filled
//                               write: bit 0 = 1 -> "I filled half 0", bit 1 = 1 -> "I filled half 1"
//   0x0008           UNDERRUNS  read:  how many halves played silence because they weren't filled in time
//                               write: anything -> back to 0
//   0x2000 - 0x3FFF  BUFFER     write only: 2048 samples, one 32-bit word each: left in bits 31-16, right in 15-0
//                               half 0 = samples 0 - 1023 (0x2000 - 0x2FFF), half 1 = 1024 - 2047 (0x3000 - 0x3FFF)
//
// How the CPU keeps it playing: fill both halves, mark them filled, set play. Then, each time STATUS bit 0 changes
// (every 1024 samples = 21.3 ms), fill the half that is NOT playing and mark it filled.
// When a half finishes playing, its "filled" flag is cleared here. A half that starts without its flag plays
// silence (never old samples) and adds 1 to UNDERRUNS.
//
// The 3 wires, one sample = 32 bit-clock ticks:
//   WS  : low for the 16 left bits, high for the 16 right bits
//   DIN : the bits, top bit first. Changed when BCK falls; the DAC reads it when BCK rises
//   BCK : 48,000 x 32 = 1.536 MHz

module audio_out #(
    // How much to add to the tick counter each clock. When the counter wraps past 2^32, BCK flips.
    // BCK flips 2 x 1.536 MHz = 3,072,000 times a second, so STEP = 3,072,000 x 2^32 / clock speed.
    // For the 80 MHz device clock: 3,072,000 x 4,294,967,296 / 80,000,000 = 164,926,744
    parameter [31:0] STEP = 32'd164926744
) (
    input wire clk,
    input wire reset,

    //===== The register port (from the device hub, slot 9) =====
    input wire write,
    input wire read,
    input wire [15:0] offset,
    input wire [31:0] wdata,
    output reg [31:0] rdata,

    //===== To the DAC =====
    output reg i2s_bck,
    output reg i2s_ws,
    output reg i2s_din,
    //===== To the dock's speaker amp: 1 = on (console_top drives PA_EN = !amp_on: PA_EN low = on) =====
    output reg amp_on,

    //===== To the interrupt controller (wired later) =====
    // 1 = the half that isn't playing still needs filling
    output wire need_samples
);

//==================================================================================================================
//  Registers
//==================================================================================================================
localparam CONTROL = 16'h0000, STATUS = 16'h0004, UNDERRUNS = 16'h0008;

reg play;
// filled[0] = half 0 is filled, filled[1] = half 1
reg [1:0] filled;
reg [31:0] underruns;

// which sample plays next (0 - 2047); its top bit is the half
reg [10:0] position;
wire playing_half = position[10];

// a write to the buffer area: offsets 0x2000 - 0x3FFF
wire buffer_write = write && (offset[15:13] == 3'b001);
wire [10:0] buffer_index = offset[12:2];

// the CPU marking halves filled (from a STATUS write)
wire [1:0] cpu_marks = (write && offset == STATUS) ? wdata[1:0] : 2'b00;

// the sender clearing a half it finished (set below)
reg [1:0] sender_clears;

assign need_samples = play && !filled[!playing_half];

//===== Reads: the answer shows on the clock after read =====
always @(posedge clk) begin
    if (read) begin
        case (offset)
            CONTROL:   rdata <= {30'd0, amp_on, play};
            STATUS:    rdata <= {29'd0, filled, playing_half};
            UNDERRUNS: rdata <= underruns;
            default:   rdata <= 32'd0;
        endcase
    end
end

//===== CONTROL =====
always @(posedge clk) begin
    if (reset) begin
        play <= 1'b0;
        amp_on <= 1'b0;
    end else if (write && offset == CONTROL) begin
        play <= wdata[0];
        amp_on <= wdata[1];
    end
end

//===== The filled flags: the CPU sets them, the sender clears them (a set wins if both happen at once) =====
always @(posedge clk) begin
    if (reset)
        filled <= 2'b00;
    else
        filled <= (filled & ~sender_clears) | cpu_marks;
end

//==================================================================================================================
//  The sample buffer (block RAM): the CPU writes, the sender reads
//==================================================================================================================
reg [31:0] buffer [0:2047];
// the sample at position, read every clock (ready long before it's needed)
reg [31:0] next_sample;

always @(posedge clk) begin
    if (buffer_write)
        buffer[buffer_index] <= wdata;
end

always @(posedge clk) begin
    next_sample <= buffer[position];
end

//==================================================================================================================
//  The bit clock: add STEP every clock, flip BCK when the counter wraps
//==================================================================================================================
reg [31:0] ticks;
// 1 for one clock: BCK is falling now (time to put out the next bit)
reg bck_falls;

// the count plus STEP, one bit wider: the top bit is 1 when it wrapped
wire [32:0] ticks_added = {1'b0, ticks} + {1'b0, STEP};
wire wrapped = ticks_added[32];

always @(posedge clk) begin
    if (reset) begin
        ticks <= 32'd0;
        i2s_bck <= 1'b0;
        bck_falls <= 1'b0;
    end else begin
        ticks <= ticks_added[31:0];
        // BCK flips on each wrap; it's falling if it was high
        if (wrapped)
            i2s_bck <= !i2s_bck;
        bck_falls <= wrapped && i2s_bck;
    end
end

//==================================================================================================================
//  The sender: one bit per BCK fall, a new sample every 32 bits
//==================================================================================================================
// which bit of the sample is on DIN now (0 - 31)
reg [4:0] bit_number;
// the sample being sent, shifted left one bit at a time
reg [31:0] shifter;
// is the half now playing allowed to play (decided at its first sample)
reg half_ok;

// at the start of each sample: is this sample real or silence?
wire half_start = (position[9:0] == 10'd0);
wire half_end = (position[9:0] == 10'd1023);
wire sample_ok = play && (half_start ? filled[playing_half] : half_ok);
wire [31:0] sample_to_send = sample_ok ? next_sample : 32'd0;

always @(posedge clk) begin
    sender_clears <= 2'b00;

    if (reset) begin
        bit_number <= 5'd31;
        shifter <= 32'd0;
        half_ok <= 1'b0;
        position <= 11'd0;
        underruns <= 32'd0;
        i2s_ws <= 1'b0;
        i2s_din <= 1'b0;
    end else begin
        // UNDERRUNS: a write sets it back to 0
        if (write && offset == UNDERRUNS)
            underruns <= 32'd0;

        if (bck_falls) begin
            if (bit_number == 5'd31) begin
                // ----- the next sample starts -----
                bit_number <= 5'd0;
                shifter <= sample_to_send;
                i2s_din <= sample_to_send[31];
                i2s_ws <= 1'b0;

                if (!play) begin
                    // stopped: stay at sample 0
                    position <= 11'd0;
                end else begin
                    if (half_start) begin
                        half_ok <= filled[playing_half];
                        if (!filled[playing_half])
                            underruns <= underruns + 32'd1;
                    end
                    // a half that played finishes: its flag is cleared for the CPU to fill again
                    if (half_end && half_ok)
                        sender_clears[playing_half] <= 1'b1;
                    position <= position + 11'd1;
                end
            end else begin
                // ----- the next bit of this sample -----
                bit_number <= bit_number + 5'd1;
                shifter <= shifter << 1;
                i2s_din <= shifter[30];
                // bits 0 - 15 are left (WS low), 16 - 31 right (WS high)
                i2s_ws <= (bit_number + 5'd1) >= 5'd16;
            end
        end
    end
end

endmodule
