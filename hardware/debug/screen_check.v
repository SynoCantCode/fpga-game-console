`default_nettype none   //every name must be declared before use
// screen_check.v
// THE SCREEN CHECK (2026-11-12): adds up, row by row, the pixels exactly as they go to the TV (the colour the HDMI
// encoders get), so a test can compare what is REALLY on the screen with the frame the GPU drew. The frame checks
// before this read the frame buffers in DDR3; this sees what the display actually sends (the user: "check the screen
// too because sometimes your code says it's good but it's not").
//
// How: the CPU asks (START). At the next frame's first visible pixel, the next 720 visible rows are summed: each row's
// 1,280 pixels as 24-bit numbers (red << 16 | green << 8 | blue), added up in 32 bits. The 720 sums go into a small
// block RAM; DONE is then set. The CPU reads them back one at a time.
//
// REGISTERS (the CPU's device window, slot 5: 0xE805_0000 + offset):
//   0x00  CONTROL  write: bit 0 = START (clears DONE; the next whole frame is summed)
//   0x04  STATUS   read:  bit 0 = DONE (the 720 sums are ready), bit 1 = waiting for the frame, bit 2 = summing
//   0x08  ROW      write: which row's sum DATA shows (0 .. 719)
//   0x0C  DATA     read:  that row's sum. (Reading answers on the next clock; read it twice and use the second, as
//                         the frame checks' programs do: the first read only gives the RAM its address)
//
// Clocks: the summing runs on the pixel clock; the registers on the device side's clock (clk_100). START and DONE
// cross as toggles through 2 flip-flops each; the RAM has one port on each clock (written only while summing, read
// only once DONE: never both at once).

module screen_check (
    //the picture, as it goes to the HDMI encoders
    input wire pixel_clk,
    input wire pixel_reset,
    input wire visible,              //1 = this tick's colour is a pixel of the picture
    input wire vsync,                //the frame's sync pulse (marks the gap between frames)
    input wire [7:0] red,
    input wire [7:0] green,
    input wire [7:0] blue,

    //the CPU's side (the device hub)
    input wire dev_clk,
    input wire dev_reset,
    input wire reg_write,
    input wire reg_read,
    input wire [4:0] reg_offset,
    input wire [31:0] reg_wdata,
    output reg [31:0] reg_rdata
);

localparam ROWS = 720;

//==================================================================================================================
//  The device side: START out, DONE in, the sums read back
//==================================================================================================================
reg start_flip;                  //flips once per START (crosses to the pixel side)
reg done_flip_s1, done_flip_s2;  //the pixel side's done toggle, through 2 flip-flops
reg done_seen_flip;              //the done toggle as it was at the last START: DONE = (done_flip_s2 != this)
reg [9:0] read_row;
wire [31:0] read_sum;            //the RAM's answer for read_row (one clock after the address)
reg waiting_s1, waiting_s2, summing_s1, summing_s2;   //the pixel side's state, through 2 flip-flops (for STATUS)
wire waiting_p, summing_p;
reg done_flip_p;                 //(the pixel side's state: declared here, before the device side uses it)
reg waiting, summing;

always @(posedge dev_clk) begin
    if (dev_reset) begin
        start_flip <= 1'b0;
        done_seen_flip <= 1'b0;
        done_flip_s1 <= 1'b0;  done_flip_s2 <= 1'b0;
        read_row <= 10'd0;
        reg_rdata <= 32'd0;
        waiting_s1 <= 1'b0;  waiting_s2 <= 1'b0;  summing_s1 <= 1'b0;  summing_s2 <= 1'b0;
    end else begin
        done_flip_s1 <= done_flip_p;  done_flip_s2 <= done_flip_s1;
        waiting_s1 <= waiting_p;      waiting_s2 <= waiting_s1;
        summing_s1 <= summing_p;      summing_s2 <= summing_s1;
        if (reg_write) begin
            case (reg_offset)
                5'h00: if (reg_wdata[0]) begin
                           start_flip <= !start_flip;
                           done_seen_flip <= done_flip_s2;     //DONE goes to 0 until the pixel side flips again
                       end
                5'h08: read_row <= reg_wdata[9:0];
                default: ;
            endcase
        end
        if (reg_read) begin
            case (reg_offset)
                5'h04:   reg_rdata <= {29'd0, summing_s2, waiting_s2, (done_flip_s2 != done_seen_flip)};
                5'h0C:   reg_rdata <= read_sum;
                default: reg_rdata <= 32'd0;
            endcase
        end
    end
end

//==================================================================================================================
//  The pixel side: wait for a frame, sum 720 rows
//==================================================================================================================
reg start_s1, start_s2, start_seen;    //START's toggle, through 2 flip-flops; the last one acted on
assign waiting_p = waiting;
assign summing_p = summing;
reg last_visible, last_vsync;
reg [9:0] row;                   //the row being summed
reg [31:0] sum;                  //this row's sum so far
reg write_now;                   //a row just ended: its sum goes into the RAM
reg [9:0] write_row;
reg [31:0] write_sum;

always @(posedge pixel_clk) begin
    if (pixel_reset) begin
        start_s1 <= 1'b0;  start_s2 <= 1'b0;  start_seen <= 1'b0;
        done_flip_p <= 1'b0;
        waiting <= 1'b0;  summing <= 1'b0;
        last_visible <= 1'b0;  last_vsync <= 1'b0;
        row <= 10'd0;  sum <= 32'd0;
        write_now <= 1'b0;
    end else begin
        start_s1 <= start_flip;  start_s2 <= start_s1;
        last_visible <= visible;
        last_vsync <= vsync;
        write_now <= 1'b0;
        if (start_s2 != start_seen) begin                 //a new START: wait for the gap between frames
            start_seen <= start_s2;
            waiting <= 1'b1;
            summing <= 1'b0;
        end
        if (waiting && vsync && !last_vsync) begin        //the sync pulse: the next visible pixel is row 0's first
            waiting <= 1'b0;
            summing <= 1'b1;
            row <= 10'd0;
            sum <= 32'd0;
        end
        if (summing) begin
            if (visible)
                sum <= sum + {8'd0, red, green, blue};
            if (last_visible && !visible) begin           //a row just ended: keep its sum
                write_now <= 1'b1;
                write_row <= row;
                write_sum <= sum;
                sum <= 32'd0;
                if (row == ROWS - 1) begin
                    summing <= 1'b0;
                    done_flip_p <= !done_flip_p;
                end else
                    row <= row + 10'd1;
            end
        end
    end
end

//==================================================================================================================
//  The 720 sums: a small RAM, written on the pixel clock, read on the device clock
//==================================================================================================================
reg [31:0] sums [0:ROWS-1];
reg [31:0] read_sum_r;
assign read_sum = read_sum_r;
always @(posedge pixel_clk) begin
    if (write_now) sums[write_row] <= write_sum;
end
always @(posedge dev_clk) begin
    read_sum_r <= sums[read_row];
end

endmodule

`default_nettype wire
