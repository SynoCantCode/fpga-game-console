// card_write_queue_tb.v: setup's write queue (in setup.v) against a list kept by the bench.
// Every burst that goes in must come out once, in order, with its address and data. The queue's own signals must
// match the list on every clock: room (fewer than 16 waiting), empty (none waiting), and out_req only when one waits.
// The parts:
//   1. RUNS: 7 bursts in, no flush: no asking. The 8th starts a run, and it goes on until the queue is empty.
//   2. FULL: the door never grants and bursts keep coming: exactly 16 go in, room stays 0, nothing is lost.
//   3. THE FRAME ENDS WITH BURSTS WAITING: 3 in, then flush: all 3 go out and empty comes back.
//   4. RANDOM: bursts in, grants and flushes at random, 200,000 clocks; a run never stops before the queue is empty.
`timescale 1ns / 1ps
module card_write_queue_tb;

reg clk = 0;
always #5 clk = ~clk;

reg reset = 1;
reg flush = 0;
reg in_valid = 0;
reg [24:0] in_addr = 0;
reg [255:0] in_data = 0;
wire room;
wire out_req;
wire [24:0] out_addr;
wire [255:0] out_data;
reg out_grant = 0;
wire empty;

card_write_queue #(.PLACE_BITS(4), .START(8)) queue (
    .clk(clk), .reset(reset), .flush(flush),
    .in_valid(in_valid), .in_addr(in_addr), .in_data(in_data), .room(room),
    .out_req(out_req), .out_addr(out_addr), .out_data(out_data), .out_grant(out_grant),
    .empty(empty)
);

integer failures = 0;

task check(input [8*60-1:0] what, input integer got_value, input integer expected);
    if (got_value == expected) $display("  ok    %0s: %0d", what, got_value);
    else begin $display("  FAIL  %0s: got %0d, expected %0d", what, got_value, expected); failures = failures + 1; end
endtask

//===== The bench's list: what went in, oldest first =====
reg [280:0] list [0:1023];
integer list_in = 0, list_out = 0;
integer went_in = 0, came_out = 0, wrong_data = 0, wrong_room = 0, wrong_empty = 0, asked_empty = 0;
integer run_broken = 0, most_waiting = 0;
reg was_asking = 0;

always @(posedge clk) if (!reset) begin
    //the queue's signals against the list (before this clock's changes)
    if (room !== (list_in - list_out < 16)) wrong_room = wrong_room + 1;
    if (empty !== (list_in == list_out)) wrong_empty = wrong_empty + 1;
    if (out_req && list_in == list_out) asked_empty = asked_empty + 1;
    //a run goes on until the queue is empty
    if (was_asking && !out_req && list_in != list_out) run_broken = run_broken + 1;
    was_asking = out_req;
    if (list_in - list_out > most_waiting) most_waiting = list_in - list_out;
    //a burst out: the oldest one
    if (out_req && out_grant) begin
        if ({out_addr, out_data} !== list[list_out % 1024]) wrong_data = wrong_data + 1;
        list_out = list_out + 1;
        came_out = came_out + 1;
    end
    //a burst in
    if (in_valid && room) begin
        list[list_in % 1024] = {in_addr, in_data};
        list_in = list_in + 1;
        went_in = went_in + 1;
    end
end

//a new random burst to offer
task new_burst;
    begin
        in_addr = $random;
        in_data = {$random, $random, $random, $random, $random, $random, $random, $random};
    end
endtask

//one clock: the inputs change just after the edge
task tick;
    begin
        @(posedge clk);
        #1;
    end
endtask

//offer bursts until n have gone in
task put_bursts(input integer n);
    integer goal;
    begin
        goal = went_in + n;
        in_valid = 1;
        new_burst;
        while (went_in < goal) begin
            tick;
            new_burst;
            if (went_in == goal) in_valid = 0;
        end
        in_valid = 0;
    end
endtask

integer k, asked;

initial begin
    repeat (3) tick;
    reset = 0;
    tick;

    $display("1. runs: no asking below 8 waiting, then asking until empty");
    put_bursts(7);
    asked = 0;
    for (k = 0; k < 20; k = k + 1) begin if (out_req) asked = asked + 1; tick; end
    check("clocks asking with 7 waiting", asked, 0);
    put_bursts(1);
    tick;
    check("asking with 8 waiting", out_req, 1);
    out_grant = 1;
    for (k = 0; k < 20; k = k + 1) tick;
    out_grant = 0;
    check("bursts out", came_out, 8);
    check("empty after the run", empty, 1);
    check("asking after the run", out_req, 0);

    $display("2. full: no grants, bursts keep coming");
    in_valid = 1;
    for (k = 0; k < 40; k = k + 1) begin new_burst; tick; end
    in_valid = 0;
    check("bursts in (8 before + 16)", went_in, 24);
    check("room when full", room, 0);
    check("asking when full", out_req, 1);
    for (k = 0; k < 200; k = k + 1) begin out_grant = ($random & 1); tick; end
    out_grant = 0;
    check("bursts out", came_out, 24);
    check("empty", empty, 1);

    $display("3. the frame ends with 3 bursts waiting");
    put_bursts(3);
    for (k = 0; k < 10; k = k + 1) tick;
    check("asking before the flush", out_req, 0);
    check("empty before the flush", empty, 0);
    flush = 1;
    out_grant = 1;
    for (k = 0; k < 10; k = k + 1) tick;
    flush = 0;
    out_grant = 0;
    check("bursts out", came_out, 27);
    check("empty after the flush", empty, 1);

    $display("4. random: 200,000 clocks");
    for (k = 0; k < 200000; k = k + 1) begin
        in_valid = ($random & 3) != 0;
        new_burst;
        out_grant = ($random & 3) == 0;
        flush = ($random & 255) == 0;
        tick;
    end
    in_valid = 0;
    flush = 1;
    out_grant = 1;
    for (k = 0; k < 40; k = k + 1) tick;
    check("every burst out (went in - came out)", went_in - came_out, 0);
    check("most waiting at once", most_waiting, 16);

    $display("Every clock:");
    check("bursts out wrong (data, address or order)", wrong_data, 0);
    check("room wrong", wrong_room, 0);
    check("empty wrong", wrong_empty, 0);
    check("asking with nothing waiting", asked_empty, 0);
    check("runs stopped before empty", run_broken, 0);
    $display("  (%0d bursts through)", came_out);

    if (failures == 0) $display("PASSED: every check is right");
    else $display("FAILED: %0d check(s) wrong", failures);
    $finish;
end

endmodule
