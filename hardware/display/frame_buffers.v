// frame_buffers.v
// Keeps track of the three frame buffers (triple buffering), so the GPU never draws into the one on the TV.
// Each buffer has one of three jobs:
//   SHOWING  the frame reader is reading it to the TV
//   READY    a finished frame, waiting to be shown (there may be none)
//   DRAWING  the GPU is drawing into it (there may be none)
// The rules:
//   - the frame reader is told to show the READY buffer if there is one, otherwise the SHOWING one again;
//     it takes that up at the top of the picture ("switched"): the ready one becomes the showing one
//   - the GPU may start drawing (draw_ok) when it isn't drawing already; it's given the buffer that is neither
//     showing nor ready
//   - when the GPU finishes, its buffer becomes READY (if an older ready frame was still waiting, the newer one
//     replaces it: the TV always gets the newest finished frame, and the GPU never has to wait for the TV)
// Nothing is ever copied: "swapping" is just telling the frame reader a different start address.

module frame_buffers #(
    parameter [24:0] BUFFER0 = 25'd0,             //where each buffer starts in DDR3, in bursts of 32 bytes
    parameter [24:0] BUFFER1 = 25'd115200,        //  (one frame = 1280 x 720 x 4 bytes = 115,200 bursts)
    parameter [24:0] BUFFER2 = 25'd230400
) (
    input wire clk,                     //the memory side's clock (the frame reader's memory side and the GPU)
    input wire reset,

    //===== The frame reader =====
    output wire [24:0] show_start,      //the buffer to show from the next top of the picture
    input wire switched,                //1 for one tick: the frame reader just took show_start up

    //===== The GPU =====
    output wire draw_ok,                //1 = the GPU may start a frame
    output wire [24:0] draw_start,      //  the buffer it should draw into
    input wire draw_begin,              //1 for one tick: the GPU starts drawing into draw_start
    input wire draw_end,                //1 for one tick: the GPU has finished that frame

    //===== For anyone curious (and the test) =====
    output reg [1:0] showing,           //which buffer (0, 1, 2) is on the TV
    output reg ready_valid,
    output reg [1:0] ready,
    output reg drawing_valid,
    output reg [1:0] drawing
);

function [24:0] start_of(input [1:0] n);
    start_of = (n == 2'd0) ? BUFFER0 : (n == 2'd1) ? BUFFER1 : BUFFER2;
endfunction

//The buffer to show next, and the free one (neither showing nor ready)
wire [1:0] to_show = ready_valid ? ready : showing;
wire [1:0] free = ready_valid ? (2'd3 - showing - ready)            //(0 + 1 + 2 = 3: the one that's left)
                              : ((showing == 2'd0) ? 2'd1 : 2'd0);  //(no ready one: any but the showing one)

assign show_start = start_of(to_show);
assign draw_ok = !drawing_valid;
assign draw_start = start_of(free);

always @(posedge clk) begin
    if (reset) begin
        showing <= 2'd0;
        ready_valid <= 1'b0;
        ready <= 2'd0;
        drawing_valid <= 1'b0;
        drawing <= 2'd0;
    end else begin
        //the TV moves on to the ready buffer (if there is one)
        if (switched) showing <= to_show;

        //the GPU's finished frame becomes the ready one; or the ready one was just taken by the TV
        if (draw_end) begin
            ready <= drawing;
            ready_valid <= 1'b1;
            drawing_valid <= 1'b0;
        end else if (switched)
            ready_valid <= 1'b0;

        //the GPU starts a frame in the free buffer
        if (draw_begin && draw_ok) begin
            drawing <= free;
            drawing_valid <= 1'b1;
        end
    end
end

endmodule
