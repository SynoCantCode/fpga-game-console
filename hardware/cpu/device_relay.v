// device_relay.v (2026-12-05)
// One row of flip-flops each way between the device hub and a device that sits FAR from it on the chip.
// The devices on the expansion pins (the pins part, SD controller B, the C6 link, I2C) are placed by their pins, in the
// chip's corners; the hub sits by the CPU's side of the GPU. Without this, a read had to go hub -> across the chip ->
// the device's pick -> its answer register in ONE clock, and a write's strobe and data the same way (builds H19, H20:
// -1.2 ns hub -> pins, -0.5 ns hub -> SD controller B). With it, each long wire runs from a flip-flop to a flip-flop
// with nothing else on it (timing rule 4: registers at every part boundary).
//
//   hub side:    write / read (already decoded for this device's slot), offset, wdata  ->  one clock later at the device
//   device side: its rdata  ->  one clock later at the hub
// A write lands one clock later (nothing waits for it). A read's answer is back two clocks later than from a device
// right beside the hub: the hub samples every answer 3 clocks after the read (device_hub.v), which covers both kinds;
// every device keeps its answer still until its next read.

module device_relay (
    input wire clk,
    input wire reset,

    //The hub's side
    input wire write,
    input wire read,
    input wire [15:0] offset,
    input wire [31:0] wdata,
    output reg [31:0] rdata,

    //The device's side
    output reg far_write,
    output reg far_read,
    output reg [15:0] far_offset,
    output reg [31:0] far_wdata,
    input wire [31:0] far_rdata
);

always @(posedge clk) begin
    if (reset) begin
        far_write <= 1'b0;
        far_read <= 1'b0;
    end else begin
        far_write <= write;
        far_read <= read;
    end
    far_offset <= offset;
    far_wdata <= wdata;
    rdata <= far_rdata;
end

endmodule
