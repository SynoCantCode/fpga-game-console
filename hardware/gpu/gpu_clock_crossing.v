// gpu_clock_crossing.v
// THE GPU ON ITS OWN CLOCK (2026-11-11, the user's choice: "option B"): the GPU runs on gpu_clk (88.9 MHz, from
// gpu_pll; one setting there picks it), everything else on the memory side keeps clk_100. Every signal between the two
// passes through this module, and nowhere else. Three kinds of crossing:
//
//  1. MEMORY REQUESTS, GPU -> arbiter: an async FIFO (16 places, 320 bits: command, address, 256 data bits, mask).
//     The GPU side sees "grant" = there is room (from registers), like request_buffer's in_ready. The memory side
//     empties the FIFO into two 2-place request_buffers in a row, the last by the arbiter (register to register, rule 4).
//  2. READ ANSWERS, arbiter -> GPU: an async FIFO (128 places, 256 bits). The memory side can't be told to wait, so
//     the GPU side COUNTS its reads in flight (taken - answered) and stops granting while LIMIT of them are out:
//     the answer FIFO can never overflow. Answers leave it in order, one per GPU clock, from registers.
//  3. THE FRAME BUFFERS: the keeper (frame_buffers.v) stays on clk_100 with the frame reader. A wide value that
//     changes (the buffer to draw into) can't just be sampled from the other clock: caught mid-change, some bits are
//     old and some new. So the GPU side ASKS for a buffer, and the keeper's side answers with one that is then held
//     still:
//       - the GPU side toggles "ask" when it needs a buffer (after its reset, and after each finished frame)
//       - the memory side sees the toggle (2 flip-flops), passes on the finished frame (draw_end) if there was one,
//         reserves the free buffer (draw_begin), copies its start into "held_start" and toggles "answer"
//       - (2026-11-12) the finished frame is passed on only once every request the GPU sent BEFORE it said "finished"
//         has been handed to the arbiter: the toggle takes ~3 ticks, a write in the FIFO can take longer, and the
//         keeper may give a finished buffer to the TV. The GPU side counts the requests it takes and, at "finished",
//         holds that count still (g_end_taken) as it toggles "ask"; the memory side counts what it hands over and
//         copies the held count when it sees the toggle (still for 2+ ticks by then: the same rule as held_start).
//         Requests for the next frame may keep coming meanwhile: only this frame's are waited for
//       - the GPU side sees the answer toggle (2 flip-flops): held_start has been still for 2+ ticks, so it is safe
//         to copy. Now buffer_ok = 1 and buffer_start = that copy, until the command processor starts the frame.
//     And the TV's one-tick "new frame" (tv_frame) crosses as a toggle too, back to a one-tick pulse.
//
// A TOGGLE crossing: a one-tick event on one clock flips a flip-flop; the other clock catches it with 2 flip-flops
// (the first may catch it mid-change, the second has a whole tick to settle) and sees the event when the caught value
// differs from the one before. Works for any two clocks, as long as events are further apart than a few ticks.
//
// Timing file (console.sdc): gpu_clk and clk_100 are asynchronous; paths between them are not timed (only these
// crossings join them).

module gpu_clock_crossing #(
    parameter LIMIT = 112                  //reads in flight at most (the answer FIFO has 128 places)
) (
    //===== The GPU's side (gpu_clk) =====
    input wire gpu_clk,
    input wire gpu_reset,
    input wire g_req,
    input wire [2:0] g_cmd,
    input wire [28:0] g_addr,
    input wire [255:0] g_wr_data,
    input wire [31:0] g_wr_mask,
    output reg g_grant,                    //1 = room: a request offered on this tick is taken
    output reg g_rd_valid,
    output reg [255:0] g_rd_data,
    output reg g_buffer_ok,                //a buffer is reserved for the next frame
    output reg [24:0] g_buffer_start,      //  where it starts (still while g_buffer_ok)
    input wire g_buffer_begin,             //1 for one tick: the GPU starts drawing into it
    input wire g_buffer_end,               //1 for one tick: the GPU finished that frame
    output reg g_tv_frame,                 //1 for one tick: the TV started a frame

    //===== The memory side (clk_100) =====
    input wire mem_clk,
    input wire mem_reset,
    output wire m_req,                     //to the arbiter's GPU port
    output wire [2:0] m_cmd,
    output wire [28:0] m_addr,
    output wire [255:0] m_wr_data,
    output wire [31:0] m_wr_mask,
    input wire m_grant,
    input wire m_rd_valid,                 //the arbiter's answer for the GPU port
    input wire [255:0] m_rd_data,
    input wire m_buffer_ok,                //from frame_buffers
    input wire [24:0] m_buffer_start,
    output reg m_buffer_begin,
    output reg m_buffer_end,
    input wire m_tv_frame                  //from the frame reader ("switched")
);

