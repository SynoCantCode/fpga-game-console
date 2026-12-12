// gpu_tb.v
// The whole GPU on its own: a command list in (fake) DDR3, "go", and it runs.
//   build/cp/memory.hex (from test/picture/make_list.py): a list of 3 frames of the spinning pyramid (matrices,
//   DRAWs of the floor and the pyramid, END FRAMEs) that JUMPs back to its top, and the shapes, stored once.
//   gpu.v (command processor -> projection -> setup -> binning; the back half) + frame_buffers.v (triple buffering) +
//   the real arbiter + the fake DDR3, with a display competing and a pretend TV starting a frame every so often.
// Every frame the GPU finishes is saved (build/cp/frame_NN.hex; test/picture/list_to_png.py compares them with the
// plain drawings). Four frames are drawn: the 4th comes from the list's JUMP back to the top, so it must equal the 1st.
// Checks here: the frames come out in order, into the right buffers, never too fast for the TV; no errors.
// Run it with test/picture/run_gpu_test.sh.
`timescale 1ns / 1ps

module gpu_tb;

    localparam FRAME_BURSTS = 115_200;
    localparam SHELF_BURSTS = 16;
    localparam [24:0] FB0 = 0, FB1 = 115200, FB2 = 230400;
    localparam [24:0] SHELVES_A = 345600, SHELVES_B = 352960;       // 460 shelves x 16 bursts each
`ifdef REFLECT_SETUP
    // (reflections, 2026-11-20: test/reflect/reflect_frame_check.py, with TEXTURE_SETUP too) scenes of ~1,500 triangles
    // in stored shapes (as SHINE_SETUP: room for 3,750 cards a set, the shapes at BIG_START), and the textures above them
    localparam [24:0] CARDS_A = 380000, CARDS_B = 410000;
    localparam BIG_START = 440000, BIG_BURSTS = 60000;
`elsif SHINE_SETUP
    // (shine, 2026-11-18: test/lighting/shine_frame_check.py) scenes of a few thousand triangles: the two sets of
    // cards get room for 3,750 cards each above everything else (the usual room, 600 cards, would run into the list),
    // and the scene's big shapes sit above them (BIG_START; the list's DRAW commands point there)
    localparam [24:0] CARDS_A = 380000, CARDS_B = 410000;
    localparam BIG_START = 440000, BIG_BURSTS = 60000;
`else
    localparam [24:0] CARDS_A = 360320, CARDS_B = 365120;
`endif
    localparam [24:0] LIST_START = 370000;           // (must match make_list.py; after cards B, which ends at 369,920)
`ifdef TEXTURE_SETUP
    // (textures, 2026-11-17: test/texture/textured_frame_check.py) room for the textures after everything else
`ifndef REFLECT_SETUP
    localparam TEX_START = 372000, TEX_BURSTS = 150000, TEX_SLOTS = 16, CARDS_SAVED = 64;
`else
    localparam TEX_START = 500000, TEX_BURSTS = 150000, TEX_SLOTS = 16, CARDS_SAVED = 2000;     // (REFLECT_SETUP)
`endif
    localparam BLOCKS = TEX_START + TEX_BURSTS;
`else
`ifdef SHINE_SETUP
    localparam BLOCKS = BIG_START + BIG_BURSTS;
`else
    localparam BLOCKS = 372000;
`endif
`endif
    localparam TV_TICKS = 200_000;                    // a pretend TV frame (shorter than a real one, to save time)
`ifdef SHINE_SETUP
    localparam FRAMES_TO_DRAW = 17;                   // (shine_frame_check.py's 16 frames + the first again)
`else
    localparam FRAMES_TO_DRAW = 4;
`endif

    // ---- the clocks. TWO_CLOCKS (2026-11-12): the GPU on its own clock, as on the chip (80 MHz: GPU_HALF = 6.25 ns,
    // starting at an odd moment, GPU_START), the memory side (arbiter, fake memory, frame buffers, the TV) on mclk
    // (100 MHz), and the real gpu_clock_crossing between them. Without it, one clock for everything, as before.
    reg clk = 0;                                      // the GPU's clock (and the register accesses')
`ifdef TWO_CLOCKS
`ifndef GPU_HALF
`define GPU_HALF 6.25
`endif
`ifndef GPU_START
`define GPU_START 3.7
`endif
    initial begin #(`GPU_START); forever #(`GPU_HALF) clk = ~clk; end
    reg mclk = 0;
    always #5 mclk = ~mclk;
