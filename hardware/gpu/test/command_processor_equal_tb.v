// command_processor_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE COMMAND PROCESSOR THE SAME CIRCUIT AS THE VERILOG? The plain Verilog command_processor and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (all 32: the list and switch handshakes, the memory request, the matrix, triangle, lights and lamps handed on, the frame's starts and ends).
// This file is command_processor_tb.v with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// That bench is short (2 lists, 31 events, under 500 clocks), so MORE STIMULUS follows it here, for the compare
// alone: see "fuzz" at the end (120,000 clocks: SWITCH, no buffer free, resets, damaged and random lists).
// The list places are the bench's (CARDS_A 100 ..: Gowin synthesizes a copy with those defaults).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
// command_processor_tb.v (2026-11-15)
// The command processor's OWN test (until now it was only tested inside the whole GPU). Two command lists in a pretend
// memory (test/make_cp_vectors.py: every kind of command; triangles with and without UV records, in the list and in
// stored shapes; TEXTURE on / off; a JUMP; shapes of 1 and 0 triangles; two frames; a second list rung after the first
// stops), and the exact things the processor must hand on, in order. The pretend memory grants at random and answers
// after a random wait (in order); the pretend projection takes each thing after a random wait. Checks:
//   1. every MATRIX, TRIANGLE (corners, colours, switches, lit, fogged, normals), SUN LIGHTS, LAMPS, END FRAME and STOP
//      comes out once, in order, with exactly the list's numbers
//   2. a triangle is TEXTURED only with a UV record AND a texture on; then its slot and its 6 u, v numbers are right;
//      a shape's UV records are skipped when no texture is on
//   3. the frame rhythm: one draw per END FRAME (3), a new front-half frame after each (4 with the first)
// Run it with run_tests.sh in this folder (it runs twice, with different random waits).
`timescale 1ns / 1ps

module command_processor_equal_tb;
    parameter SEED = 1;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    // ---- the processor ----
    reg list_waiting = 0;  reg [24:0] next_list = 0;  wire list_taken;
    wire switch_done, stopped;
    wire mem_req;  wire [2:0] mem_cmd;  wire [28:0] mem_addr;
    reg mem_grant = 0, mem_rd_valid = 0;  reg [255:0] mem_rd_data = 0;
    wire matrix_valid, tri_valid, lights_valid, lamps_valid;
    reg matrix_ready = 0, tri_ready = 0, lights_ready = 0, lamps_ready = 0;
    reg reflect_ready = 0;                   //(2026-11-20) REFLECT SETUP's handshake
    wire reflect_valid;
    wire [1:0] reflect;                      //(2026-11-20) the triangle's reflect kind
    wire [415:0] matrix;  wire [287:0] corners;  wire [95:0] colour;  wire [3:0] switches;  wire [1:0] blend;  wire [89:0] normals;
    wire lit, fogged, textured;  wire [7:0] texture_slot;  wire [191:0] uvs;
    wire [1:0] shine;                  //(2026-11-18) the triangle's shine kind
    wire [311:0] lights;  wire [255:0] lamps;
    wire front_begin, front_end, draw_start, buffer_begin, buffer_end;
    wire [24:0] front_cards, front_shelves, draw_cards, draw_shelves, frame_buffer;
    reg front_done = 0, draw_done = 0, draw_busy = 0, tv_frame = 0;

    // (2026-11-17, the equal bench) after the bench's own lists, MORE STIMULUS for the compare alone (fuzz 1 - 3, see
    // the end): SWITCH wanted, no buffer free, resets in the middle of a list, damaged and random list data
    reg switch_wanted = 0, buffer_ok = 1;
    reg [24:0] buffer_start = 25'd777;
    integer fuzz = 0;

    command_processor #(.CARDS_A(25'd100), .SHELVES_A(25'd200), .CARDS_B(25'd300), .SHELVES_B(25'd400)) cp (
        .clk(clk), .reset(reset),
        .list_waiting(list_waiting), .next_list(next_list), .list_taken(list_taken),
        .switch_wanted(switch_wanted), .switch_done(switch_done), .stopped(stopped),
        .mem_req(mem_req), .mem_cmd(mem_cmd), .mem_addr(mem_addr), .mem_grant(mem_grant),
        .mem_rd_valid(mem_rd_valid), .mem_rd_data(mem_rd_data),
        .matrix_valid(matrix_valid), .matrix_ready(matrix_ready), .matrix(matrix),
        .tri_valid(tri_valid), .tri_ready(tri_ready), .corners(corners), .colour(colour), .switches(switches), .blend(blend),
        .normals(normals), .lit(lit), .shine(shine), .fogged(fogged), .textured(textured), .texture_slot(texture_slot), .uvs(uvs),
        .lights_valid(lights_valid), .lights_ready(lights_ready), .lights(lights),
        .lamps_valid(lamps_valid), .lamps_ready(lamps_ready), .lamps(lamps),
        .reflect(reflect), .reflect_valid(reflect_valid), .reflect_ready(reflect_ready),
        .front_begin(front_begin), .front_cards(front_cards), .front_shelves(front_shelves),
        .front_end(front_end), .front_done(front_done),
        .draw_start(draw_start), .draw_cards(draw_cards), .draw_shelves(draw_shelves), .frame_buffer(frame_buffer),
        .draw_done(draw_done), .draw_busy(draw_busy),
        .buffer_ok(buffer_ok), .buffer_start(buffer_start), .buffer_begin(buffer_begin), .buffer_end(buffer_end),
        .tv_frame(tv_frame));

    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire  n_list_taken;
    wire  n_switch_done;
    wire  n_stopped;
    wire  n_mem_req;
    wire [2:0] n_mem_cmd;
    wire [28:0] n_mem_addr;
    wire  n_matrix_valid;
    wire [415:0] n_matrix;
    wire  n_tri_valid;
    wire [287:0] n_corners;
    wire [95:0] n_colour;
    wire [3:0] n_switches;
    wire [1:0] n_blend;
    wire [89:0] n_normals;
    wire  n_lit;
    wire [1:0] n_shine;
    wire  n_fogged;
    wire  n_textured;
    wire [7:0] n_texture_slot;
    wire [191:0] n_uvs;
    wire  n_lights_valid;
    wire [311:0] n_lights;
    wire  n_lamps_valid;
    wire [1:0] n_reflect;
    wire  n_reflect_valid;
    wire [255:0] n_lamps;
    wire  n_front_begin;
    wire [24:0] n_front_cards;
    wire [24:0] n_front_shelves;
    wire  n_front_end;
    wire  n_draw_start;
    wire [24:0] n_draw_cards;
    wire [24:0] n_draw_shelves;
    wire [24:0] n_frame_buffer;
    wire  n_buffer_begin;
    wire  n_buffer_end;
    command_processor_net cp_net (.clk(clk), .reset(reset), .list_waiting(list_waiting), .next_list(next_list),
        .list_taken(n_list_taken), .switch_wanted(switch_wanted), .switch_done(n_switch_done), .stopped(n_stopped),
        .mem_req(n_mem_req), .mem_cmd(n_mem_cmd), .mem_addr(n_mem_addr), .mem_grant(mem_grant),
        .mem_rd_valid(mem_rd_valid), .mem_rd_data(mem_rd_data), .matrix_valid(n_matrix_valid),
        .matrix_ready(matrix_ready), .matrix(n_matrix), .tri_valid(n_tri_valid), .tri_ready(tri_ready),
        .corners(n_corners), .colour(n_colour), .switches(n_switches), .blend(n_blend), .normals(n_normals), .lit(n_lit), .shine(n_shine),
        .fogged(n_fogged), .textured(n_textured), .texture_slot(n_texture_slot), .uvs(n_uvs),
        .lights_valid(n_lights_valid), .lights_ready(lights_ready), .lights(n_lights), .lamps_valid(n_lamps_valid),
        .lamps_ready(lamps_ready), .lamps(n_lamps), .front_begin(n_front_begin), .front_cards(n_front_cards),
        .reflect(n_reflect), .reflect_valid(n_reflect_valid), .reflect_ready(reflect_ready),
        .front_shelves(n_front_shelves), .front_end(n_front_end), .front_done(front_done), .draw_start(n_draw_start),
        .draw_cards(n_draw_cards), .draw_shelves(n_draw_shelves), .frame_buffer(n_frame_buffer),
        .draw_done(draw_done), .draw_busy(draw_busy), .buffer_ok(buffer_ok), .buffer_start(buffer_start),
        .buffer_begin(n_buffer_begin), .buffer_end(n_buffer_end), .tv_frame(tv_frame));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    // Two outputs are compared only once they mean something:
    //   stopped: from the clock after the first one with reset = 1 on (it has no value before; the chip starts it at 1, a simulator at 0)
    //   draw_cards, draw_shelves: from the first draw_start on. FOUND 2026-11-17: before it the Verilog holds 0 and
    //   the netlist the bits that CARDS_A and CARDS_B (SHELVES_A and _B) share (here 0x24 and 0x80): those register
    //   bits are only ever loaded with a 1, so Gowin made them a plain 1. Nobody reads them before draw_start (the
    //   tile controller takes them with frame_start).
    reg reset_seen = 0, drawn = 0;
    always @(posedge clk) begin
        equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (draw_start) drawn = 1;
        if (list_taken !== n_list_taken) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, list_taken: Verilog %h, netlist %h", $time, list_taken, n_list_taken);
        end
        if (switch_done !== n_switch_done) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, switch_done: Verilog %h, netlist %h", $time, switch_done, n_switch_done);
        end
        if (reset_seen && stopped !== n_stopped) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, stopped: Verilog %h, netlist %h", $time, stopped, n_stopped);
        end
        if (mem_req !== n_mem_req) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, mem_req: Verilog %h, netlist %h", $time, mem_req, n_mem_req);
        end
        if (mem_cmd !== n_mem_cmd) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, mem_cmd: Verilog %h, netlist %h", $time, mem_cmd, n_mem_cmd);
        end
        if (mem_addr !== n_mem_addr) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, mem_addr: Verilog %h, netlist %h", $time, mem_addr, n_mem_addr);
        end
        if (matrix_valid !== n_matrix_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, matrix_valid: Verilog %h, netlist %h", $time, matrix_valid, n_matrix_valid);
        end
        if (matrix !== n_matrix) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, matrix: Verilog %h, netlist %h", $time, matrix, n_matrix);
        end
        if (tri_valid !== n_tri_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, tri_valid: Verilog %h, netlist %h", $time, tri_valid, n_tri_valid);
        end
        if (corners !== n_corners) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, corners: Verilog %h, netlist %h", $time, corners, n_corners);
        end
        if (colour !== n_colour) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, colour: Verilog %h, netlist %h", $time, colour, n_colour);
        end
        if (switches !== n_switches) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, switches: Verilog %h, netlist %h", $time, switches, n_switches);
        end
        if (blend !== n_blend) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, blend: Verilog %h, netlist %h", $time, blend, n_blend);
        end
        if (normals !== n_normals) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, normals: Verilog %h, netlist %h", $time, normals, n_normals);
        end
        if (shine !== n_shine) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, shine: Verilog %h, netlist %h", $time, shine, n_shine);
        end
        if (lit !== n_lit) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, lit: Verilog %h, netlist %h", $time, lit, n_lit);
        end
        if (fogged !== n_fogged) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, fogged: Verilog %h, netlist %h", $time, fogged, n_fogged);
        end
        if (textured !== n_textured) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, textured: Verilog %h, netlist %h", $time, textured, n_textured);
        end
        if (texture_slot !== n_texture_slot) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, texture_slot: Verilog %h, netlist %h", $time, texture_slot, n_texture_slot);
        end
        if (uvs !== n_uvs) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, uvs: Verilog %h, netlist %h", $time, uvs, n_uvs);
        end
        if (lights_valid !== n_lights_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, lights_valid: Verilog %h, netlist %h", $time, lights_valid, n_lights_valid);
        end
        if (lights !== n_lights) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, lights: Verilog %h, netlist %h", $time, lights, n_lights);
        end
        if (reflect !== n_reflect) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, reflect: Verilog %h, netlist %h", $time, reflect, n_reflect);
        end
        if (reflect_valid !== n_reflect_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, reflect_valid: Verilog %h, netlist %h", $time, reflect_valid, n_reflect_valid);
        end
        if (lamps_valid !== n_lamps_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, lamps_valid: Verilog %h, netlist %h", $time, lamps_valid, n_lamps_valid);
        end
        if (lamps !== n_lamps) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, lamps: Verilog %h, netlist %h", $time, lamps, n_lamps);
        end
        if (front_begin !== n_front_begin) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, front_begin: Verilog %h, netlist %h", $time, front_begin, n_front_begin);
        end
        if (front_cards !== n_front_cards) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, front_cards: Verilog %h, netlist %h", $time, front_cards, n_front_cards);
        end
        if (front_shelves !== n_front_shelves) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, front_shelves: Verilog %h, netlist %h", $time, front_shelves, n_front_shelves);
        end
        if (front_end !== n_front_end) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, front_end: Verilog %h, netlist %h", $time, front_end, n_front_end);
        end
        if (draw_start !== n_draw_start) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, draw_start: Verilog %h, netlist %h", $time, draw_start, n_draw_start);
        end
        if (drawn && draw_cards !== n_draw_cards) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, draw_cards: Verilog %h, netlist %h", $time, draw_cards, n_draw_cards);
        end
        if (drawn && draw_shelves !== n_draw_shelves) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, draw_shelves: Verilog %h, netlist %h", $time, draw_shelves, n_draw_shelves);
        end
        if (frame_buffer !== n_frame_buffer) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, frame_buffer: Verilog %h, netlist %h", $time, frame_buffer, n_frame_buffer);
        end
        if (buffer_begin !== n_buffer_begin) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, buffer_begin: Verilog %h, netlist %h", $time, buffer_begin, n_buffer_begin);
        end
        if (buffer_end !== n_buffer_end) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, buffer_end: Verilog %h, netlist %h", $time, buffer_end, n_buffer_end);
        end
        if (reset) reset_seen = 1;
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (34 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


    // ---- the pretend memory: grants at random; answers in order, each after a random wait ----
    reg [255:0] memory [0:4095];
    reg [24:0] asked [0:63];  integer due [0:63];
    integer ask_in = 0, ask_out = 0, now = 0, last_due = 0, seed = SEED;
    integer wait_for;
    always @(posedge clk) begin
        now = now + 1;
        if (mem_req && mem_grant) begin
            wait_for = 3 + ($random(seed) & 7);
            last_due = (now + wait_for > last_due) ? now + wait_for : last_due + 1;
            asked[ask_in % 64] = mem_addr[27:3];  due[ask_in % 64] = last_due;
            ask_in = ask_in + 1;
        end
        if (ask_in != ask_out && now >= due[ask_out % 64]) begin
            mem_rd_valid <= 1'b1;  mem_rd_data <= (fuzz == 3) ? {8{$random(seed)}} :
                                                    (fuzz == 2 && ($random(seed) & 7) == 0) ? memory[asked[ask_out % 64] & 4095] ^ (256'd1 << ($random(seed) & 255)) :
                                                    memory[asked[ask_out % 64] & 4095];
            ask_out = ask_out + 1;
        end else
            mem_rd_valid <= 1'b0;
        mem_grant <= ($random(seed) & 3) != 0;
        // the pretend projection: ready at random
        matrix_ready <= ($random(seed) & 3) == 0;
        tri_ready <= ($random(seed) & 3) != 0;
        lights_ready <= ($random(seed) & 7) == 0;
        lamps_ready <= ($random(seed) & 7) == 0;
        reflect_ready <= ($random(seed) & 7) == 0;
        tv_frame <= (now % 50) == 0;
    end

    // ---- the frame rhythm: the front half finishes a while after END FRAME; a draw takes a while ----
    integer front_count = -1, draw_count = -1;
    always @(posedge clk) begin
        front_done <= 1'b0;  draw_done <= 1'b0;
        if (front_end) front_count = 5 + ($random(seed) & 15);
        if (front_count == 0) front_done <= 1'b1;
        if (front_count >= 0) front_count = front_count - 1;
        if (draw_start) begin draw_busy <= 1'b1; draw_count = 30; end
        if (draw_count == 0) begin draw_done <= 1'b1; draw_busy <= 1'b0; end
        if (draw_count >= 0) draw_count = draw_count - 1;
    end

    // ---- what comes out, compared with the events as they happen ----
    reg [703:0] events [0:255];
    integer n_events = 0, seen = 0, wrong = 0, triangles = 0, textured_count = 0, draws = 0, fronts = 0, stops = 0;
    reg started = 0, stopped_before = 1;
    reg [703:0] got, want, mask;
    task event_out(input [3:0] what, input [699:0] numbers, input [699:0] counted);
        begin
            got = {what, numbers};  want = events[seen];  mask = {4'hF, counted};
            if (seen >= n_events) begin
                if (wrong < 8) $display("  WRONG: an extra event (kind %h) after the last one", what);
                wrong = wrong + 1;
            end else if ((got & mask) !== (want & mask)) begin
                if (wrong < 8) $display("  WRONG event %0d: kind %h (wanted %h); the first differing bit: %0d", seen, what,
                                        want[703:700], first_difference((got ^ want) & mask));
                wrong = wrong + 1;
            end
            seen = seen + 1;
        end
    endtask
    function integer first_difference(input [703:0] d);
        integer b;
        begin
            first_difference = -1;
            for (b = 703; b >= 0; b = b - 1) if (d[b]) first_difference = b;
        end
    endfunction

    localparam [699:0] ALL = {700{1'b1}};
    // ---- the extra stimulus's SWITCH and buffers (only in the fuzz phases) ----
    always @(posedge clk) if (fuzz != 0) begin
        if (switch_done) switch_wanted <= 1'b0;
        else if (($random(seed) & 63) == 0) switch_wanted <= 1'b1;
        buffer_ok <= ($random(seed) & 7) != 0;
        buffer_start <= $random(seed);
        switches_done = switches_done + switch_done;
        fuzz_triangles = fuzz_triangles + (tri_valid && tri_ready);
        fuzz_draws = fuzz_draws + draw_start;
    end
    integer switches_done = 0, fuzz_triangles = 0, fuzz_draws = 0, phase;

    always @(posedge clk) if (!reset && fuzz == 0) begin
        if (list_taken) started = 1;
        if (matrix_valid && matrix_ready) event_out(4'h1, {284'd0, matrix}, {284'd0, {416{1'b1}}});
        if (tri_valid && tri_ready) begin
            triangles = triangles + 1;  textured_count = textured_count + textured;
            // (the slot and the u, v numbers only count for a textured triangle; the shine kind always counts)
            // (2026-11-19: the blend mode above the shine kind; it always counts)
            event_out(4'h2, {13'd0, reflect, blend, shine, uvs, texture_slot, textured, normals, fogged, lit, switches, colour, corners},
                      textured ? {13'd0, {687{1'b1}}} : {13'd0, 6'b111111, 200'd0, {481{1'b1}}});      //(2026-11-20: + the reflect kind, 686 - 685)
        end
        if (lights_valid && lights_ready) event_out(4'h6, {388'd0, lights}, {388'd0, {312{1'b1}}});
        if (lamps_valid && lamps_ready) event_out(4'h7, {444'd0, lamps}, {444'd0, {256{1'b1}}});
        if (reflect_valid && reflect_ready) event_out(4'hC, {388'd0, lights}, {388'd0, {312{1'b1}}});      //(2026-11-20)
        if (front_end) event_out(4'h3, 700'd0, ALL);
        if (started && stopped && !stopped_before) begin event_out(4'hF, 700'd0, ALL); stops = stops + 1; end
        stopped_before = stopped;
        if (draw_start) draws = draws + 1;
        if (front_begin) fronts = fronts + 1;
    end

    integer failures = 0, i, ticks;
    task check(input [8*64-1:0] what, input integer got_value, input integer expected);
        if (got_value == expected) $display("  ok    %0s: %0d", what, got_value);
        else begin $display("  FAIL  %0s: got %0d, expected %0d", what, got_value, expected); failures = failures + 1; end
    endtask

    initial begin
        for (i = 0; i < 4096; i = i + 1) memory[i] = 256'd0;
        for (i = 0; i < 256; i = i + 1) events[i] = 704'd0;
        $readmemh("build/cp_unit/cp_memory.hex", memory);
        $readmemh("build/cp_unit/cp_events.hex", events);
        while (n_events < 256 && events[n_events] !== 704'd0) n_events = n_events + 1;
        $display("command processor test: %0d events expected (random waits: seed %0d)", n_events, SEED);
        repeat (3) @(posedge clk);
        reset = 0;
        @(posedge clk);
        list_waiting = 1;  next_list = 25'd64;
        while (!list_taken) @(posedge clk);
        @(posedge clk);  list_waiting = 0;
        // the first list runs to its STOP; then the second list is rung
        ticks = 0;
        while (stops < 1 && ticks < 200000) begin @(posedge clk); ticks = ticks + 1; end
        repeat (20) @(posedge clk);
        list_waiting = 1;  next_list = 25'd3000;
        while (!list_taken && ticks < 200000) begin @(posedge clk); ticks = ticks + 1; end
        @(posedge clk);  list_waiting = 0;
        while (stops < 2 && ticks < 400000) begin @(posedge clk); ticks = ticks + 1; end
        repeat (100) @(posedge clk);

        check("events seen", seen, n_events);
        check("wrong events", wrong, 0);
        check("both lists reached their STOP", stops, 2);
        check("triangles handed on", triangles, 23);
        check("  of them textured", textured_count, 9);
        check("draws started (one per END FRAME)", draws, 3);
        check("front-half frames begun (the first + one after each draw)", fronts, 4);
        if (failures == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end
        else $display("the Verilog's own checks: WRONG: %0d checks wrong", failures);

        // ---- MORE STIMULUS, for the compare alone (the Verilog is the model; nothing here is checked against events):
        //   fuzz 1: the two lists rung again and again, SWITCH wanted now and then, at times no buffer free, a reset
        //           every 2,500 clocks (often in the middle of a list)
        //   fuzz 2: the same, and 1 answer in 8 from the memory has one bit turned over (damaged commands)
        //   fuzz 3: the same, and every answer is random bits (commands that mean nothing; the reset gets it unstuck)
        for (phase = 1; phase <= 3; phase = phase + 1) begin
            fuzz = phase;
            for (ticks = 0; ticks < 40000; ticks = ticks + 1) begin
                @(posedge clk); #1;
                if (list_taken) list_waiting = 0;
                else if (!list_waiting && ($random(seed) & 15) == 0) begin
                    list_waiting = 1;  next_list = ($random(seed) & 1) ? 25'd64 : 25'd3000;
                end
                if (ticks % 2500 == 2498) reset = 1;
                if (ticks % 2500 == 0) reset = 0;
            end
        end
        $display("  the extra stimulus: %0d triangles handed on, %0d draws, %0d switches done", fuzz_triangles, fuzz_draws, switches_done);
        if (fuzz_triangles < 500 || fuzz_draws < 50 || switches_done < 10) begin own_passed = 0; $display("  the extra stimulus did too little: WRONG"); end
        $finish;
    end
endmodule
