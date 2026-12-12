// gpu_memory_door_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE GPU'S MEMORY DOOR THE SAME CIRCUIT AS THE VERILOG? The plain Verilog gpu_memory_door and
// Gowin's netlist of it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by
// side, get exactly the same inputs, and EVERY output is compared on EVERY clock: the 4 grants, the two readers'
// rd_valid, the request offered to the arbiter (req, cmd, addr, data, mask) and the answer's data.
// Why: the door had no test bench of its own (it is tested inside the whole GPU's tests, in Verilog only).
// The stimulus (the bench plays the 4 parts and the arbiter; the Verilog is the model):
//   the back half (reads and writes), the command processor (reads), binning and setup (writes): each keeps its
//     request up until its grant; how keen each is changes every 512 clocks (all at once, one alone, a few, none), so
//     runs of 8 at the door, turns given and not used, and every order of who goes first happen;
//   the arbiter: takes at once, half the time, 1 clock in 8, or not at all for a while (the door's 2 places fill up);
//   the answers: in the order the reads were taken, at once or late (up to 48 reads out at a time: the "whose"
//     queue holds 64), random data;
//   a reset every 40,000 clocks, in the middle of everything.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module gpu_memory_door_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg back_req = 0, cp_req = 0, bin_req = 0, setup_req = 0, grant = 0, rd_valid = 0;
    reg [2:0] back_cmd = 0, cp_cmd = 1, bin_cmd = 0, setup_cmd = 0;
    reg [28:0] back_addr = 0, cp_addr = 0, bin_addr = 0, setup_addr = 0;
    reg [255:0] back_data = 0, bin_data = 0, setup_data = 0, rd_data = 0;
    reg [31:0] back_mask = 0, bin_mask = 0, setup_mask = 0;

    // every output of one door in one row of bits
    localparam OUTS = 6 + 1 + 3 + 29 + 256 + 32 + 256;
    wire [OUTS-1:0] a, b;                     // a = the Verilog, b = Gowin's netlist