`define MCLK mclk
`else
    always #5 clk = ~clk;
`define MCLK clk
`endif
    reg reset = 1;

    // ---- the memory image ----
    reg [255:0] image [0:1199];
    reg [31:0] fog_words [0:256];                     // (FOG_SETUP) the fog table's 256 words, then the fog colour
    reg [15:0] lamp_words [0:511];                    // (LAMP_SETUP, 2026-11-15) lamp 0's table, then lamp 1's
    initial $readmemh("build/cp/memory.hex", image);
`ifdef SHINE_SETUP
    // (SHINE_SETUP) the big shapes' bursts from BIG_START (build/cp/shine_shapes.hex), and the words a program writes
    // to SHINE_TABLE (0x34): the 3 kinds' table rows and strengths (build/cp/shine.hex: how many, then the words)
    reg [255:0] big_image [0:BIG_BURSTS-1];
    reg [31:0] shine_words [0:2047];
`endif
`ifdef REFLECT_SETUP
    // (REFLECT_SETUP, 2026-11-20) the scene's stored shapes from BIG_START (build/cp/reflect_shapes.hex)
    reg [255:0] refl_image [0:BIG_BURSTS-1];
    // every triangle projection hands to setup (build/cp/to_setup.txt: "F" when a frame's list begins, then a line a
    // triangle: textured, slot, the 3 corners' u, v, colours), for the check of the reflections' u, v
    integer to_setup;
    initial to_setup = $fopen("build/cp/to_setup.txt", "w");
`ifndef NETLIST
    always @(posedge clk) if (!reset) begin
        if (the_gpu.front_begin) $fdisplay(to_setup, "F");
        if (the_gpu.proj_valid && the_gpu.proj_ready)
            $fdisplay(to_setup, "%h %h %h %h", the_gpu.ptextured, the_gpu.ptexture_slot, the_gpu.puvs, the_gpu.pcolour);
    end
`endif
`endif
`ifdef TEXTURE_SETUP
    // (TEXTURE_SETUP) the textures' bursts as they sit in DDR3 from TEX_START (build/cp/texture.hex), and for each
    // of TEX_SLOTS slots the two register words a program writes: TEXTURE_BASE, then TEXTURE_SLOT (texture_slots.hex)
    reg [255:0] tex_image [0:TEX_BURSTS-1];
    reg [31:0] tex_words [0:2*TEX_SLOTS-1];
    // quads the texture path called "wide" (their texels in more than 2 block columns or rows: must be 0)
    integer wide_quads = 0;
    always @(posedge clk) if (!reset && the_gpu.back_half.texture_error) wide_quads = wide_quads + 1;
`endif
`ifdef BLEND_HOLD
    // (2026-11-19) the other way of mixing a quad right behind one with the same number: blend.v without its one-clock
    // loop, the texture path holding such a quad one clock (gpu_back_half.v's BLEND_DIRECT)
    defparam the_gpu.back_half.BLEND_DIRECT = 0;
`endif

    // (2026-11-19, transparency) what reaches blend.v, for test/blend/blend_frame_check.py: the MIXED quads (blend mode
    // not 0); how many of them came 1, 2, 3, 4 clocks after a quad with the same number that wrote one of their slots
    // (blend.v's forwarding at work in the whole GPU); and tiles swapped while a quad was still inside blend.v (it
    // would be written into the next tile: must never happen)
    integer blend_mixed = 0, blend_swaps = 0, bk;
    integer blend_after [1:4];
    reg [9:0] blend_quad_was [1:4];
    reg [7:0] blend_enable_was [1:4];
    initial for (bk = 1; bk <= 4; bk = bk + 1) begin blend_after[bk] = 0;  blend_quad_was[bk] = 0;  blend_enable_was[bk] = 0; end
