// line_ram_tb.v: line_ram (a line in block RAM whose front is always showing) against a plain list kept by the
// bench: random pushes and pops in changing moods (filling, emptying, a push and a pop every clock, nearly empty),
// a clear now and then. Checked on every clock: front_valid is 1 exactly when an entry pushed at least 2 clocks ago
// is still in the line... (the rule: an entry is visible from the second clock after its push), "front" is the
// oldest entry whenever front_valid is 1, and in_line is the count as it was a clock ago.
// Run it with -DCOLLISION_JUNK too.
`timescale 1ns / 1ps
module line_ram_tb;

`ifdef NETLIST          //(Gowin's netlist has the unit's own sizes built in: 36 bits, 512 places)
localparam WIDTH = 36;
localparam ADDR_BITS = 9;
`else
localparam WIDTH = 81;
localparam ADDR_BITS = 4;                //16 places: the line wraps around many times
`endif
localparam LIST = 4 << ADDR_BITS;        //the bench's own list (longer than the line ever gets)
localparam CLOCKS = 200000;

reg clk = 0;
always #5 clk = ~clk;

reg clear = 0, push = 0, pop = 0;
reg [WIDTH-1:0] in = 0;
wire [WIDTH-1:0] front;
wire front_valid;
wire [ADDR_BITS:0] in_line;

`ifdef NETLIST
line_ram dut (
`else
line_ram #(.WIDTH(WIDTH), .ADDR_BITS(ADDR_BITS)) dut (
`endif
    .clk(clk), .clear(clear), .push(push), .in(in), .pop(pop), .front(front), .front_valid(front_valid), .in_line(in_line)
);

//the bench's own list: the entries, and for each the clock it was pushed on
reg [WIDTH-1:0] list [0:LIST-1];
integer pushed_on [0:LIST-1];
integer head = 0, tail = 0;              //(list places head .. tail - 1, modulo LIST)
integer clock = 0, wrong = 0, pushes = 0, pops = 0, back_to_back = 0, fullest = 0, mood = 0, count_before = 0, k;
reg want_valid;

always @(posedge clk) begin
    //what the unit must show during this clock (before this edge's push / pop take effect)
    want_valid = (head != tail) && (pushed_on[head % LIST] <= clock - 2);
    if (front_valid !== want_valid) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: clock %0d: front_valid %b, should be %b (%0d in the list)", clock, front_valid, want_valid, tail - head);
    end else if (front_valid && front !== list[head % LIST]) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: clock %0d: front %h, should be %h", clock, front, list[head % LIST]);
    end
    if (in_line !== count_before[ADDR_BITS:0]) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: clock %0d: in_line %0d, should be %0d", clock, in_line, count_before);
    end
    count_before = tail - head;
    //this edge's actions, on the bench's list
    if (clear) begin head = 0; tail = 0; count_before = 0; end
    else begin
        if (pop) begin head = head + 1; pops = pops + 1; if (push) back_to_back = back_to_back + 1; end
        if (push) begin list[tail % LIST] = in; pushed_on[tail % LIST] = clock; tail = tail + 1; pushes = pushes + 1; end
    end
    if (tail - head > fullest) fullest = tail - head;
    clock = clock + 1;
end

//the next clock's inputs (on the falling edge: the bench's list is up to date)
always @(negedge clk) begin
    if (clock % 1000 == 0) mood = $random & 7;
    clear = (($random & 16'h3FFF) == 0);
    //a pop only when the front is showing (after this coming edge it is the unit's front_valid that counts: the
    //same thing, checked above)
    want_valid = (head != tail) && (pushed_on[head % LIST] <= clock - 2);
    case (mood)
        0: begin push = ($random & 3) != 0; pop = ($random & 3) == 0; end      //filling
        1: begin push = ($random & 3) == 0; pop = 1; end                        //emptying
        2, 3: begin push = 1; pop = 1; end                                      //a push and a pop every clock
        4: begin push = $random; pop = $random; end
        5: begin push = ($random & 7) == 0; pop = 1; end                        //nearly empty: entries pass straight through
        default: begin push = $random; pop = ($random & 1) && ($random & 1); end
    endcase
    if (tail - head >= (1 << ADDR_BITS)) push = 0;       //(never into a full line)
    if (!want_valid) pop = 0;
    if (clear) begin push = 0; pop = 0; end
    in = {$random, $random, $random};
    if (clock == CLOCKS) begin
        if (wrong == 0) $display("PASSED: every check is right (%0d clocks: %0d pushes, %0d pops, %0d clocks with both; fullest %0d of %0d)",
                                 clock, pushes, pops, back_to_back, fullest, 1 << ADDR_BITS);
        else $display("FAILED: %0d wrong", wrong);
        $finish;
    end
end

endmodule
