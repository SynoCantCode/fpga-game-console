// i2c_master.v (2026-12-05)
// I2C bus master, one byte-step at a time. The CPU builds a whole transaction out of steps (START, WRITE a byte,
// READ a byte, STOP) by writing the CONTROL register and waiting for busy to clear. It talks to the two parts on the
// dock's I2C bus: the DS3231 real-time clock (address 0x68) and the MCP23017 I/O expander (0x20).
// This part takes over the two I2C pins from expansion_pins.v.
//
// OPEN DRAIN: this part never drives a wire high. It only pulls SDA / SCL low (sda_pull_low / scl_pull_low = 1) or lets
// the wire go (0); the pull-up resistors on the modules raise a released wire. A part on the bus can hold a wire low too
// (the DS3231 / MCP23017 pull SDA low to answer; a slow part holds SCL low to make the master wait: "clock stretching").
// Both inputs go through 2 flip-flops before use.
//
// The CPU reaches it at 0xE80B_0000 (device slot 11, through hardware/cpu/device_hub.v; slot 11 is only a suggestion):
//
//   offset  name     what
//   0x00    CONTROL  write: start ONE step (ignored while busy, and a code of 0 or 5 - 7 does nothing):
//                      bits 2:0 = 1  START (a repeated start too)
//                                 2  STOP
//                                 3  WRITE the byte in DATA, then record the device's ACK in STATUS bit 1
//                                 4  READ a byte into DATA, then answer it: ACK if bit 3 = 1, NACK if bit 3 = 0
//                      (so a READ that wants more bytes is 0xC, the last READ is 0x4)
//                    read: 0
//   0x04    DATA     read/write: the byte to write / the byte that was read. A write is ignored while busy
//   0x08    STATUS   read:  bit 0 = busy (a step is running)
//                           bit 1 = the last WRITE got NO ack (1 = nack)
//                           bit 2 = bus error: SCL was held low longer than TIMEOUT_CLOCKS. Cleared by the next step
//                           bit 3 = SDA now (the wire, 1 = high)
//                           bit 4 = SCL now
//   0x0C    DIVIDER  read/write: a quarter of one SCL period, in device clocks. SCL = clock / (4 x DIVIDER).
//                    200 after reset = 100 kHz at 80 MHz. 400 kHz = 50. Use 4 or more. Change it only while not busy
//
// A transaction, for example "read 7 bytes starting at register 0 of the DS3231":
//   START, WRITE 0xD0 (0x68 x 2 + write), WRITE 0x00 (the register pointer), START (repeated), WRITE 0xD1 (read),
//   READ with ACK x 6 (CONTROL = 0xC), READ with NACK (CONTROL = 0x4), STOP.
//   After each WRITE look at STATUS bit 1: 1 = nobody answered (a wrong address, or the part is missing).
//
// Timing. One bit takes 4 quarters; SCL is low for 2 of them and high for 2:
//   A: SCL low, SDA is set (SDA only ever changes here, while SCL is low)
//   B: SCL let go, wait until the wire really reads high (stretching), then one quarter. The bit is sampled at its end
//   C: SCL high, one quarter
//   D: SCL pulled low, one quarter
// START = SDA falls while SCL is high. STOP = SDA rises while SCL is high. They are the only times SDA moves while SCL is high.
// A byte is 8 bit-cells plus a 9th cell for the ACK. Every step ends with SCL low (STOP ends with both let go).
// If SCL stays low for TIMEOUT_CLOCKS after being let go, the step ends, STATUS bit 2 is set and both wires are let go.

module i2c_master #(
    // How long to wait for a stretched SCL: 4 ms x 80 MHz = 320,000 clocks
    parameter [31:0] TIMEOUT_CLOCKS = 32'd320000
) (
    input wire clk,
    input wire reset,

    //===== The register port (from the device hub, slot 11) =====
    input wire write,
    input wire read,
    input wire [15:0] offset,
    input wire [31:0] wdata,
    output reg [31:0] rdata,

    //===== The two I2C wires (open drain: 1 = pull the wire low, 0 = let it go) =====
    output reg sda_pull_low,
    output reg scl_pull_low,
    input wire sda_in,
    input wire scl_in
);

//==================================================================================================================
//  Registers and step codes
//==================================================================================================================
localparam CONTROL = 16'h0000, DATA = 16'h0004, STATUS = 16'h0008, DIVIDER = 16'h000C;

localparam CMD_START = 3'd1, CMD_STOP = 3'd2, CMD_WRITE = 3'd3, CMD_READ = 3'd4;