localparam CMD_READ = 3'b001;
localparam REQ_WIDTH = 3 + 29 + 256 + 32;

//==================================================================================================================
//  1. Memory requests, GPU -> arbiter
//==================================================================================================================
wire req_full;
wire [4:0] req_count;                   //entries in, as the GPU side sees them
wire req_empty;
wire [REQ_WIDTH-1:0] req_out;
wire buffer_room;

//How many reads are out (taken, not yet answered), on the GPU side
reg [7:0] reads_out;
wire take = g_req && g_grant;
wire take_read = take && (g_cmd == CMD_READ);
wire answer_now;                        //an answer leaves the answer FIFO this tick

//(a read is counted a tick after it's taken, from a register: the door's request went straight into this adder, a
//6 ns wire + the add, 2026-11-11. The count is then up to a tick behind: the answer FIFO's spare places cover it)
reg take_read_r;
always @(posedge gpu_clk) begin
    if (gpu_reset) begin
        reads_out <= 8'd0;
        g_grant <= 1'b0;
        take_read_r <= 1'b0;
    end else begin
        take_read_r <= take_read;
        reads_out <= reads_out + take_read_r - answer_now;
        //room, from registers, with 2 places to spare (the count it's worked out from is a tick old)
        g_grant <= (req_count < 5'd13) && (reads_out < LIMIT);
    end
end

//(SMALL: 16 entries belong in LUT memories; as block RAM they took 18 blocks: 2026-11-16)
async_fifo #(.WIDTH(REQ_WIDTH), .ADDR_BITS(4), .SMALL(1)) requests (
    .write_clk(gpu_clk), .write_reset(gpu_reset),
    .write_en(take), .write_data({g_cmd, g_addr, g_wr_data, g_wr_mask}),
    .full(req_full), .write_count(req_count),
    .read_clk(mem_clk), .read_reset(mem_reset),
    .read_en(buffer_room), .read_data(req_out), .empty(req_empty)
);

//TWO 2-place buffers in a row (it takes from the FIFO when it has room): the first can sit by the FIFO, the second by
//the arbiter, and the wire between them runs register to register (timing, 2026-11-11: with one buffer it sat
//between the two, 6.5 ns of wire to the arbiter)
wire mid_valid, mid_room;
wire [REQ_WIDTH-1:0] mid_data;
request_buffer #(.WIDTH(REQ_WIDTH)) by_fifo (
    .clk(mem_clk), .reset(mem_reset),
    .in_valid(!req_empty), .in_data(req_out), .in_ready(buffer_room),
    .out_valid(mid_valid), .out_data(mid_data), .out_ready(mid_room)
);
request_buffer #(.WIDTH(REQ_WIDTH)) by_arbiter (
    .clk(mem_clk), .reset(mem_reset),
    .in_valid(mid_valid), .in_data(mid_data), .in_ready(mid_room),
    .out_valid(m_req), .out_data({m_cmd, m_addr, m_wr_data, m_wr_mask}), .out_ready(m_grant)
);

//==================================================================================================================
//  2. Read answers, arbiter -> GPU
//==================================================================================================================
wire answer_empty;
wire [255:0] answer_out;
assign answer_now = !answer_empty;      //always taken straight away

async_fifo #(.WIDTH(256), .ADDR_BITS(7)) answers (
    .write_clk(mem_clk), .write_reset(mem_reset),
    .write_en(m_rd_valid), .write_data(m_rd_data),
    .full(), .write_count(),
    .read_clk(gpu_clk), .read_reset(gpu_reset),
    .read_en(answer_now), .read_data(answer_out), .empty(answer_empty)
);

always @(posedge gpu_clk) begin
    g_rd_valid <= gpu_reset ? 1'b0 : answer_now;
    g_rd_data <= answer_out;
end

