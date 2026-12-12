// probe_tags_tb.v: probe_tags against the Python model (test/texture/tex_probe.py's Probe.answer), bit for bit.
// probe_tags_check.py writes build/probe_tags/in.hex (the questions, each with how it is offered: at once, after
// a gap, with "room" taken away first, or after the memory is emptied) and out.hex (the model's answers, in order).
// The bench offers each question and waits for "take"; every answer that comes out is compared with the next line.
// Run it with -DCOLLISION_JUNK too: a read of the place being written returns random junk, as the chip may.
`timescale 1ns / 1ps
module probe_tags_tb;

localparam COUNT = 40000;

reg clk = 0;
always #5 clk = ~clk;

reg [63:0] cases [0:COUNT-1];
reg [35:0] answers [0:COUNT-1];

reg empty = 0, have = 0, room = 1;
reg [63:0] now = 64'd0;
wire take, ans_valid, ans_miss, emptying;
wire [24:0] ans_burst;
wire [9:0] ans_place;

probe_tags dut (
    .clk(clk), .empty(empty), .have(have), .room(room), .take(take),
    .slot(now[7:0]), .level(now[11:8]), .bx(now[19:12]), .by(now[27:20]), .log2w(now[31:28]), .log2h(now[35:32]),
    .start(now[60:36]),
    .ans_valid(ans_valid), .ans_miss(ans_miss), .ans_burst(ans_burst), .ans_place(ans_place), .emptying(emptying)
);

integer sent = 0, checked = 0, wrong = 0, misses = 0, taken_in_a_row = 0, longest_run = 0;
integer i;
reg [63:0] next;

//the answers
always @(posedge clk) begin
    if (ans_valid) begin
        if (checked >= COUNT) begin
            wrong = wrong + 1;
            $display("FAIL: an answer too many");
        end else if ({ans_miss, ans_place, ans_burst} !== answers[checked]) begin
            wrong = wrong + 1;
            if (wrong <= 5)
                $display("FAIL: question %0d (%h): got miss %b place %h burst %h, the model says %b %h %h", checked,
                         cases[checked], ans_miss, ans_place, ans_burst, answers[checked][35], answers[checked][34:25],
                         answers[checked][24:0]);
        end
        if (ans_miss) misses = misses + 1;
        checked = checked + 1;
    end
end

//how many questions were taken on clocks in a row (the unit must keep up with one a clock)
always @(posedge clk) begin
    if (take) begin
        taken_in_a_row = taken_in_a_row + 1;
        if (taken_in_a_row > longest_run) longest_run = taken_in_a_row;
    end else taken_in_a_row = 0;
end

//the questions, one after the other (inputs change on the falling edge, so the unit sees them steady)
initial begin
    @(negedge clk);
    for (i = 0; i < COUNT; i = i + 1) begin
        next = cases[i];
        if (next[61]) begin              //empty first: let the stations run empty, then pulse "empty"
            have = 0; room = 1;
            repeat (8) @(negedge clk);
            //(every other time the question is already offered during the pulse: it must not be taken then)
            if (i[0]) begin now = next; have = 1; end
            empty = 1; @(negedge clk); empty = 0;
        end
        case (next[63:62])
            2'd1: begin have = 0; room = 1; @(negedge clk); end
            2'd2: begin have = 0; room = 1; repeat (3) @(negedge clk); end
            2'd3: begin now = next; have = 1; room = 0; repeat (2) @(negedge clk); end
            default: ;
        endcase
        now = next; have = 1; room = 1;
        @(posedge clk);
        while (!take) @(posedge clk);    //(take as it was just before this edge: what the unit acted on)
        sent = sent + 1;
        @(negedge clk);
    end
    have = 0;
    wait (checked == COUNT);
    repeat (8) @(posedge clk);
    if (wrong == 0) $display("PASSED: every check is right (%0d questions, %0d fetched, bit for bit; longest run of questions with no gap: %0d)",
                             checked, misses, longest_run);
    else $display("FAILED: %0d of %0d answers differ from the model", wrong, checked);
    $finish;
end

initial begin
    $readmemh("build/probe_tags/in.hex", cases);
    $readmemh("build/probe_tags/out.hex", answers);
    #8000000;                            //(the whole test takes about 1.5 million ns)
    $display("FAILED: the test did not finish (%0d of %0d questions taken, %0d answers)", sent, COUNT, checked);
    $finish;
end

endmodule