// the states: a step is a few quarters, each one a state
localparam IDLE   = 4'd0;
localparam START1 = 4'd1,  START2 = 4'd2,  START3 = 4'd3,  START4 = 4'd4;   // START: SDA let go, SCL let go, SDA low, SCL low
localparam STOP0  = 4'd12, STOP1  = 4'd5,  STOP2  = 4'd6,  STOP3  = 4'd7;   // STOP: SCL low, SDA low, SCL let go, SDA let go
localparam CELL_A = 4'd8,  CELL_B = 4'd9,  CELL_C = 4'd10, CELL_D = 4'd11;  // one bit of a byte

reg [3:0] state;
wire busy = (state != IDLE);

reg [7:0] data;
reg [15:0] divider;
reg nack;
reg bus_error;

//===== What the current step is =====
reg is_write;          // 1 = the byte step is a WRITE, 0 = a READ
reg ack_wanted;        // for a READ: 1 = answer with ACK
reg [3:0] bit_number;  // 0 - 7 the data bits, 8 the ACK cell
reg [7:0] shifter;     // WRITE: the byte going out, top bit first. READ: the bits coming in

//==================================================================================================================
//  The wires, caught through 2 flip-flops
//==================================================================================================================
reg sda_1, sda_2, scl_1, scl_2;
always @(posedge clk) begin
    if (reset) begin
        sda_1 <= 1'b1; sda_2 <= 1'b1; scl_1 <= 1'b1; scl_2 <= 1'b1;
    end else begin
        sda_1 <= sda_in; sda_2 <= sda_1;
        scl_1 <= scl_in; scl_2 <= scl_1;
    end
end
wire sda_now = sda_2;
wire scl_now = scl_2;

//==================================================================================================================
//  The quarter timer
//==================================================================================================================
//(2026-12-05) The timer counts DOWN from DIVIDER - 1, and "this is the quarter's last clock" is a REGISTER (worked
//out a clock ahead, from the count's next value). Before, the timer counted up and "timer + 1 >= DIVIDER" was compared
//in the same clock the step machine used it: 12 steps of compare + the machine = 15 in a row, -1.14 ns on the chip
//(build H20). The same quarters, clock for clock.
reg [15:0] timer;
reg quarter_over;                        // the timer is at 0: this clock is the quarter's last
wire [15:0] quarter_start = divider - 16'd1;
wire quarter_is_one = (divider <= 16'd1);                 // (a divider of 0 or 1: every clock is a quarter's last)

// the states that let SCL go and then wait for it to really be high
wire waits_for_scl = (state == START2) || (state == STOP2) || (state == CELL_B);
wire stalled = waits_for_scl && !scl_now;

// the quarter is finished and the step may move to its next state
wire advance = quarter_over && !stalled;

//the same idea for the time-out: clocks left counts down while SCL is held low, and "this is the last one" is a register
reg [31:0] stall_left;
reg stall_last;
wire timed_out = stalled && stall_last;

