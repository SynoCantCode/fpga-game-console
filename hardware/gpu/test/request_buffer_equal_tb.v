// request_buffer_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE 2-PLACE REQUEST BUFFER THE SAME CIRCUIT AS THE VERILOG? (memory/request_buffer.v, AS THE
// GPU'S CLOCK CROSSING USES IT: 320 bits wide = cmd, addr, data, mask.) The plain Verilog and Gowin's netlist of it
// (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock: in_ready, out_valid and out_data (out_data also while
// nothing is held: an empty slot copies in_data in both).
// The stimulus (the Verilog is the model): a sender that keeps its request up until it is taken, a taker that takes
// at once / half the time / 1 clock in 8 / not at all, their moods changing every 256 clocks (so empty, 1 held and
// full all last and all change into each other); a reset every 30,000 clocks; and 1 clock in 64 the sender breaks
// the rule and changes its data or drops its request while waiting.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module request_buffer_equal_tb;

    localparam WIDTH = 3 + 29 + 256 + 32;     // the crossing's REQ_WIDTH

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg in_valid = 0, out_ready = 0;
    reg [WIDTH-1:0] in_data = 0;
    wire [WIDTH+1:0] a, b;                    // a = the Verilog, b = Gowin's netlist: {out_data, out_valid, in_ready}

`define BUFFER_PORTS(o) ( \
        .clk(clk), .reset(reset), .in_valid(in_valid), .in_data(in_data), .in_ready(o[0]), \
        .out_valid(o[1]), .out_data(o[WIDTH+1:2]), .out_ready(out_ready))

    request_buffer #(.WIDTH(WIDTH)) verilog `BUFFER_PORTS(a);
    request_buffer_net netlist `BUFFER_PORTS(b);

    function keen(input [1:0] how);
        keen = (how == 0) ? 1'b1 : (how == 1) ? ($urandom % 2 == 0) : (how == 2) ? ($urandom % 8 == 0) : 1'b0;
    endfunction

    integer clocks = 0, different_clocks = 0, pushed = 0, popped = 0, full_clocks = 0, empty_clocks = 0;
    reg [1:0] in_mood = 0, out_mood = 0;
    //(compared from the clock after the first one with reset = 1: before it in_ready has no value yet: the reset
    // sets it to 1, so the chip starts it at 1 and this simulator at 0)
    reg reset_clocked = 0;
    always @(posedge clk) begin
        if (reset_clocked) clocks = clocks + 1;
        if (reset_clocked && a !== b) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 8)
                $display("  different at %0t: Verilog in_ready %b out_valid %b out_data %h, netlist in_ready %b out_valid %b out_data %h",
                         $time, a[0], a[1], a[WIDTH+1:2], b[0], b[1], b[WIDTH+1:2]);
        end
        pushed = pushed + (in_valid && a[0]);  popped = popped + (a[1] && out_ready);
        full_clocks = full_clocks + !a[0];  empty_clocks = empty_clocks + !a[1];
        if (clocks % 256 == 0) begin in_mood <= $urandom;  out_mood <= $urandom; end
        if (!in_valid || a[0] || $urandom % 64 == 0) begin
            in_valid <= keen(in_mood);
            in_data <= {10{$urandom}};
        end
        out_ready <= keen(out_mood);
        if (reset) reset_clocked = 1;
        reset <= (clocks < 3) || (clocks % 30000 == 29999);
    end

    initial begin
        $display("request_buffer (320 bits), Verilog against Gowin's netlist: 400,000 random clocks, every output on every clock");
        repeat (400000) @(posedge clk);
        #1;
        $display("Results: %0d clocks compared; %0d requests in, %0d out; full on %0d clocks, empty on %0d", clocks, pushed, popped, full_clocks, empty_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && pushed > 50000 && popped > 50000 && full_clocks > 20000 && empty_clocks > 20000)
            $display("PASSED: every check is right");
        else $display("FAILED");
        $finish;
    end

endmodule
