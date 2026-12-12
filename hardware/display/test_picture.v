//test_picture.v
//The display's built-in test picture: 8 color bars with a 1-pixel red border around the edge,
//and a box sliding across the screen (to see the frame rate: it moves the same distance every frame).
//Needs no memory: the color comes straight from where we are on screen (x, y) and where the box is (box_x).

module test_picture (
    input wire [10:0] x,       //which pixel of the row (0 .. 1279 when visible)
    input wire [9:0] y,        //which row (0 .. 719 when visible)
    input wire [10:0] box_x,   //the moving box's left edge (display_top moves it once per frame)
    output reg [7:0] red,
    output reg [7:0] green,
    output reg [7:0] blue
);

localparam WIDTH = 1280;
localparam HEIGHT = 720;
localparam BAR_WIDTH = 160;   //8 bars x 160 = 1280

wire on_border = (x == 0) || (x == WIDTH - 1) || (y == 0) || (y == HEIGHT - 1);
wire [2:0] bar = x / BAR_WIDTH;   //which bar this pixel is in: 0 .. 7

//The moving box: 80 x 80 pixels, in the middle of the screen's height. It shows each bar's colour flipped
//(255 - colour), so it stands out on every bar
localparam BOX_SIZE = 80;
localparam BOX_TOP = 320;
wire in_box = (x >= box_x) && (x < box_x + BOX_SIZE) && (y >= BOX_TOP) && (y < BOX_TOP + BOX_SIZE);

always @(*) begin
    if (on_border) begin
        red = 255; green = 0; blue = 0;          //red border
    end else begin
        case (bar)
            0: begin red = 255; green = 255; blue = 255; end   //white
            1: begin red = 255; green = 255; blue = 0;   end   //yellow
            2: begin red = 0;   green = 255; blue = 255; end   //cyan
            3: begin red = 0;   green = 255; blue = 0;   end   //green
            4: begin red = 255; green = 0;   blue = 255; end   //magenta
            5: begin red = 255; green = 0;   blue = 0;   end   //red
            6: begin red = 0;   green = 0;   blue = 255; end   //blue
            7: begin red = 0;   green = 0;   blue = 0;   end   //black
        endcase
        if (in_box) begin
            red = 255 - red; green = 255 - green; blue = 255 - blue;   //flipped colour
        end
    end
end

endmodule