`ifndef NETLIST
    always @(posedge clk) if (!reset) begin
        if (the_gpu.back_half.mix.in_enable != 0 && the_gpu.back_half.mix.in_mode != 0) begin
            blend_mixed = blend_mixed + 1;
            for (bk = 1; bk <= 4; bk = bk + 1)
                if (blend_quad_was[bk] == the_gpu.back_half.mix.in_quad
                    && (blend_enable_was[bk] & the_gpu.back_half.mix.in_enable) != 0) blend_after[bk] = blend_after[bk] + 1;
        end
        for (bk = 4; bk > 1; bk = bk - 1) begin
            blend_quad_was[bk] = blend_quad_was[bk - 1];  blend_enable_was[bk] = blend_enable_was[bk - 1];
        end
        blend_quad_was[1] = the_gpu.back_half.mix.in_quad;  blend_enable_was[1] = the_gpu.back_half.mix.in_enable;
        if (the_gpu.back_half.swap && the_gpu.back_half.mix.busy) blend_swaps = blend_swaps + 1;
    end
`endif

    // ---- the frame buffers and a pretend TV ----
    reg tv_frame = 0;                                 // (memory side)
    wire buffer_ok, buffer_begin, buffer_end;          // the GPU's side
    wire [24:0] buffer_start, show_start;
    wire m_buffer_ok, m_buffer_begin, m_buffer_end;    // the keeper's side (the same wires without TWO_CLOCKS)
    wire [24:0] m_buffer_start;
    wire g_tv_frame;                                   // the TV's tick as the GPU sees it
    wire [1:0] showing, ready, drawing;
    wire ready_valid, drawing_valid;
    frame_buffers #(.BUFFER0(FB0), .BUFFER1(FB1), .BUFFER2(FB2)) buffers (
        .clk(`MCLK), .reset(reset), .show_start(show_start), .switched(tv_frame),
        .draw_ok(m_buffer_ok), .draw_start(m_buffer_start), .draw_begin(m_buffer_begin), .draw_end(m_buffer_end),
        .showing(showing), .ready_valid(ready_valid), .ready(ready), .drawing_valid(drawing_valid), .drawing(drawing));

    // ---- the GPU ----
    reg reg_write = 0, reg_read = 0;
    reg [5:0] reg_offset = 0;
    reg [31:0] reg_wdata = 0;
    wire [31:0] reg_rdata;
    wire stopped, front_busy, draw_busy, overflow;
    wire [31:0] dropped_near, dropped_far, dropped_back, dropped_flat, dropped_off;
    wire [16:0] cards_made;
    wire [4:0] req, grant, rd_valid;
    wire [2:0] gpu_cmd;  wire [28:0] gpu_addr;  wire [255:0] gpu_data, rd_data;  wire [31:0] gpu_mask;
    wire g_req, g_grant, g_rd_valid;                   // the GPU's memory door (its side of the crossing)
    wire [2:0] g_cmd;  wire [28:0] g_addr;  wire [255:0] g_data, g_rd_data;  wire [31:0] g_mask;

    gpu #(.SHELF_BURSTS(SHELF_BURSTS), .CARDS_A(CARDS_A), .SHELVES_A(SHELVES_A), .CARDS_B(CARDS_B),
          .SHELVES_B(SHELVES_B)) the_gpu (
        .clk(clk), .reset(reset),
        .reg_write(reg_write), .reg_read(reg_read), .reg_offset(reg_offset), .reg_wdata(reg_wdata),
        .reg_rdata(reg_rdata), .stopped(stopped),
        .buffer_ok(buffer_ok), .buffer_start(buffer_start), .buffer_begin(buffer_begin), .buffer_end(buffer_end),
        .tv_frame(g_tv_frame),
        .front_busy(front_busy), .draw_busy(draw_busy),
        .dropped_near(dropped_near), .dropped_too_far_out(dropped_far), .dropped_back(dropped_back),
        .dropped_flat(dropped_flat), .dropped_off_screen(dropped_off), .cards_made(cards_made), .overflow(overflow),
        .mem_req(g_req), .mem_cmd(g_cmd), .mem_addr(g_addr), .mem_wr_data(g_data), .mem_wr_mask(g_mask),
        .mem_grant(g_grant), .mem_rd_valid(g_rd_valid), .mem_rd_data(g_rd_data));

`ifdef TWO_CLOCKS
    // ---- the real crossing between the GPU's clock and the memory side's ----
    gpu_clock_crossing crossing (
        .gpu_clk(clk), .gpu_reset(reset),
        .g_req(g_req), .g_cmd(g_cmd), .g_addr(g_addr), .g_wr_data(g_data), .g_wr_mask(g_mask),
        .g_grant(g_grant), .g_rd_valid(g_rd_valid), .g_rd_data(g_rd_data),
        .g_buffer_ok(buffer_ok), .g_buffer_start(buffer_start), .g_buffer_begin(buffer_begin), .g_buffer_end(buffer_end),
        .g_tv_frame(g_tv_frame),
        .mem_clk(mclk), .mem_reset(reset),
        .m_req(req[2]), .m_cmd(gpu_cmd), .m_addr(gpu_addr), .m_wr_data(gpu_data), .m_wr_mask(gpu_mask),
        .m_grant(grant[2]), .m_rd_valid(rd_valid[2]), .m_rd_data(rd_data),
        .m_buffer_ok(m_buffer_ok), .m_buffer_start(m_buffer_start), .m_buffer_begin(m_buffer_begin),
        .m_buffer_end(m_buffer_end), .m_tv_frame(tv_frame));
`else
    // ---- one clock: the GPU straight to the arbiter and the keeper ----
    assign req[2] = g_req;  assign gpu_cmd = g_cmd;  assign gpu_addr = g_addr;  assign gpu_data = g_data;
    assign gpu_mask = g_mask;  assign g_grant = grant[2];  assign g_rd_valid = rd_valid[2];  assign g_rd_data = rd_data;
    assign buffer_ok = m_buffer_ok;  assign buffer_start = m_buffer_start;
    assign m_buffer_begin = buffer_begin;  assign m_buffer_end = buffer_end;  assign g_tv_frame = tv_frame;
`endif

    // ---- the arbiter, the fake memory, a display reading at the real pace ----
    wire calibrated, cmd_ready, cmd_en, wr_data_rdy, wr_data_en, wr_data_end, mem_rd_valid;
    wire [2:0] cmd;  wire [28:0] addr;  wire [255:0] wr_data, mem_rd_data;  wire [31:0] wr_data_mask;

    reg display_req = 0;  reg [24:0] display_burst = 0;  integer display_wait = 0;
    always @(posedge `MCLK) begin
        #1;
        if (!reset && calibrated) begin
            if (grant[1]) begin
                display_burst = (display_burst + 1) % FRAME_BURSTS;
                display_req = 0;  display_wait = 13;
            end else if (display_wait > 0) display_wait = display_wait - 1;
            else display_req = 1;
        end
    end
    assign req[0] = 0;  assign req[1] = display_req;  assign req[3] = 0;  assign req[4] = 0;

    memory_arbiter #(.PORTS(5)) arbiter (
        .clk(`MCLK), .reset(reset), .req(req),
        .port_cmd({3'b001, 3'b001, gpu_cmd, 3'b001, 3'b001}),
        .port_addr({29'd0, 29'd0, gpu_addr, {1'b0, show_start + display_burst, 3'b000}, 29'd0}),
        .port_wr_data({256'd0, 256'd0, gpu_data, 256'd0, 256'd0}),
        .port_wr_mask({32'd0, 32'd0, gpu_mask, 32'd0, 32'd0}),
        .grant(grant), .rd_valid(rd_valid), .rd_data(rd_data),
        .cmd_ready(cmd_ready), .cmd_en(cmd_en), .cmd(cmd), .addr(addr), .wr_data_rdy(wr_data_rdy),
        .wr_data_en(wr_data_en), .wr_data_end(wr_data_end), .wr_data(wr_data), .wr_data_mask(wr_data_mask),
        .mem_rd_valid(mem_rd_valid), .mem_rd_data(mem_rd_data));

`ifndef FAKE_SEED
`define FAKE_SEED 16'hACE1
`endif
`ifndef FAKE_STALL_PERIOD
`define FAKE_STALL_PERIOD 0
`endif
`ifndef FAKE_STALL_LEN
`define FAKE_STALL_LEN 0
`endif
`ifndef FAKE_GAPS
`define FAKE_GAPS 0
`endif
`ifndef FAKE_LATENCY
`define FAKE_LATENCY 20
`endif
    fake_memory_controller #(.BLOCKS(BLOCKS), .SEED(`FAKE_SEED), .STALL_PERIOD(`FAKE_STALL_PERIOD),
        .STALL_LEN(`FAKE_STALL_LEN), .ANSWER_GAPS(`FAKE_GAPS), .LATENCY(`FAKE_LATENCY)) memory (
        .clk(`MCLK), .calibrated(calibrated), .cmd_ready(cmd_ready), .cmd_en(cmd_en), .cmd(cmd), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data_en(wr_data_en), .wr_data_end(wr_data_end), .wr_data(wr_data),
        .wr_data_mask(wr_data_mask), .rd_data_valid(mem_rd_valid), .rd_data(mem_rd_data));

    task tick;
        begin @(posedge clk); #1; end
    endtask

    // ---- (2026-11-13) the card buffer between setup and binning: no card may be left in it or lost ----
    // At every "end of frame" to binning: the buffer is empty, and every card put in has been taken out.
    integer cards_in = 0, cards_out = 0, card_buffer_wrong = 0, bin_ends = 0;
`ifdef NETLIST
    //(2026-11-16: on Gowin's netlist of the whole GPU (tools/gpu_netlist_check.py) the names inside the GPU don't exist:
    // the three looks inside, here and below, are skipped; their counts are set so the checks at the end still hold)
    initial begin cards_in = 1; bin_ends = 1; end
`else
    always @(posedge clk) if (!reset) begin
        if (the_gpu.card_valid && the_gpu.card_ready) cards_in = cards_in + 1;
        if (the_gpu.bin_card_valid && the_gpu.bin_card_ready) cards_out = cards_out + 1;
        if (the_gpu.bin_end) begin
            bin_ends = bin_ends + 1;
            if (the_gpu.bin_card_valid || cards_in != cards_out) begin
                if (card_buffer_wrong < 5)
                    $display("  binning told 'end of frame' with a card still in the card buffer (%0d in, %0d out)",
                             cards_in, cards_out);
                card_buffer_wrong = card_buffer_wrong + 1;
            end
        end
    end
`endif

    // ---- (2026-11-13) the speed counters (gpu_perf.v): the testbench counts the same things itself ----
    integer t_on = 0, t_back = 0, t_wo = 0, t_fin = 0, last_back = 0, last_wo = 0, last_fin = 0;
    integer f_on2 = 0, t_front = 0, last_front = 0;
`ifndef NETLIST
    always @(posedge clk) if (!reset) begin
        if (the_gpu.draw_start) begin t_on = 1; t_back = 0; t_wo = 0; t_fin = 0; end
        else if (t_on) begin
            t_back = t_back + 1;
            if (the_gpu.back_half.wo_busy) t_wo = t_wo + 1;
            if (the_gpu.back_half.controller.state == 12) t_fin = t_fin + 1;
            if (the_gpu.draw_done) begin t_on = 0; last_back = t_back; last_wo = t_wo; last_fin = t_fin; end
        end
        if (the_gpu.front_begin) begin f_on2 = 1; t_front = 0; end
        else if (f_on2) begin
            t_front = t_front + 1;
            if (the_gpu.front_done) begin f_on2 = 0; last_front = t_front; end
        end
    end
`endif
    integer perf_wrong = 0;
    reg [31:0] perf_read [0:7];
    task perf_near(input [8*40-1:0] what, input integer got, input integer want, input integer slack);
        if (got > want + slack || got + slack < want) begin
            $display("  FAIL  speed counter %0s: %0d, the testbench counted %0d", what, got, want);
            perf_wrong = perf_wrong + 1;
        end else $display("  ok    speed counter %0s: %0d (testbench %0d)", what, got, want);
    endtask

    // ---- (2026-11-13) projection's 8 copies of "advance" must equal the original on every tick ----
    integer advance_copy_wrong = 0, projection_stalls = 0;
`ifndef NETLIST
    always @(posedge clk) if (!reset) begin
        if (the_gpu.project.advance_c !== {8{the_gpu.project.advance}}) begin
            if (advance_copy_wrong < 5)
                $display("  projection's copies of advance %b, advance %b", the_gpu.project.advance_c, the_gpu.project.advance);
            advance_copy_wrong = advance_copy_wrong + 1;
        end
        if (!the_gpu.project.advance) projection_stalls = projection_stalls + 1;
    end
`endif

    // ---- the pretend TV: a new frame every TV_TICKS clocks ----
    integer tv_count = 0, tv_frames = 0;
    always @(posedge `MCLK) begin
        if (!reset) begin
            tv_count <= (tv_count == TV_TICKS - 1) ? 0 : tv_count + 1;
            tv_frame <= (tv_count == TV_TICKS - 1);
            if (tv_count == TV_TICKS - 1) tv_frames = tv_frames + 1;
        end
    end

    // ---- watch the frames finish: save each one, check the rhythm ----
    integer drawn = 0, too_fast = 0, wrong_buffer = 0, last_start_tv = -1;
    integer cards_of [0:63];                        // each drawn frame's card count (phase 2 tells lists apart by it)
    reg [24:0] buffer_of_drawing;
    // (watched where the frame buffer keeper sees them, on the memory side: a frame is saved when the KEEPER is told
    // it's finished, as on the chip, where the TV may show it from then on. With TWO_CLOCKS that is after the
    // crossing: every pixel must have reached memory by then)
    always @(posedge `MCLK) begin
        if (!reset && m_buffer_begin) begin
            if (tv_frames == last_start_tv) too_fast = too_fast + 1;       // two frames begun within one TV frame
            last_start_tv = tv_frames;
            buffer_of_drawing = m_buffer_start;
            if (m_buffer_start == show_start) wrong_buffer = wrong_buffer + 1;
        end
        if (!reset && m_buffer_end) begin
            if (drawn < FRAMES_TO_DRAW)             // (only the pictured frames are saved and compared)
                $writememh($sformatf("build/cp/frame_%02d.hex", drawn), memory.memory,
                           buffer_of_drawing, buffer_of_drawing + FRAME_BURSTS - 1);
            if (drawn < 64) cards_of[drawn] = cards_made;
            $display("  frame %0d drawn into the buffer at %0d (TV frame %0d): %0d cards", drawn, buffer_of_drawing,
                     tv_frames, cards_made);
            drawn = drawn + 1;
        end
    end

    integer i, first_p2, frames_before, p2_failures = 0;
    task p2_check(input [8*70-1:0] what, input integer got_value, input integer expected);
        if (got_value == expected) $display("  ok    %0s: %0d", what, got_value);
        else begin $display("  FAIL  %0s: got %0d, expected %0d", what, got_value, expected); p2_failures = p2_failures + 1; end
    endtask
    localparam LIST_B = 371300;                     // phase 2's two tiny lists (in bursts, after the shapes; LIST_B and LIST_B + 8)

    initial begin
        $display("gpu test: a command list in DDR3, 'go', and the whole GPU runs on its own");
`ifdef TWO_CLOCKS
        $display("  TWO CLOCKS: the GPU at half-tick %0.3f ns (start %0.2f), the memory side at 100 MHz, the real crossing between", `GPU_HALF, `GPU_START);
`else
        $display("  one clock for everything");
`endif
        @(negedge clk);
        tick; reset = 0;
        wait (calibrated); tick;
        for (i = 0; i < 1200; i = i + 1) memory.memory[LIST_START + i] = image[i];

`ifdef FOG_SETUP
        // (fog, 2026-11-13) the fog table and colour through the registers, as a program would (build/cp/fog.hex)
        $readmemh("build/cp/fog.hex", fog_words);
        for (i = 0; i < 256; i = i + 1) begin
            reg_offset = 6'h24;  reg_wdata = {8'd0, i[7:0], fog_words[i][15:0]};  reg_write = 1;  tick;  reg_write = 0;
        end
        reg_offset = 6'h20;  reg_wdata = fog_words[256];  reg_write = 1;  tick;  reg_write = 0;  tick;
`endif
`ifdef LAMP_SETUP
        // (the lamps, 2026-11-15) both lamps' fade tables through LAMP_TABLE (0x28), as a program would
        // (build/cp/lamps.hex: lamp 0's 256 words, then lamp 1's)
        $readmemh("build/cp/lamps.hex", lamp_words);
        for (i = 0; i < 512; i = i + 1) begin
            reg_offset = 6'h28;  reg_wdata = {7'd0, i[8], i[7:0], lamp_words[i]};  reg_write = 1;  tick;  reg_write = 0;
        end
        tick;