`define DOOR_PORTS(o) ( \
        .clk(clk), .reset(reset), \
        .back_req(back_req), .back_cmd(back_cmd), .back_addr(back_addr), .back_data(back_data), .back_mask(back_mask), \
        .back_grant(o[0]), .back_rd_valid(o[1]), \
        .cp_req(cp_req), .cp_cmd(cp_cmd), .cp_addr(cp_addr), .cp_grant(o[2]), .cp_rd_valid(o[3]), \
        .bin_req(bin_req), .bin_cmd(bin_cmd), .bin_addr(bin_addr), .bin_data(bin_data), .bin_mask(bin_mask), .bin_grant(o[4]), \
        .setup_req(setup_req), .setup_cmd(setup_cmd), .setup_addr(setup_addr), .setup_data(setup_data), \
        .setup_mask(setup_mask), .setup_grant(o[5]), \
        .req(o[6]), .cmd(o[7 +: 3]), .addr(o[10 +: 29]), .wr_data(o[39 +: 256]), .wr_mask(o[295 +: 32]), \
        .grant(grant), .rd_valid(rd_valid), .rd_data(rd_data), .answer_data(o[327 +: 256]))

    gpu_memory_door verilog `DOOR_PORTS(a);
    gpu_memory_door_net netlist `DOOR_PORTS(b);

    function [8*14-1:0] name_of(input integer bit_at);
        name_of = (bit_at == 0) ? "back_grant" : (bit_at == 1) ? "back_rd_valid" : (bit_at == 2) ? "cp_grant" :
                  (bit_at == 3) ? "cp_rd_valid" : (bit_at == 4) ? "bin_grant" : (bit_at == 5) ? "setup_grant" :
                  (bit_at == 6) ? "req" : (bit_at < 10) ? "cmd" : (bit_at < 39) ? "addr" : (bit_at < 295) ? "wr_data" :
                  (bit_at < 327) ? "wr_mask" : "answer_data";
    endfunction

    // how keen a part is in this mood (0: all the time ... 3: never), by its own two bits of the mood
    function keen(input [1:0] how);
        keen = (how == 0) ? 1'b1 : (how == 1) ? ($urandom % 2 == 0) : (how == 2) ? ($urandom % 16 == 0) : 1'b0;
    endfunction

    integer clocks = 0, different_clocks = 0, n, first_bit;
    integer grants_back = 0, grants_cp = 0, grants_bin = 0, grants_setup = 0, answers_back = 0, answers_cp = 0;
    integer reads_out = 0;                    //reads granted to a part and not answered yet
    integer reads_taken = 0;                  //reads the arbiter took and has not answered yet
    integer most_out = 0, full_clocks = 0;
    reg [7:0] mood = 0;                       //2 bits a part: back, cp, bin, setup
    reg [1:0] arbiter_mood = 0, answer_mood = 0;
    always @(posedge clk) begin
        clocks = clocks + 1;
        // ---- the compare ----
        if (a !== b) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 8) begin
                first_bit = 0;
                for (n = OUTS - 1; n >= 0; n = n - 1) if (a[n] !== b[n]) first_bit = n;
                $display("  different at %0t, first in %0s: Verilog grants %b%b%b%b rd_valid %b%b req %b cmd %h addr %h mask %h",
                         $time, name_of(first_bit), a[0], a[2], a[4], a[5], a[1], a[3], a[6], a[7 +: 3], a[10 +: 29], a[295 +: 32]);
                $display("                                  netlist grants %b%b%b%b rd_valid %b%b req %b cmd %h addr %h mask %h",
                         b[0], b[2], b[4], b[5], b[1], b[3], b[6], b[7 +: 3], b[10 +: 29], b[295 +: 32]);
            end
        end
        // ---- the bench's counts (from the Verilog's outputs) ----
        grants_back = grants_back + a[0];  grants_cp = grants_cp + a[2];
        grants_bin = grants_bin + a[4];  grants_setup = grants_setup + a[5];
        answers_back = answers_back + a[1];  answers_cp = answers_cp + a[3];
        if ((a[0] && back_cmd == 3'b001) || a[2]) reads_out = reads_out + 1;
        if (a[6] && grant && a[7 +: 3] == 3'b001) reads_taken = reads_taken + 1;
        if (rd_valid) begin reads_out = reads_out - 1;  reads_taken = reads_taken - 1; end
        if (reads_out > most_out) most_out = reads_out;
        if (a[6] && !grant && (back_req || cp_req || bin_req || setup_req) && !(a[0] || a[2] || a[4] || a[5]))
            full_clocks = full_clocks + 1;                       //(someone asks and the door has no room)
        // ---- the moods ----
        if (clocks % 512 == 0) begin
            mood <= $urandom;  arbiter_mood <= $urandom;  answer_mood <= $urandom;
            if ($urandom % 4 == 0) mood <= 8'd0;                 //(everyone at once, quite often)
        end
        // ---- the 4 parts: a request stays up until its grant; then the next one, if the part is keen ----
        if (!back_req || a[0]) begin
            back_req <= keen(mood[1:0]);
            back_cmd <= ($urandom % 2 == 0 && reads_out < 48) ? 3'b001 : 3'b000;
            back_addr <= $urandom;  back_data <= {8{$urandom}};  back_mask <= $urandom;
        end
        if (!cp_req || a[2]) begin
            cp_req <= keen(mood[3:2]) && (reads_out < 48);
            cp_addr <= $urandom;
        end
        if (!bin_req || a[4]) begin
            bin_req <= keen(mood[5:4]);
            bin_addr <= $urandom;  bin_data <= {8{$urandom}};  bin_mask <= $urandom;
        end
        if (!setup_req || a[5]) begin
            setup_req <= keen(mood[7:6]);
            setup_addr <= $urandom;  setup_data <= {8{$urandom}};  setup_mask <= $urandom;
        end
        // ---- the arbiter and the answers ----
        grant <= keen(arbiter_mood);
        rd_valid <= (reads_taken > 0) && keen(answer_mood == 3 ? 2'd2 : answer_mood);
        rd_data <= {8{$urandom}};
        // ---- a reset now and then: everything starts again ----
        reset <= (clocks % 40000 == 39999) || (clocks < 3);
        if (reset) begin
            back_req <= 0;  cp_req <= 0;  bin_req <= 0;  setup_req <= 0;  rd_valid <= 0;
            reads_out = 0;  reads_taken = 0;
        end
    end

    initial begin
        $display("gpu_memory_door, Verilog against Gowin's netlist: 400,000 random clocks, every output on every clock");
        repeat (400000) @(posedge clk);
        #1;
        $display("Results: %0d clocks compared; grants: back half %0d, command processor %0d, binning %0d, setup %0d; answers: back half %0d, command processor %0d; most reads out at once %0d; clocks with no room %0d",
                 clocks, grants_back, grants_cp, grants_bin, grants_setup, answers_back, answers_cp, most_out, full_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && grants_back > 5000 && grants_cp > 5000 && grants_bin > 5000 && grants_setup > 5000
            && answers_back > 2000 && answers_cp > 2000 && most_out > 30 && full_clocks > 1000)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
