// gpu_perf_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE GPU'S SPEED COUNTERS THE SAME CIRCUIT AS THE VERILOG? The plain Verilog gpu_perf and
// Gowin's netlist of it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by
// side, get exactly the same inputs, and the one output (the chosen counter's value) is compared on EVERY clock.
// Why: gpu_perf had no test bench of its own.
// The stimulus (the Verilog is the model): frames started and finished at random (the back half's about every 300
// clocks, the front half's about every 150; starts while a frame is on and "done" with no frame on happen too), the
// 5 "what is happening" bits at random (each kept for a while), the counter chosen at random every clock, a reset
// every 100,000 clocks. Now and then a LONG frame (70,000 clocks) so the counts get past 16 bits.
// NOT REACHED: counts past 17 bits (the counters are 32 bits wide; a real frame is about 1.2 million clocks).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module gpu_perf_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg draw_start = 0, draw_done = 0, front_begin = 0, front_done = 0;
    reg [4:0] state_bits = 0;
    reg [2:0] select = 0;
    wire [31:0] a, b;                         // a = the Verilog, b = Gowin's netlist

`define PERF_PORTS(o) ( \
        .clk(clk), .reset(reset), .draw_start(draw_start), .draw_done(draw_done), .front_begin(front_begin), \
        .front_done(front_done), .state_bits(state_bits), .select(select), .value(o))

    gpu_perf verilog `PERF_PORTS(a);
    gpu_perf_net netlist `PERF_PORTS(b);

    integer clocks = 0, different_clocks = 0, nonzero = 0, biggest = 0, k;
    reg calm = 0;                             //a long frame: no starts, no dones
    always @(posedge clk) begin
        clocks = clocks + 1;
        if (a !== b) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 8)
                $display("  different at %0t: counter %0d (chosen a clock ago): Verilog %h, netlist %h", $time, select, a, b);
        end
        if (a != 0) nonzero = nonzero + 1;
        if (a > biggest) biggest = a;
        calm <= (clocks % 150000 >= 20000 && clocks % 150000 < 90000);
        draw_start <= !calm && ($urandom % 300 == 0);
        draw_done <= !calm && ($urandom % 200 == 0);
        front_begin <= !calm && ($urandom % 150 == 0);
        front_done <= !calm && ($urandom % 100 == 0);
        for (k = 0; k < 5; k = k + 1) if ($urandom % 8 == 0) state_bits[k] <= $urandom;
        select <= $urandom;
        reset <= (clocks < 3) || (clocks % 100000 == 99999);
    end

    initial begin
        $display("gpu_perf, Verilog against Gowin's netlist: 400,000 random clocks, the value on every clock");
        repeat (400000) @(posedge clk);
        #1;
        $display("Results: %0d clocks compared; the value was not 0 on %0d of them; the biggest count %0d", clocks, nonzero, biggest);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && nonzero > 100000 && biggest > 65536) $display("PASSED: every check is right");
        else $display("FAILED");
        $finish;
    end

endmodule