`endif
`ifdef SHINE_SETUP
        // (shine, 2026-11-18) the big shapes into DDR3; then the shine kinds' tables and strengths through SHINE_TABLE
        // (0x34), as a program would write them (while nothing is being drawn)
        $readmemh("build/cp/shine_shapes.hex", big_image);
        for (i = 0; i < BIG_BURSTS; i = i + 1) memory.memory[BIG_START + i] = big_image[i];
        $readmemh("build/cp/shine.hex", shine_words);
        for (i = 1; i <= shine_words[0]; i = i + 1) begin
            reg_offset = 6'h34;  reg_wdata = shine_words[i];  reg_write = 1;  tick;  reg_write = 0;
        end
        tick;
`endif
`ifdef REFLECT_SETUP
        $readmemh("build/cp/reflect_shapes.hex", refl_image);
        for (i = 0; i < BIG_BURSTS; i = i + 1) memory.memory[BIG_START + i] = refl_image[i];
`endif
`ifdef TEXTURE_SETUP
        // (textures, 2026-11-17) the textures into DDR3 as a program would have loaded them; then each slot's
        // description through the registers: TEXTURE_BASE (0x2C), then TEXTURE_SLOT (0x30)
        $readmemh("build/cp/texture.hex", tex_image);
        for (i = 0; i < TEX_BURSTS; i = i + 1) memory.memory[TEX_START + i] = tex_image[i];
        $readmemh("build/cp/texture_slots.hex", tex_words);
        for (i = 0; i < TEX_SLOTS; i = i + 1) begin
            reg_offset = 6'h2C;  reg_wdata = tex_words[2 * i];      reg_write = 1;  tick;  reg_write = 0;  tick;
            reg_offset = 6'h30;  reg_wdata = tex_words[2 * i + 1];  reg_write = 1;  tick;  reg_write = 0;  tick;
        end