//==================================================================================================================
//  What the SDA wire is during a bit cell
//==================================================================================================================
// WRITE: the data bit (SDA is pulled low for a 0), and in the 9th cell the line is let go so the device can answer.
// READ:  the line is let go for the 8 data bits, and in the 9th cell pulled low if we ACK.
wire cell_sda_low = is_write ? ((bit_number != 4'd8) && !shifter[7])
                             : ((bit_number == 4'd8) && ack_wanted);

//==================================================================================================================
//  The registers (reads: the answer shows on the clock after read)
//==================================================================================================================
always @(posedge clk) begin
    if (read) begin
        case (offset)
            CONTROL: rdata <= 32'd0;
            DATA:    rdata <= {24'd0, data};
            STATUS:  rdata <= {27'd0, scl_now, sda_now, bus_error, nack, busy};
            DIVIDER: rdata <= {16'd0, divider};
            default: rdata <= 32'd0;
        endcase
    end
end

//==================================================================================================================
//  The step machine
//==================================================================================================================
always @(posedge clk) begin
    if (reset) begin
        state <= IDLE;
        data <= 8'd0;
        divider <= 16'd200;
        nack <= 1'b0;
        bus_error <= 1'b0;
        is_write <= 1'b0;
        ack_wanted <= 1'b0;
        bit_number <= 4'd0;
        shifter <= 8'd0;
        timer <= 16'd199;
        quarter_over <= 1'b0;
        stall_left <= TIMEOUT_CLOCKS - 32'd1;
        stall_last <= (TIMEOUT_CLOCKS <= 32'd1);
        sda_pull_low <= 1'b0;
        scl_pull_low <= 1'b0;
    end else begin

        //===== The quarter timer, and the count of how long SCL has been held low =====
        if (stalled || advance) begin
            timer <= quarter_start;                  // a new quarter (or held at its start while SCL is held low)
            quarter_over <= quarter_is_one;
        end else begin
            timer <= timer - 16'd1;
            quarter_over <= (timer == 16'd1);
        end

        if (stalled) begin
            stall_left <= stall_left - 32'd1;
            stall_last <= (stall_left == 32'd1);
        end else begin
            stall_left <= TIMEOUT_CLOCKS - 32'd1;
            stall_last <= (TIMEOUT_CLOCKS <= 32'd1);
        end

        //===== Plain register writes (DATA and DIVIDER) =====
        if (write && offset == DIVIDER) divider <= wdata[15:0];
        if (write && offset == DATA && !busy) data <= wdata[7:0];

        //===== The wires and the next state, for the current state =====
        case (state)

            //----- Resting: a write to CONTROL starts a step -----
            IDLE: begin
                if (write && offset == CONTROL) begin
                    ack_wanted <= wdata[3];
                    bit_number <= 4'd0;
                    shifter <= data;
                    timer <= quarter_start;
                    quarter_over <= quarter_is_one;
                    case (wdata[2:0])
                        CMD_START: begin state <= START1; is_write <= 1'b0; bus_error <= 1'b0; end
                        CMD_STOP:  begin state <= STOP0;  is_write <= 1'b0; bus_error <= 1'b0; end
                        CMD_WRITE: begin state <= CELL_A; is_write <= 1'b1; bus_error <= 1'b0; end
                        CMD_READ:  begin state <= CELL_A; is_write <= 1'b0; bus_error <= 1'b0; end
                        default: ;
                    endcase
                end
            end

            //----- START: let SDA go (SCL is low, or both are already high), let SCL go, pull SDA low, pull SCL low -----
            START1: begin
                sda_pull_low <= 1'b0;
                if (advance) state <= START2;
            end
            START2: begin
                scl_pull_low <= 1'b0;
                if (advance) state <= START3;
            end
            START3: begin
                sda_pull_low <= 1'b1;
                if (advance) state <= START4;
            end
            START4: begin
                scl_pull_low <= 1'b1;
                if (advance) state <= IDLE;
            end

            //----- STOP: pull SCL low (a no-op after a byte; needed on an idle bus), pull SDA low, let SCL go, let SDA go (it rises while SCL is high) -----
            STOP0: begin
                scl_pull_low <= 1'b1;
                if (advance) state <= STOP1;
            end
            STOP1: begin
                sda_pull_low <= 1'b1;
                if (advance) state <= STOP2;
            end
            STOP2: begin
                scl_pull_low <= 1'b0;
                if (advance) state <= STOP3;
            end
            STOP3: begin
                sda_pull_low <= 1'b0;
                if (advance) state <= IDLE;
            end

            //----- One bit: A (SCL low, SDA set), B (SCL let go, sample at its end), C (SCL high), D (SCL pulled low) -----
            CELL_A: begin
                scl_pull_low <= 1'b1;
                sda_pull_low <= cell_sda_low;
                if (advance) state <= CELL_B;
            end
            CELL_B: begin
                scl_pull_low <= 1'b0;
                if (advance) begin
                    // sample the wire now: SCL has been high for a quarter, the middle of the high time
                    if (bit_number == 4'd8) begin
                        if (is_write) nack <= sda_now;    // the device pulled SDA low = ACK
                    end else if (!is_write) begin
                        shifter <= {shifter[6:0], sda_now};
                    end
                    state <= CELL_C;
                end
            end
            CELL_C: begin
                if (advance) state <= CELL_D;
            end
            CELL_D: begin
                scl_pull_low <= 1'b1;
                if (advance) begin
                    if (bit_number == 4'd8) begin
                        if (!is_write) data <= shifter;
                        state <= IDLE;
                    end else begin
                        if (is_write) shifter <= {shifter[6:0], 1'b0};
                        bit_number <= bit_number + 4'd1;
                        state <= CELL_A;
                    end
                end
            end

            default: state <= IDLE;
        endcase

        //===== SCL held low too long: end the step and let both wires go =====
        if (timed_out) begin
            bus_error <= 1'b1;
            state <= IDLE;
            sda_pull_low <= 1'b0;
            scl_pull_low <= 1'b0;
        end
    end
end

endmodule