//==================================================================================================================
//  3. The frame buffers, and the TV's frame tick
//==================================================================================================================
//---- The GPU side ----
reg g_ask;                               //toggles: "the frame is done (if one was drawn); give me a buffer"
reg g_asked_once;                        //the first ask, straight after reset
reg [2:0] g_answer_seen;                 //the memory side's answer toggle, caught: [0] may be mid-change
reg [2:0] g_tv_seen;
reg [24:0] g_held_copy;
reg [11:0] g_taken;                      //requests taken from the GPU (counts on; wraps)
reg [11:0] g_end_taken;                  //g_taken when the GPU said "finished" (held still for the memory side)
reg m_tv_toggle;                         //(memory side, below)
reg m_answer;
reg [24:0] m_held_start;

always @(posedge gpu_clk) begin
    if (gpu_reset) begin
        g_ask <= 1'b0;
        g_asked_once <= 1'b0;
        g_buffer_ok <= 1'b0;
        g_tv_frame <= 1'b0;
        g_answer_seen <= 3'd0;
        g_tv_seen <= 3'd0;
        g_taken <= 12'd0;
        g_end_taken <= 12'd0;
    end else begin
        g_taken <= g_taken + take;
        g_answer_seen <= {g_answer_seen[1:0], m_answer};
        g_tv_seen <= {g_tv_seen[1:0], m_tv_toggle};
        g_tv_frame <= g_tv_seen[2] ^ g_tv_seen[1];
        //ask: once after reset, then after every finished frame
        if (!g_asked_once) begin
            g_asked_once <= 1'b1;
            g_ask <= !g_ask;
        end else if (g_buffer_end) begin
            g_ask <= !g_ask;
            g_end_taken <= g_taken + take;       //every request taken up to and including this tick
        end
        //the answer: the reserved buffer's start has been still for 2+ ticks: take it
        if (g_answer_seen[2] ^ g_answer_seen[1]) begin
            g_buffer_ok <= 1'b1;
            g_buffer_start <= m_held_start;
        end else if (g_buffer_begin)
            g_buffer_ok <= 1'b0;
    end
end

//---- The memory side ----
reg [2:0] m_ask_seen;
reg m_drew;                              //a buffer was handed out (so the next ask also means "it's finished")
reg m_need;                              //an ask is waiting for a buffer
reg m_end_waits;                         //a finished frame waits for its last requests to reach the arbiter
reg [11:0] m_delivered;                  //requests handed to the arbiter (counts on; wraps)
reg [11:0] m_end_target;                 //the GPU's count of requests taken when it said "finished"
wire [11:0] m_end_left = m_end_target - m_delivered;      //this frame's requests not yet handed over
wire m_frame_delivered = (m_end_left == 12'd0) || m_end_left[11];   //(none left; the top bit: already past it)

always @(posedge mem_clk) begin
    if (mem_reset) begin
        m_ask_seen <= 3'd0;
        m_drew <= 1'b0;
        m_need <= 1'b0;
        m_answer <= 1'b0;
        m_end_waits <= 1'b0;
        m_delivered <= 12'd0;
        m_buffer_begin <= 1'b0;
        m_buffer_end <= 1'b0;
        m_tv_toggle <= 1'b0;
    end else begin
        m_ask_seen <= {m_ask_seen[1:0], g_ask};
        if (m_req && m_grant) m_delivered <= m_delivered + 1'b1;
        if (m_tv_frame) m_tv_toggle <= !m_tv_toggle;
        m_buffer_begin <= 1'b0;
        m_buffer_end <= 1'b0;
        if (m_ask_seen[2] ^ m_ask_seen[1]) begin
            //a new ask: the buffer handed out last time (if any) holds a finished frame
            if (m_drew) m_end_waits <= 1'b1;
            m_end_target <= g_end_taken;         //(still since the toggle: safe to copy)
            m_need <= 1'b1;
        end else if (m_end_waits) begin
            //pass the finished frame on once all its requests have been handed to the arbiter
            if (m_frame_delivered) begin
                m_buffer_end <= 1'b1;
                m_end_waits <= 1'b0;
            end
        end else if (m_need && m_buffer_ok && !m_buffer_end) begin
            //reserve the free buffer (one tick after any draw_end, so the keeper has moved on)
            m_buffer_begin <= 1'b1;
            m_held_start <= m_buffer_start;
            m_drew <= 1'b1;
            m_need <= 1'b0;
            m_answer <= !m_answer;
        end
    end
end

endmodule