`endif
        // ring the doorbell: the list's address in bytes (bursts x 32)
        reg_offset = 5'h00;  reg_wdata = LIST_START * 32;  reg_write = 1;  tick;  reg_write = 0;
        while (drawn < FRAMES_TO_DRAW) tick;
`ifdef TEXTURE_SETUP
        // the cards the front half wrote (both sets: the same list every frame), for the check's model of the back half
        $writememh("build/cp/cards_a.hex", memory.memory, CARDS_A, CARDS_A + 8 * CARDS_SAVED - 1);
        $writememh("build/cp/cards_b.hex", memory.memory, CARDS_B, CARDS_B + 8 * CARDS_SAVED - 1);
        $display("  texture path: %0d wide quads (should be 0)", wide_quads);
`endif
        $display("  blend: %0d mixed quads; a quad with the same number 1 / 2 / 3 / 4 clocks before: %0d / %0d / %0d / %0d; tiles swapped while a quad was in blend.v: %0d",
                 blend_mixed, blend_after[1], blend_after[2], blend_after[3], blend_after[4], blend_swaps);
        if (blend_swaps != 0) $display("FAILED: a tile was swapped while a quad was still in blend.v");

        // read the registers back
        reg_offset = 5'h04;  reg_read = 1;  tick;  reg_read = 0;  tick;
        $display("  FRAMES_DRAWN register: %0d (should be %0d)", reg_rdata, FRAMES_TO_DRAW);
        if (reg_rdata != FRAMES_TO_DRAW) $display("FAILED: the FRAMES_DRAWN register is wrong");
        // the speed counters (PERF 0x1C): choose 0 - 7, read each
        for (i = 0; i < 8; i = i + 1) begin
            reg_offset = 5'h1C;  reg_wdata = i;  reg_write = 1;  tick;  reg_write = 0;  tick;
            reg_read = 1;  tick;  reg_read = 0;  tick;
            perf_read[i] = reg_rdata;
        end
`ifndef NETLIST         //(compared with the test bench's own count from inside the GPU)
        perf_near("0 back half ticks", perf_read[0], last_back, 0);
        perf_near("1 front half ticks", perf_read[1], last_front, 0);
        perf_near("2 tile ends", perf_read[2], last_fin, 2);
        perf_near("6 write-out busy", perf_read[6], last_wo, 2);
