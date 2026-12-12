// expansion_pins.v (2026-12-05)
// EVERY EXPANSION PIN, UNDER THE CPU'S CONTROL. The dock's two PMOD sockets (J9, J8) and its independent 2x20
// header J13 give 54 FPGA pins. This part makes each one a plain pin the software can use: read its level, or drive
// it high or low. After reset every pin is an INPUT (nothing is driven until a program asks), and the pin file gives
// each a weak pull-up, so a pin with nothing on it reads 1.
// The real controllers (the 4-bit SD card, the C6 link, I2C) will take their pins over from this part when they are
// built; until then software can already test the wiring and talk slowly to simple parts (I2C, the fan switch).
// (J14 is not here: its pins are the same wires as the PMOD pins and the camera's; docs/hardware/wiring/.)
//
// The CPU reaches it at 0xE80A_0000 (device slot 10, through hardware/cpu/device_hub.v):
//
//   offset  name    what (bit n = pin n, the table below; pins 0 - 31 in the A registers, 32 - 53 in the B ones)
//   0x00    IN_A    read: the level on pins 0 - 31 right now (1 = high). Caught through 3 flip-flops
//   0x04    IN_B    read: pins 32 - 53 (bits 0 - 21)
//   0x10    OUT_A   read/write: the level a pin drives when it is an output
//   0x14    OUT_B
//   0x20    DIR_A   read/write: 1 = the pin is an OUTPUT (drives OUT), 0 = an input (not driven). 0 after reset
//   0x24    DIR_B
//   0x30    OWNER   read/write: which pins a hardware CONTROLLER has taken over from this part (0 after reset:
//                   none). While a bit is 1, that controller drives its pins and OUT / DIR do nothing on them;
//                   IN still shows them.   bit 0 = SD controller B: pins 0 - 5 (J9: CLK, CMD, DAT0 - DAT3)
//                                          bit 1 = the C6 link: pins 8 - 14 (J8: SCLK, MOSI, MISO, CS, ATTN, RESET, BOOT)
//                                          bit 2 = the I2C controller: pins 16, 17 (J13 pins 1, 2: SDA, SCL)
//                   (the switching itself is in console_top.v, next to the pins)
//
// The pins (n = the bit; "J9 11" = PMOD 0 socket, pin 11):
//   n  0 - 7    J9 (PMOD 0) IO0 - IO7 = socket pins 11, 12, 9, 10, 7, 8, 5, 6
//   n  8 - 15   J8 (PMOD 1) IO0 - IO7 = socket pins 11, 12, 9, 10, 7, 8, 5, 6
//   n 16 - 25   J13 pins 1 - 10
//   n 26 - 53   J13 pins 13 - 40       (J13 pin 11 is 5 V and pin 12 is GND: no FPGA pin)
// So J13 pin p is bit 15 + p for p = 1 - 10, and bit 13 + p for p = 13 - 40.
//
// I2C from software ("open drain"): keep OUT = 0 and use DIR: DIR 1 pulls the wire low, DIR 0 lets the pull-up
// raise it. A part can then hold the wire low too, and nobody ever drives it high against anybody.

module expansion_pins #(
    parameter PINS = 54
) (
    input wire clk,
    input wire reset,

    //The device port (from the hub)
    input wire write,                        //1 for one clock: write wdata to the register at offset
    input wire read,                         //1 for one clock: rdata shows the register at offset on the next clock
    input wire [15:0] offset,
    input wire [31:0] wdata,
    output reg [31:0] rdata,

    //The pins (the tristate buffers are in console_top.v: pin n = drive[n] ? level[n] : not driven)
    input wire [PINS-1:0] pin_in,            //what is on each pin
    output reg [PINS-1:0] pin_level,         //OUT
    output reg [PINS-1:0] pin_drive,         //DIR
    output reg [2:0] owner                   //OWNER: 1 = that controller has its pins (console_top.v switches them)
);

localparam IN_A = 16'h0000, IN_B = 16'h0004;
localparam OUT_A = 16'h0010, OUT_B = 16'h0014;
localparam DIR_A = 16'h0020, DIR_B = 16'h0024;
localparam OWNER = 16'h0030;

//===== The inputs, caught: a pin can change at any moment, unrelated to our clock. The first flip-flop may catch
//it mid-change; the second has a whole clock to settle, so the CPU only ever reads a clean 0 or 1 =====
//(2026-12-05) and a THIRD flip-flop, "near": the pins sit at opposite corners of the chip (the PMODs bottom right, J13
//at the top) and the CPU's read picks among all 54. With 2 flip-flops (both kept by their pins) the long wires AND the
//pick shared one clock: -1.2 ns on the chip (build H20). Now the long wire runs flip-flop to flip-flop with nothing
//else on it, and the pick starts from "near". (A pin's change is seen one clock, 12.5 ns, later.)
reg [PINS-1:0] caught, steady, near;

always @(posedge clk) begin
    caught <= pin_in;
    steady <= caught;
    near <= steady;
end

//===== The registers: written by the CPU =====
always @(posedge clk) begin
    if (reset) begin
        pin_level <= {PINS{1'b0}};
        pin_drive <= {PINS{1'b0}};
        owner <= 3'd0;
    end else if (write) begin
        case (offset)
            OUT_A: pin_level[31:0] <= wdata;
            OUT_B: pin_level[PINS-1:32] <= wdata[PINS-33:0];
            DIR_A: pin_drive[31:0] <= wdata;
            DIR_B: pin_drive[PINS-1:32] <= wdata[PINS-33:0];
            OWNER: owner <= wdata[2:0];
            default: ;
        endcase
    end
end

//===== The registers: read by the CPU (the answer is ready the clock after the read) =====
always @(posedge clk) begin
    if (read) begin
        case (offset)
            IN_A:    rdata <= near[31:0];
            IN_B:    rdata <= {{(64-PINS){1'b0}}, near[PINS-1:32]};
            OUT_A:   rdata <= pin_level[31:0];
            OUT_B:   rdata <= {{(64-PINS){1'b0}}, pin_level[PINS-1:32]};
            DIR_A:   rdata <= pin_drive[31:0];
            DIR_B:   rdata <= {{(64-PINS){1'b0}}, pin_drive[PINS-1:32]};
            OWNER:   rdata <= {29'd0, owner};
            default: rdata <= 32'd0;
        endcase
    end
end

endmodule
