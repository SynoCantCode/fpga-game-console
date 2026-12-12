// cache_fill_tb.v: cache_fill (the texture cache's fill bookkeeping) with everything around it played by the bench:
//   THE PROBE: sends the answers of cache_fill_check.py's list in order, with gaps, stops 4 clocks after "room"
//              goes to 0, and every 6,000 answers waits until the unit is idle
//   THE MEMORY DOOR: grants requests at once or late (in moods), and returns each burst some clocks later, in the
//              order asked; a burst's 16 texels are made from its address, so the bench knows what must come back
//   THE BIG QUEUE AND THE TEXTURE UNIT: the front quad's count is shown; the front is taken away once "done" has
//              reached it, at once or late (in moods: sometimes the texture unit stands still for a while)
//   THE CACHE'S MEMORIES: answer fill_done 1 - 3 clocks after fill_valid
// CHECKED:
//   every request: the next "fetch" answer's burst, in order; never more than 24 bursts out
//   every fill: the next "fetch" answer's place, the texels of its burst, held still until fill_done; and it starts
//               only when the quad that asked is at the front of the queue or already gone (never while a quad
//               before the asker is still waiting)
//   done: goes up by 0 or 1 a clock, and is never past the first answer that is not finished ("fetch" answers
//         finish with their fill_done); reaches the number of answers at the end
//   at the end: every quad gone, idle = 1
// Run it with -DCOLLISION_JUNK too.
`timescale 1ns / 1ps
module cache_fill_tb;

localparam MOST_ANSWERS = 200000;
localparam MOST_QUADS = 70000;

reg clk = 0;
always #5 clk = ~clk;

reg [35:0] answers [0:MOST_ANSWERS-1];
reg [31:0] quads [0:MOST_QUADS-1];
reg [31:0] sizes [0:1];
integer miss_list [0:MOST_ANSWERS-1];    //the answers that are fetches: their place in "answers"
integer misses = 0;

reg empty = 0, ans_valid = 0, ans_miss = 0, req_grant = 0, rd_valid = 0, front_valid = 0, fill_done = 0;
reg [9:0] ans_place = 0;
reg [24:0] ans_burst = 0;
reg [255:0] rd_data = 0;
reg [15:0] front_count = 0;
wire room, req_valid, fill_valid, idle;
wire [24:0] req_burst;
wire [9:0] fill_place;
wire [255:0] fill_data;
wire [15:0] done;

cache_fill dut (
    .clk(clk), .empty(empty),
    .ans_valid(ans_valid), .ans_miss(ans_miss), .ans_place(ans_place), .ans_burst(ans_burst), .room(room),
    .req_valid(req_valid), .req_burst(req_burst), .req_grant(req_grant), .rd_valid(rd_valid), .rd_data(rd_data),
    .front_valid(front_valid), .front_count(front_count),
    .fill_valid(fill_valid), .fill_place(fill_place), .fill_data(fill_data), .fill_done(fill_done),
    .done(done), .idle(idle)
);

function [255:0] texels_of(input [24:0] burst);
    integer w;
    begin
        for (w = 0; w < 8; w = w + 1) texels_of[w * 32 +: 32] = {w[2:0], 4'd9, burst} ^ {burst[7:0], 24'd0};
    end
endfunction

integer wrong = 0;
integer sent = 0;                        //answers sent
integer asked = 0;                       //requests granted
integer returned = 0;                    //bursts given back
integer filled = 0;                      //fills finished
integer front = 0;                       //the front quad's number
integer done_all = 0;                    //"done", not wrapped
integer finished = 0;                    //answers 0 .. finished - 1 are finished (the bench's own count)
integer most_out = 0, waits_for_asker = 0, door_mood = 0, unit_mood = 0, probe_mood = 0, clock = 0;
integer return_at [0:MOST_ANSWERS-1];    //the clock each asked burst comes back on
reg [15:0] done_before = 0;
reg [15:0] step;
reg fill_before = 0;
reg [9:0] fill_place_before;
reg [255:0] fill_data_before;
reg [3:0] room_was = 4'b1111;
integer fill_wait = 0, front_wait = 0, k, idle_clocks = 0, drained_at = 0, no_room = 0;

task fail(input [255:0] what);
    begin
        wrong = wrong + 1;
        if (wrong <= 8) $display("FAIL (clock %0d): %0s", clock, what);
    end
endtask

//===== The checks, on every rising edge (the values the unit and the bench showed during the clock) =====
always @(posedge clk) begin
    clock = clock + 1;
    //done: 0 or 1 more than before, never past the bench's count
    step = done - done_before;           //(16 bits: right across the wrap)
    if (step > 16'd1) fail("done jumped");
    done_all = done_all + step;
    done_before = done;
    if (done_all > finished) begin fail("done is past an answer that is not finished"); $display("   done %0d, finished %0d", done_all, finished); end
    //a request granted
    if (req_valid && req_grant) begin
        if (asked >= misses) fail("a request too many");
        else if (req_burst !== answers[miss_list[asked]][24:0]) fail("a request for the wrong burst");
        return_at[asked] = clock + 3 + (door_mood == 2 ? 40 : ($random & 7));
        if (asked > 0 && return_at[asked] <= return_at[asked - 1]) return_at[asked] = return_at[asked - 1] + 1;
        asked = asked + 1;
        if (asked - filled > most_out) most_out = asked - filled;
        if (asked - filled > 24) fail("more than 24 bursts out");
    end
    //a fill
    if (fill_valid) begin
        if (filled >= misses) fail("a fill too many");
        else begin
            if (fill_place !== answers[miss_list[filled]][34:25]) fail("a fill into the wrong place");
            if (fill_data !== texels_of(answers[miss_list[filled]][24:0])) fail("a fill with the wrong texels");
            if (!fill_before) begin
                //it starts now: the asker (the first quad whose count is past this answer's number) must be at the
                //front or gone: the front quad's count must be more than the answer's number
                if (!(front < sizes[1] && quads[front] > miss_list[filled])) begin
                    fail("a fill started before the quad that asked reached the front");
                    $display("   answer %0d, the front quad %0d has count %0d", miss_list[filled], front, quads[front]);
                end
                if (miss_list[filled] != finished) fail("a fill started while an answer before it is not finished");
            end else if (fill_place !== fill_place_before || fill_data !== fill_data_before) fail("a fill changed while waiting");
        end
        if (fill_done) begin
            filled = filled + 1;
            finished = finished + 1;
        end
    end else begin
        if (fill_done) fail("the bench gave fill_done with no fill");
        if (fill_before) fail("a fill went away before fill_done");
    end
    fill_before = fill_valid && !fill_done;
    fill_place_before = fill_place;
    fill_data_before = fill_data;
    //"there" answers finish by themselves, in order, once sent (the unit can't count them before it has them)
    while (finished < sent && !answers[finished][35]) finished = finished + 1;
    if (idle && (done_all != sent || asked != filled)) fail("idle with work left");
    if (idle) idle_clocks = idle_clocks + 1;
    room_was = {room_was[2:0], room};
    if (!room) no_room = no_room + 1;
end

//(a look inside the unit, for the bench's count of how often a fill had to wait for its quad)
`ifndef NETLIST
wire dut_waiting_for_asker = dut.record_valid && dut.record_miss && dut.burst_valid && !dut.asker_at_front;
`else
wire dut_waiting_for_asker = 1'b0;
`endif