`endif
        if (perf_read[7] < perf_read[0] || perf_read[3] > perf_read[0] || perf_read[4] > perf_read[0] || perf_read[5] > perf_read[0]) begin
            $display("  FAIL  speed counters out of order: period %0d, back %0d, shelf wait %0d, hand %0d, no card %0d",
                     perf_read[7], perf_read[0], perf_read[3], perf_read[4], perf_read[5]);
            perf_wrong = perf_wrong + 1;
        end else $display("  ok    period %0d >= back %0d >= shelf wait %0d, hand %0d, no card %0d", perf_read[7], perf_read[0],
                          perf_read[3], perf_read[4], perf_read[5]);
        reg_offset = 5'h00;  reg_read = 1;  tick;  reg_read = 0;  tick;
        $display("  DOORBELL register reads running = %0d (should be 1)", reg_rdata);
        reg_offset = 5'h08;  reg_read = 1;  tick;  reg_read = 0;  tick;
        $display("  ERRORS register: %b (since clipping, 2026-11-18: bit 1 = a triangle was cut at the near limit, bit 2 = at a side limit; neither is an error)", reg_rdata[2:0]);

        // ---- phase 2: the doorbell's queue, SWITCH, and starting again after a STOP ----
        // two tiny lists, each one empty frame: END FRAME, STOP (an empty frame has 0 cards: easy to recognise)
        for (i = 0; i < 2; i = i + 1) begin
            memory.memory[LIST_B + i * 8 + 0] = 256'd0;
            memory.memory[LIST_B + i * 8 + 1] = {4'h3, 252'd0};       // END FRAME (kind 3 in the top 4 bits)
            memory.memory[LIST_B + i * 8 + 2] = 256'd0;
            memory.memory[LIST_B + i * 8 + 3] = {4'hF, 252'd0};       // STOP
        end
        $display("Phase 2: the doorbell's queue, SWITCH, and a STOP:");
        // 1. ring list B while list A runs: it waits in the queue, list A keeps going
        reg_offset = 5'h00;  reg_wdata = LIST_B * 32;  reg_write = 1;  tick;  reg_write = 0;
        reg_offset = 5'h00;  reg_read = 1;  tick;  reg_read = 0;  tick;
        p2_check("DOORBELL reads: running, 1 waiting (binary 0011)", reg_rdata, 3);
        first_p2 = drawn;
        while (drawn < first_p2 + 2) tick;
        p2_check("2 more frames: still list A (cards in the last one > 0)", cards_of[drawn - 1] > 0, 1);
        // 2. SWITCH: at the next END FRAME, list B takes over; it draws its empty frame and stops
        reg_offset = 5'h18;  reg_wdata = 1;  reg_write = 1;  tick;  reg_write = 0;
        first_p2 = drawn;
        while (!(drawn > first_p2 && cards_of[drawn - 1] == 0) && drawn < first_p2 + 4) tick;
        p2_check("after SWITCH: an empty frame (list B) within 3 frames", cards_of[drawn - 1], 0);
        while (!stopped && drawn < first_p2 + 6) tick;
        repeat (2000) tick;
        p2_check("  then list B's STOP: stopped", stopped, 1);
        reg_offset = 5'h18;  reg_read = 1;  tick;  reg_read = 0;  tick;
        p2_check("  SWITCH reads 0 (done)", reg_rdata, 0);
        frames_before = drawn;
        while (drawn == frames_before && tv_frames < 400) tick;    // the frame list B filled gets drawn
        repeat (3 * TV_TICKS) tick;
        frames_before = drawn;
        // 3. ring list C while stopped: ONE ring starts it (no second ring needed)
        reg_offset = 5'h00;  reg_wdata = (LIST_B + 8) * 32;  reg_write = 1;  tick;  reg_write = 0;
        repeat (50) tick;
        p2_check("one ring while stopped: running again", !stopped, 1);
        while (!stopped) tick;
        while (drawn == frames_before && tv_frames < 600) tick;
        p2_check("  list C's frame drawn (empty)", cards_of[drawn - 1], 0);
        p2_check("  and stopped at its STOP", stopped, 1);
        reg_offset = 5'h00;  reg_read = 1;  tick;  reg_read = 0;  tick;
        p2_check("  DOORBELL reads: stopped, nothing waiting", reg_rdata, 0);

        $display("Checks:");
        $display("  phase 2 (queue, SWITCH, STOP) checks wrong: %0d (should be 0)", p2_failures);
        $display("  frames begun twice within one TV frame (too fast): %0d (should be 0)", too_fast);
        $display("  frames drawn into the buffer on the TV: %0d (should be 0)", wrong_buffer);
        $display("  stopped at the end (list C's STOP): %0d (should be 1)", stopped);
        $display("  errors: overflow %0d, handshake mistakes %0d (should be 0)", overflow, memory.protocol_mistakes);
        $display("  card buffer: %0d cards in, %0d out; frame ends with a card left in it: %0d (should be 0; %0d frame ends)",
                 cards_in, cards_out, card_buffer_wrong, bin_ends);
        $display("  ticks where a copy of projection's advance differs: %0d (should be 0; the line stopped %0d ticks)",
                 advance_copy_wrong, projection_stalls);
        if (too_fast == 0 && wrong_buffer == 0 && stopped && p2_failures == 0 && !overflow && memory.protocol_mistakes == 0
            && card_buffer_wrong == 0 && bin_ends > 0 && cards_in > 0 && perf_wrong == 0 && advance_copy_wrong == 0)
            $display("PASSED: every check here is right (the pictures are compared next)");
        else
            $display("FAILED");
`ifdef REFLECT_SETUP
        $fclose(to_setup);
`endif
        $finish;
    end

    initial begin
        #600_000_000;
        $display("  FAIL  stuck: command processor state %0d, frames drawn %0d", the_gpu.commands.state, drawn);
        $finish;
    end

endmodule
