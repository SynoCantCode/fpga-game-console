// device_hub.v
// The CPU's fast device window (0xE800_0000 - 0xE80F_FFFF) -> our devices' registers.
// A store or load to an address there doesn't go to RAM: it lands here ("memory-mapped I/O"). The address picks the
// device and the register:
//      0xE80n_oooo:  n = which device (0 - 15, see docs/reference/MAP.md: 1 display, 2 memory, 3 GPU, ...),
//                    oooo = the register's byte offset inside it
// Registers are 32 bits: use sw / lw (a narrower store writes the whole register).
//
// TWO CLOCKS. The CPU's window runs at 50 MHz (the CPU's own PLL); our devices run at 100 MHz (the memory side's
// clock, from a different PLL). The two are unrelated: a signal that changes in one can be caught halfway through
// changing by the other. So only ONE bit crosses at a time, and the rest waits still in registers:
//
//   step  side      what happens
//   1     50 MHz    the CPU offers an address (its "address phase"); the hub keeps it. Next tick (its "data phase")
//                   it keeps the write data too, and FLIPS the request bit. The CPU is told to wait (hready = 0)
//   2     100 MHz   the request bit's flip passes through 2 flip-flops (the safe way for one bit to cross); then the
//                   hub does the access on the device port: a 1-clock write or read pulse
//   3     100 MHz   (a read: the device answers on the next clock, the hub keeps the answer) the hub FLIPS the done bit
//   4     50 MHz    the done bit's flip passes through 2 flip-flops; the hub gives the CPU the answer and says ready
// By the time either side sees a flip, the address / data / answer next to it has been still for several ticks, so it
// is always read whole. One access takes about 8 ticks of the 50 MHz bus (~160 ns): fine for registers (big data goes
// through DDR3).
//
// The device port (100 MHz side), the same for every device:
//   dev_write / dev_read  1 for one clock: write dev_wdata to (dev_select, dev_offset) / read it
//   dev_rdata             every device's answer (device n at bits n x 32), shown the clock after its dev_read;
//                         a slot with no device answers 0

module device_hub (
    //===== The CPU's window (AHB, 50 MHz) =====
    input wire bus_clk,
    input wire bus_reset,
    input wire hsel,                        //this window is being used
    input wire [31:0] haddr,
    input wire [1:0] htrans,                //bit 1 = a real transfer (NONSEQ / SEQ)
    input wire hwrite,
    input wire [31:0] hwdata,
    output reg [31:0] hrdata,               //(from a FALLING-edge register: see "To the CPU" below)
    output reg hready,                      //0 = the CPU waits (from a FALLING-edge register)
    output wire hresp,                      //0 = okay (we never report errors)

    //===== Our devices (100 MHz) =====
    input wire dev_clk,
    input wire dev_reset,
    output reg dev_write,
    output reg dev_read,
    output reg [3:0] dev_select,            //which device (0 - 15)
    output reg [15:0] dev_offset,           //which register (byte offset)
    output reg [31:0] dev_wdata,
    input wire [16*32-1:0] dev_rdata
);

assign hresp = 1'b0;

//==================================================================================================================
//  The 50 MHz side
//==================================================================================================================
localparam IDLE = 2'd0, DATA = 2'd1, WAIT = 2'd2, FINISH = 2'd3;
reg [1:0] state;
wire ready_now = (state == IDLE) || (state == FINISH);
reg [31:0] answer_now;                      //the read answer, kept (hrdata is its falling-edge copy)

//===== To the CPU: hready and hrdata change on the FALLING edge of bus_clk (2026-11-11) =====
//The CPU block gets its own copy of this 50 MHz clock (its APB_CLK, the same PLL, the same phase) about 2 ns LATER
//than our registers do. Signals that changed just after our rising edge reached it before it had safely let go of
//the old value (a hold failure: -0.66 ns in every build's report). Changing halfway through the tick instead gives
//10 ns of room on both sides, more than any skew here; at each rising edge the CPU sees the same values as before.
always @(negedge bus_clk) begin
    hready <= ready_now;
    hrdata <= answer_now;
end

//What crosses (kept still while the request is out)
reg [19:0] req_addr;                        //the address inside the window
reg req_write;
reg [31:0] req_wdata;
reg req_flip;                               //flips once per access

//The done bit coming back (flipped by the 100 MHz side below), through 2 flip-flops
reg done_flip;
reg done_s1, done_s2;
reg [31:0] answer;                          //from the 100 MHz side (still by the time done is seen)

//A new transfer's address phase: taken on a tick where we're ready and the CPU is using the window
wire new_transfer = ready_now && hsel && htrans[1];

always @(posedge bus_clk) begin
    if (bus_reset) begin
        state <= IDLE;
        req_flip <= 1'b0;
        done_s1 <= 1'b0;
        done_s2 <= 1'b0;
    end else begin
        done_s1 <= done_flip;
        done_s2 <= done_s1;
        case (state)
            IDLE, FINISH: begin
                if (new_transfer) begin
                    req_addr <= haddr[19:0];
                    req_write <= hwrite;
                    state <= DATA;
                end else
                    state <= IDLE;
            end
            DATA: begin
                //the data phase: a write's data is on hwdata now (and stays while hready = 0)
                req_wdata <= hwdata;
                req_flip <= !req_flip;      //off it goes
                state <= WAIT;
            end
            WAIT: begin
                if (done_s2 == req_flip) begin
                    answer_now <= answer;   //(a write's answer is just 0)
                    state <= FINISH;        //hready = 1 for this tick: the transfer is complete
                end
            end
        endcase
    end
end

//==================================================================================================================
//  The 100 MHz side
//==================================================================================================================
reg req_s1, req_s2, req_seen;               //the request bit, through 2 flip-flops, and the last one handled
reg reading;                                //a read was sent last clock
//(2026-12-05) the answer is taken 3 clocks after the read, not 1: a device far from the hub answers through
//device_relay.v (one clock out, one clock back). Every device keeps its answer still until its next read, so the
//near ones are simply read a little later (25 ns more on a read; an access takes ~160 ns anyway).
reg reading_2, reading_3;
wire new_request = (req_s2 != req_seen);

always @(posedge dev_clk) begin
    if (dev_reset) begin
        req_s1 <= 1'b0;
        req_s2 <= 1'b0;
        req_seen <= 1'b0;
        done_flip <= 1'b0;
        dev_write <= 1'b0;
        dev_read <= 1'b0;
        reading <= 1'b0;
        reading_2 <= 1'b0;
        reading_3 <= 1'b0;
    end else begin
        req_s1 <= req_flip;
        req_s2 <= req_s1;
        dev_write <= 1'b0;
        dev_read <= 1'b0;
        reading <= 1'b0;

        if (new_request) begin
            req_seen <= req_s2;
            dev_select <= req_addr[19:16];
            dev_offset <= req_addr[15:0];
            dev_wdata <= req_wdata;
            if (req_write) begin
                dev_write <= 1'b1;
                answer <= 32'd0;
                done_flip <= !done_flip;        //a write is done once it's sent
            end else begin
                dev_read <= 1'b1;
            end
        end
        //a read: a near device answers the clock after dev_read, a far one (through a relay) 2 clocks after that
        if (dev_read) reading <= 1'b1;
        reading_2 <= reading;
        reading_3 <= reading_2;
        if (reading_3) begin
            answer <= dev_rdata[dev_select * 32 +: 32];
            done_flip <= !done_flip;
        end
    end
end

endmodule
