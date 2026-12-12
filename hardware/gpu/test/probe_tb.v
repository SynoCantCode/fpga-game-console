// probe_tb.v: the whole probe (probe.v: filter, line, tag stage) against the Python model (test/texture/tex_probe.py).
// probe_check.py writes build/probe/in.hex (the quads, each with how it is sent), counts.hex (each quad's count of
// questions so far), answers.hex (the answer to every question, in order), sizes.hex (how many answers).
// The bench sends the quads (a quad a clock where the list says so), holds back while "nearly_full" is 1 (the way the
// raster's walker will: it stops 3 clocks after seeing it), and takes "room" away at random.
// Checked: every count (and that it comes exactly 2 clocks after its quad), every answer in order, that the line
// never overflows (a lost quad shows as wrong answers), and that "idle" is 1 only when every question sent has
// been answered (and is 1 at the end).
// Run it with -DCOLLISION_JUNK too.
`timescale 1ns / 1ps
module probe_tb;

localparam QUADS = 60000;
localparam MOST_ANSWERS = 240000;

reg clk = 0;
always #5 clk = ~clk;

reg [79:0] cases [0:QUADS-1];
reg [15:0] counts [0:QUADS-1];
reg [35:0] answers [0:MOST_ANSWERS-1];
reg [31:0] sizes [0:0];

reg empty = 0, valid = 0, room = 1;
reg [79:0] now = 80'd0;
wire count_valid, ans_valid, ans_miss, nearly_full, idle;
wire [15:0] count;
wire [24:0] ans_burst;
wire [9:0] ans_place;

probe dut (
    .clk(clk), .empty(empty), .valid(valid), .slot(now[7:0]), .level(now[11:8]),
    .bx0(now[19:12]), .bx1(now[27:20]), .by0(now[35:28]), .by1(now[43:36]),
    .log2w(now[47:44]), .log2h(now[51:48]), .start(now[76:52]), .room(room),
    .count_valid(count_valid), .count(count),
    .ans_valid(ans_valid), .ans_miss(ans_miss), .ans_burst(ans_burst), .ans_place(ans_place),
    .nearly_full(nearly_full), .idle(idle)
);

`ifndef NETLIST         //(looks inside the probe: Gowin's netlist has no such names)
wire [9:0] in_line = dut.write_at - dut.read_at;
`else
wire [9:0] in_line = 10'd0;
`endif
integer i, counted = 0, answered = 0, wrong = 0, misses = 0, held_back = 0, longest_line = 0, in_a_row = 0, longest_run = 0;
reg [79:0] next;
integer questions_sent = 0;            //the questions of every quad sent so far (from the model's counts)
reg [15:0] count_before = 16'd0;
reg [2:0] valid_was = 3'd0;              //valid on the last 3 rising edges
reg [2:0] full_seen = 3'd0;              //nearly_full on the last 3 rising edges (the walker's reaction time)

always @(posedge clk) begin
    //each quad's count, exactly 2 clocks after the quad
    if (count_valid !== valid_was[1]) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: count_valid %b, but a quad went in 2 clocks ago: %b (quad %0d)", count_valid, valid_was[1], counted);
    end
    if (count_valid) begin
        if (counted < QUADS && count !== counts[counted]) begin
            wrong = wrong + 1;
            if (wrong <= 5) $display("FAIL: quad %0d: count %0d, the model says %0d", counted, count, counts[counted]);
        end
        counted = counted + 1;
    end
    //each answer, in order
    if (ans_valid) begin
        if (answered >= sizes[0]) begin
            wrong = wrong + 1;
            if (wrong <= 5) $display("FAIL: an answer too many");
        end else if ({ans_miss, ans_place, ans_burst} !== answers[answered]) begin
            wrong = wrong + 1;
            if (wrong <= 5) $display("FAIL: answer %0d: got miss %b place %h burst %h, the model says %b %h %h", answered,
                                     ans_miss, ans_place, ans_burst, answers[answered][35], answers[answered][34:25], answers[answered][24:0]);
        end
        if (ans_miss) misses = misses + 1;
        answered = answered + 1;
    end
    //"idle" may only be 1 when every question sent so far has been answered
    if (idle && answered != questions_sent) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: idle with %0d of %0d questions answered", answered, questions_sent);
    end
    valid_was <= {valid_was[1:0], valid};
    full_seen <= {full_seen[1:0], nearly_full};
    if (valid) begin in_a_row = in_a_row + 1; if (in_a_row > longest_run) longest_run = in_a_row; end else in_a_row = 0;
    if (in_line > longest_line) longest_line = in_line;
    if (in_line > 10'd512) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: the line overflowed");
    end
    room <= ($random & 15) != 0 || (($random & 255) == 0);          //room away about 1 clock in 16
end

//the quads (inputs change on the falling edge)
initial begin
    $readmemh("build/probe/in.hex", cases);
    $readmemh("build/probe/counts.hex", counts);
    $readmemh("build/probe/answers.hex", answers);
    $readmemh("build/probe/sizes.hex", sizes);
    @(negedge clk);
    for (i = 0; i < QUADS; i = i + 1) begin
        next = cases[i];
        valid = 0;
        if (next[77]) begin              //empty first
            while (!idle) @(negedge clk);
            empty = 1; @(negedge clk); empty = 0;
            count_before = 16'd0;
        end
        case (next[79:78])
            2'd1: @(negedge clk);
            2'd2: repeat (5) @(negedge clk);
            2'd3: repeat (40) @(negedge clk);
            default: ;
        endcase
        while (full_seen[2]) begin held_back = held_back + 1; @(negedge clk); end
        now = next; valid = 1;
        questions_sent = questions_sent + ((counts[i] - count_before) & 16'hFFFF);
        count_before = counts[i];
        @(negedge clk);
    end
    valid = 0;
    while (!(answered == sizes[0] && counted == QUADS)) @(posedge clk);
    repeat (12) @(posedge clk);
    if (!idle) begin wrong = wrong + 1; $display("FAIL: not idle at the end"); end
    if (wrong == 0) $display("PASSED: every check is right (%0d quads, %0d questions, %0d fetched, bit for bit; longest run of quads with no gap %0d; longest line %0d; held back %0d clocks)",
                             counted, answered, misses, longest_run, longest_line, held_back);
    else $display("FAILED: %0d wrong (%0d quads, %0d answers)", wrong, counted, answered);
    $finish;
end

initial begin
    #30000000;
    $display("FAILED: the test did not finish (%0d quads counted, %0d answers of %0d)", counted, answered, sizes[0]);
    $finish;
end

endmodule
