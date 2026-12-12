// debug_strip.v  (TEMPORARY: for bringing up the CPU. NOT IN THE BUILD since 2026-11-12, the CPU runs; kept for later.
// To use it again: add it back to build.tcl and put its instance in console_top in place of the colour registers
// red_late / green_late / blue_late, with its 8 "seen" flags as they were before 2026-11-12 in git.)
// Draws a row of 8 squares in the top-left corner of the picture. Square k is GREEN once flag k is 1, RED while it
// is 0. The flags come from anywhere in the chip (any clock): each is passed through 2 flip-flops into the pixel
// clock first (the safe way for a bit to cross between unrelated clocks).
//
//   square k:  x = 8 + 40k .. 8 + 40k + 31,   y = 8 .. 39   (32 x 32 pixels, 8 pixels apart)

module debug_strip (
    input wire pixel_clk,
    input wire [10:0] x,
    input wire [9:0] y,
    input wire [7:0] flags,                 //from any clock: 1 = "it happened"
    input wire [7:0] red_in, green_in, blue_in,
    output reg [7:0] red_out, green_out, blue_out
);

reg [7:0] flags_s1, flags_s2;               //2 flip-flops: into the pixel clock

//which square (if any) this pixel is in
wire in_row = (y >= 10'd8) && (y < 10'd40);
wire [10:0] dx = x - 11'd8;
wire [2:0] square = dx / 11'd40;
wire in_square = in_row && (x >= 11'd8) && (dx < 11'd320) && ((dx % 11'd40) < 11'd32);

always @(posedge pixel_clk) begin
    flags_s1 <= flags;
    flags_s2 <= flags_s1;
    if (in_square) begin
        red_out   <= flags_s2[square] ? 8'd0   : 8'd255;
        green_out <= flags_s2[square] ? 8'd255 : 8'd0;
        blue_out  <= 8'd0;
    end else begin
        red_out <= red_in;  green_out <= green_in;  blue_out <= blue_in;
    end
end

endmodule
