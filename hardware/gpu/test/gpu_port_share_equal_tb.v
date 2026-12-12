// gpu_port_share_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE BACK HALF'S PORT SHARE THE SAME CIRCUIT AS THE VERILOG? The plain Verilog gpu_port_share and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (the 3 grants, the 2 readers' rd_valid, the request to the door, the answer's data).
// This file is gpu_port_share_tb.v with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
// gpu_port_share_tb.v: gpu_port_share (the back half's door: the controller, the write-out and the texture path
// sharing one memory port) with the three askers and the memory played by the bench.
// Each asker asks at random (in moods: all three flat out, one alone, rarely) and holds its request, with its own
// address, until it is granted. The memory takes requests at random and answers each READ some clocks later, in
// order, with data made from the read's address.
// CHECKED on every clock:
//   at most one grant, only to an asker that is asking, only when the memory takes a request; what is on the port
//   (cmd, addr, data, mask) is that asker's
//   the order: the write-out before the texture path before the controller, except while the controller is in a
//   run (it never gets more than 8 grants in a row while another asks)
//   nobody waits for ever (the write-out's own grants aside): the texture path at most 8 grants, the controller 1
//   every read answer goes to the asker that asked it, one clock after the memory gave it, with that read's data;
//   the other asker's "valid" stays 0; the write-out's writes get no answer
`timescale 1ns / 1ps
module gpu_port_share_equal_tb;

localparam CLOCKS = 300000;

reg clk = 0;
always #5 clk = ~clk;

reg reset = 1;
reg ctrl_req = 0, wo_req = 0, tex_req = 0, grant = 0, rd_valid = 0;
reg [28:0] ctrl_addr = 0, wo_addr = 0, tex_addr = 0;
reg [255:0] wo_data = 0, rd_data = 0;
reg [31:0] wo_mask = 0;
wire ctrl_grant, wo_grant, tex_grant, ctrl_rd_valid, tex_rd_valid, req;
wire [2:0] cmd;
wire [28:0] addr;
wire [255:0] wr_data, answer_data;
wire [31:0] wr_mask;

gpu_port_share dut (
    .clk(clk), .reset(reset),
    .ctrl_req(ctrl_req), .ctrl_cmd(3'b001), .ctrl_addr(ctrl_addr), .ctrl_grant(ctrl_grant), .ctrl_rd_valid(ctrl_rd_valid),
    .wo_req(wo_req), .wo_cmd(3'b000), .wo_addr(wo_addr), .wo_data(wo_data), .wo_mask(wo_mask), .wo_grant(wo_grant),
    .tex_req(tex_req), .tex_addr(tex_addr), .tex_grant(tex_grant), .tex_rd_valid(tex_rd_valid),
    .req(req), .cmd(cmd), .addr(addr), .wr_data(wr_data), .wr_mask(wr_mask), .grant(grant),
    .rd_valid(rd_valid), .rd_data(rd_data), .answer_data(answer_data)
);

    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire  n_ctrl_grant;
    wire  n_ctrl_rd_valid;
    wire  n_wo_grant;
    wire  n_tex_grant;
    wire  n_tex_rd_valid;
    wire  n_req;
    wire [2:0] n_cmd;
    wire [28:0] n_addr;
    wire [255:0] n_wr_data;
    wire [31:0] n_wr_mask;
    wire [255:0] n_answer_data;
    gpu_port_share_net dut_net (.clk(clk), .reset(reset), .ctrl_req(ctrl_req), .ctrl_cmd(3'b001),
        .ctrl_addr(ctrl_addr), .ctrl_grant(n_ctrl_grant), .ctrl_rd_valid(n_ctrl_rd_valid), .wo_req(wo_req),
        .wo_cmd(3'b000), .wo_addr(wo_addr), .wo_data(wo_data), .wo_mask(wo_mask), .wo_grant(n_wo_grant),
        .tex_req(tex_req), .tex_addr(tex_addr), .tex_grant(n_tex_grant), .tex_rd_valid(n_tex_rd_valid), .req(n_req),
        .cmd(n_cmd), .addr(n_addr), .wr_data(n_wr_data), .wr_mask(n_wr_mask), .grant(grant), .rd_valid(rd_valid),
        .rd_data(rd_data), .answer_data(n_answer_data));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    always @(posedge clk) begin
        equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (ctrl_grant !== n_ctrl_grant) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, ctrl_grant: Verilog %h, netlist %h", $time, ctrl_grant, n_ctrl_grant);
        end
        if (ctrl_rd_valid !== n_ctrl_rd_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, ctrl_rd_valid: Verilog %h, netlist %h", $time, ctrl_rd_valid, n_ctrl_rd_valid);
        end
        if (wo_grant !== n_wo_grant) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, wo_grant: Verilog %h, netlist %h", $time, wo_grant, n_wo_grant);
        end
        if (tex_grant !== n_tex_grant) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, tex_grant: Verilog %h, netlist %h", $time, tex_grant, n_tex_grant);
        end
        if (tex_rd_valid !== n_tex_rd_valid) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, tex_rd_valid: Verilog %h, netlist %h", $time, tex_rd_valid, n_tex_rd_valid);
        end
        if (req !== n_req) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, req: Verilog %h, netlist %h", $time, req, n_req);
        end
        if (cmd !== n_cmd) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, cmd: Verilog %h, netlist %h", $time, cmd, n_cmd);
        end
        if (addr !== n_addr) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, addr: Verilog %h, netlist %h", $time, addr, n_addr);
        end
        if (wr_data !== n_wr_data) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, wr_data: Verilog %h, netlist %h", $time, wr_data, n_wr_data);
        end
        if (wr_mask !== n_wr_mask) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, wr_mask: Verilog %h, netlist %h", $time, wr_mask, n_wr_mask);
        end
        if (answer_data !== n_answer_data) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, answer_data: Verilog %h, netlist %h", $time, answer_data, n_answer_data);
        end
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (11 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


function [255:0] data_of(input [28:0] a);
    data_of = {8{3'd5, a}} ^ {a, 227'd0};
endfunction

//the reads on their way: who asked and which address (a ring)
reg read_tex [0:1023];
reg [28:0] read_addr [0:1023];
integer return_at [0:1023];
integer asked = 0, returned = 0, routed = 0, most_out = 0;
integer clock = 0, wrong = 0, mood = 0, door_mood = 0;
integer grants_ctrl = 0, grants_wo = 0, grants_tex = 0, writes = 0;
integer ctrl_run = 0, longest_ctrl_run = 0;
integer wait_ctrl = 0, wait_wo = 0, wait_tex = 0, longest_wait = 0;
reg answer_due = 0;                      //the memory gave an answer on the clock before
reg answer_tex;
reg [28:0] answer_addr;

task fail(input [319:0] what);
    begin
        wrong = wrong + 1;
        if (wrong <= 8) $display("FAIL (clock %0d): %0s", clock, what);
    end
endtask

always @(posedge clk) begin
    clock = clock + 1;
    if (!reset) begin
        //the grants
        if (ctrl_grant + wo_grant + tex_grant > 1) fail("more than one grant");
        if ((ctrl_grant && !ctrl_req) || (wo_grant && !wo_req) || (tex_grant && !tex_req)) fail("a grant to an asker that is not asking");
        if ((ctrl_grant || wo_grant || tex_grant) && !grant) fail("a grant though the memory took nothing");
        if (req !== (ctrl_req || wo_req || tex_req)) fail("req is not 'someone asks'");
        if (grant && req && !(ctrl_grant || wo_grant || tex_grant)) fail("the memory took a request but nobody was granted");
        if (wo_grant && (cmd !== 3'b000 || addr !== wo_addr || wr_data !== wo_data || wr_mask !== wo_mask)) fail("the port does not carry the write-out's request");
        if (tex_grant && (cmd !== 3'b001 || addr !== tex_addr)) fail("the port does not carry the texture path's request");
        if (ctrl_grant && (cmd !== 3'b001 || addr !== ctrl_addr)) fail("the port does not carry the controller's request");
        //the order: outside a controller's run, the write-out first, then the texture path
        //(counted from the moment another asker asks: a run that was going on alone may finish its 8)
        if (ctrl_grant && (wo_req || tex_req)) begin
            ctrl_run = ctrl_run + 1;
            if (ctrl_run > 8) fail("the controller got more than 8 grants in a row while another asked");
        end else if (wo_grant || tex_grant || ctrl_grant) ctrl_run = 0;
        if (ctrl_run > longest_ctrl_run) longest_ctrl_run = ctrl_run;
        if (tex_grant && wo_req) fail("the texture path was granted while the write-out asked");
        //nobody waits for ever, the write-out's own grants aside (it goes first as long as it asks: a tile's
        //writes; the real one stops after a tile). Counted in requests taken that were not the write-out's:
        //the texture path waits at most for a controller's run of 8, the controller for one texture grant
        if (grant && req && wo_grant) wait_wo = 0;
        if (grant && req && !wo_grant) begin
            wait_ctrl = (ctrl_req && !ctrl_grant) ? wait_ctrl + 1 : 0;
            wait_wo = wo_req ? wait_wo + 1 : 0;
            wait_tex = (tex_req && !tex_grant) ? wait_tex + 1 : 0;
            if (wait_ctrl > longest_wait) longest_wait = wait_ctrl;
            if (wait_wo > longest_wait) longest_wait = wait_wo;
            if (wait_tex > longest_wait) longest_wait = wait_tex;
            if (wait_ctrl > 1) fail("the controller waited for more than one texture grant");
            if (wait_tex > 8) fail("the texture path waited for more than 8 controller grants");
            if (wait_wo > 8) fail("the write-out waited for more than 8 grants");
        end
        //the answers: one clock after the memory gave them
        if (answer_due) begin
            if (answer_tex) begin
                if (!tex_rd_valid || ctrl_rd_valid) fail("a texture answer did not go to the texture path alone");
            end else if (!ctrl_rd_valid || tex_rd_valid) fail("a controller answer did not go to the controller alone");
            if (answer_data !== data_of(answer_addr)) fail("an answer with the wrong data");
            routed = routed + 1;
        end else if (ctrl_rd_valid || tex_rd_valid) fail("an answer out of nowhere");
        answer_due = rd_valid;
        if (rd_valid) begin answer_tex = read_tex[(returned - 1) % 1024]; answer_addr = read_addr[(returned - 1) % 1024]; end
        //the bench's own record of the reads granted
        if (ctrl_grant || tex_grant) begin
            read_tex[asked % 1024] = tex_grant;
            read_addr[asked % 1024] = addr;
            //(mood 3: answers 250 clocks late, so over 100 reads are out at once: the "whose" line fills up)
            return_at[asked % 1024] = clock + 2 + ((door_mood == 3) ? 250 : ($random & 15));
            if (asked > returned && return_at[asked % 1024] <= return_at[(asked - 1) % 1024])
                return_at[asked % 1024] = return_at[(asked - 1) % 1024] + 1;
            asked = asked + 1;
        end
        if (ctrl_grant) grants_ctrl = grants_ctrl + 1;
        if (wo_grant) begin grants_wo = grants_wo + 1; writes = writes + 1; end
        if (tex_grant) grants_tex = grants_tex + 1;
        if (asked - returned > 150) fail("the bench let more than 150 reads out (the line holds 256)");
        if (asked - returned > most_out) most_out = asked - returned;
    end
end

//the askers and the memory (inputs change on the falling edge)
always @(negedge clk) begin
    if (clock == 5) reset = 0;
    if (clock % 500 == 0) begin mood = $random & 7; door_mood = $random & 3; end
    if (!reset) begin
        //an asker that was granted lets go (or asks again at once with a new address); one that was not keeps asking
        if (ctrl_grant) ctrl_req = 0;
        if (wo_grant) wo_req = 0;
        if (tex_grant) tex_req = 0;
        if (!ctrl_req && (asked - returned < 120)
            && ((mood == 0) || (mood == 1) || (mood == 4 && ($random & 3) == 0) || (mood >= 5 && ($random & 15) == 0))) begin
            ctrl_req = 1; ctrl_addr = $random;
        end
        if (!wo_req && ((mood == 0) || (mood == 2) || (mood == 4 && ($random & 3) == 0) || (mood >= 5 && ($random & 15) == 0))) begin
            wo_req = 1; wo_addr = $random; wo_data = {8{$random}}; wo_mask = $random;
        end
        if (!tex_req && (asked - returned < 120)
            && ((mood == 0) || (mood == 3) || (mood == 4 && ($random & 3) == 0) || (mood >= 5 && ($random & 15) == 0))) begin
            tex_req = 1; tex_addr = $random;
        end
        //(the memory door grants only a request that is there: gpu_memory_door.v's back_grant = room && back_req)
        grant = (ctrl_req || wo_req || tex_req) && ((door_mood == 0) ? 1'b1 : (door_mood == 1) ? ($random & 1) : (($random & 7) == 0));
        rd_valid = 0;
        if (returned < asked && return_at[returned % 1024] <= clock) begin
            rd_valid = 1;
            rd_data = data_of(read_addr[returned % 1024]);
            returned = returned + 1;
        end else rd_data = {8{$random}};
    end
    if (clock == CLOCKS) begin
        if (grants_ctrl < 1000 || grants_wo < 1000 || grants_tex < 1000) fail("too few grants for a real test");
        if (most_out < 100) fail("never 100 reads out at once");
        if (wrong == 0) own_passed = 1;
        if (wrong == 0) $display("the Verilog's own checks passed (%0d clocks: grants: controller %0d, write-out %0d, texture path %0d; %0d read answers routed; longest controller run %0d; longest wait %0d requests; most reads out at once %0d)",
                                 clock, grants_ctrl, grants_wo, grants_tex, routed, longest_ctrl_run, longest_wait, most_out);
        else $display("the Verilog's own checks: WRONG: %0d wrong", wrong);
        $finish;
    end
end

endmodule