//===== The bench's parts (inputs change on the falling edge) =====
always @(negedge clk) begin
    if (clock % 700 == 0) begin door_mood = $random & 3; unit_mood = $random & 3; probe_mood = $random & 7; end
    //the probe
    ans_valid = 0;
    //(every 6,000 answers the probe waits until the unit is idle: then answers arrive at an empty unit)
    if (sent - drained_at >= 6000) begin
        if (idle) drained_at = sent;
    end else
    //(moods 4 and 5: nothing for the first half of the 700 clocks, so everything runs empty and "idle" shows)
    if (sent < sizes[0] && room_was[3] && (probe_mood != 3 || ($random & 3) == 0)
        && !(probe_mood >= 4 && probe_mood <= 5 && (clock % 700) < 350)) begin
        ans_valid = 1;
        {ans_miss, ans_place, ans_burst} = answers[sent];
        sent = sent + 1;
    end
    //the door: grants, and bursts coming back in order
    req_grant = (door_mood == 0) ? 1'b1 : (door_mood == 1) ? $random : (($random & 7) == 0);
    rd_valid = 0;
    if (returned < asked && return_at[returned] <= clock) begin
        rd_valid = 1;
        rd_data = texels_of(answers[miss_list[returned]][24:0]);
        returned = returned + 1;
    end
    //the cache's memories
    fill_done = 0;
    if (fill_valid && !fill_done) begin
        if (fill_wait == 0) begin fill_done = 1; fill_wait = $random & 3; end
        else fill_wait = fill_wait - 1;
    end
    //the queue's front and the texture unit: the front goes once done has reached its count
    front_valid = (front < sizes[1]);
    front_count = quads[front][15:0];
    if (front_valid && done_all >= quads[front]) begin
        if (front_wait == 0) begin
            front = front + 1;
            front_wait = (unit_mood == 0) ? 0 : (unit_mood == 1) ? ($random & 3) : (unit_mood == 2 && ($random & 255) == 0) ? 300 :
                         (unit_mood == 3 && ($random & 1023) == 0) ? 4000 : 0;      //(4,000: the records line fills up)
            front_valid = (front < sizes[1]);
            front_count = quads[front][15:0];
        end else front_wait = front_wait - 1;
    end else if (front_valid && fill_valid == 0 && dut_waiting_for_asker) waits_for_asker = waits_for_asker + 1;
end

initial begin
    $readmemh("build/cache_fill/answers.hex", answers);
    $readmemh("build/cache_fill/quads.hex", quads);
    $readmemh("build/cache_fill/sizes.hex", sizes);
    for (k = 0; k < sizes[0]; k = k + 1)
        if (answers[k][35]) begin miss_list[misses] = k; misses = misses + 1; end
    while (!(done_all == sizes[0] && front == sizes[1] && sent == sizes[0])) @(posedge clk);
    repeat (10) @(posedge clk);
    if (!idle) fail("not idle at the end");
    if (filled != misses || asked != misses) fail("fills or requests missing at the end");
    if (wrong == 0) $display("PASSED: every check is right (%0d answers, %0d fetched and filled, %0d quads; most bursts out %0d; clocks a fill waited for its quad: %0d; idle clocks: %0d; clocks with no room: %0d)",
                             sent, filled, front, most_out, waits_for_asker, idle_clocks, no_room);
    else $display("FAILED: %0d wrong", wrong);
    $finish;
end

initial begin
    #12000000;                           //(the whole test takes about 3 million ns)
    $display("FAILED: the test did not finish (%0d of %0d answers sent, done %0d, %0d fills, front quad %0d)", sent, sizes[0], done_all, filled, front);
    $finish;
end

endmodule
