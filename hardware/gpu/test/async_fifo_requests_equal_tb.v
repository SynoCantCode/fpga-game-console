// async_fifo_requests_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE TWO-CLOCK FIFO THE SAME CIRCUIT AS THE VERILOG? (memory/async_fifo.v, AS THE GPU'S CLOCK
// CROSSING USES IT FOR ITS REQUESTS: WIDTH 320, ADDR_BITS 4, SMALL 1 = LUT memories.)
// The plain Verilog and Gowin's netlist of it (its modules renamed with "_net" at the end by
// tools/part_netlist_check.py) stand side by side and get exactly the same inputs; the write side's outputs (full,
// write_count) are compared on every write clock, the read side's (empty, read_data) on every read clock.
// read_data is compared only while the FIFO is NOT empty: while it is empty the register may catch a slot in the
// middle of being written (see the part's comment), and nothing looks at it then; those clocks are counted apart.
// The stimulus (the Verilog is the model): two clocks that are not related (10.000 ns and 7.402 ns; half way through
// they trade places, so each side is the fast one for a while); a writer and a reader that are each keen all the
// time / half the time / 1 clock in 8 / not at all, their moods changing every 512 write clocks (so the FIFO runs
// empty, runs full and sits in between); the writer also tries while it is full and the reader while it is empty;
// both resets together every 50,000 write clocks.
// NOT MODELLED: a pointer bit caught in the middle of changing (a simulator has no such thing).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module async_fifo_requests_equal_tb;

    localparam WIDTH = 320, ADDR_BITS = 4, SMALL = 1;

    reg write_clk = 0, read_clk = 0;
    real write_half = 5.000, read_half = 3.701;
    always #(write_half) write_clk = ~write_clk;
    initial begin #0.013; forever #(read_half) read_clk = ~read_clk; end
    reg write_reset = 1, read_reset = 1;

    reg write_en = 0, read_en = 0;
    reg [WIDTH-1:0] write_data = 0;
    wire a_full, b_full, a_empty, b_empty;    // a = the Verilog, b = Gowin's netlist
    wire [ADDR_BITS:0] a_count, b_count;
    wire [WIDTH-1:0] a_data, b_data;

`define FIFO_PORTS(o) (         .write_clk(write_clk), .write_reset(write_reset), .write_en(write_en), .write_data(write_data),         .full(o``_full), .write_count(o``_count),         .read_clk(read_clk), .read_reset(read_reset), .read_en(read_en), .read_data(o``_data), .empty(o``_empty))

    async_fifo #(.WIDTH(WIDTH), .ADDR_BITS(ADDR_BITS), .SMALL(SMALL)) verilog `FIFO_PORTS(a);
    async_fifo_net netlist `FIFO_PORTS(b);

    function keen(input [1:0] how);
        keen = (how == 0) ? 1'b1 : (how == 1) ? ($urandom % 2 == 0) : (how == 2) ? ($urandom % 8 == 0) : 1'b0;
    endfunction

    integer write_clocks = 0, read_clocks = 0, different_clocks = 0, different_while_empty = 0;
    integer written = 0, taken = 0, full_clocks = 0, empty_clocks = 0, most = 0;
    reg [1:0] write_mood = 0, read_mood = 0;
    reg reset_want = 1;
    always @(posedge write_clk) begin
        write_clocks = write_clocks + 1;
        if (a_full !== b_full || a_count !== b_count) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 8)
                $display("  different at %0t (write side): Verilog full %b count %0d, netlist full %b count %0d", $time, a_full, a_count, b_full, b_count);
        end
        written = written + (write_en && !a_full && !write_reset);  full_clocks = full_clocks + a_full;
        if (a_count > most) most = a_count;
        if (write_clocks % 512 == 0) begin write_mood <= $urandom;  read_mood <= $urandom; end
        write_en <= keen(write_mood);
        write_data <= {10{$urandom}};
        reset_want <= (write_clocks < 4) || (write_clocks % 50000 >= 49996);
        write_reset <= reset_want;
    end
    always @(posedge read_clk) begin
        read_clocks = read_clocks + 1;
        if (a_empty !== b_empty || (!a_empty && a_data !== b_data)) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 8)
                $display("  different at %0t (read side): Verilog empty %b data %h, netlist empty %b data %h", $time, a_empty, a_data, b_empty, b_data);
        end
        if (a_empty && a_data !== b_data) different_while_empty = different_while_empty + 1;
        taken = taken + (read_en && !a_empty && !read_reset);  empty_clocks = empty_clocks + a_empty;
        read_en <= keen(read_mood);
        read_reset <= reset_want;
    end

    initial begin
        $display("async_fifo (320 bits, ADDR_BITS 4, SMALL 1), Verilog against Gowin's netlist: 600,000 write clocks, every output on every clock of its side");
        repeat (300000) @(posedge write_clk);
        @(negedge write_clk); @(negedge read_clk);
        write_half = 3.701;  read_half = 5.000;                   //(the sides trade speeds)
        repeat (300000) @(posedge write_clk);
        #1;
        $display("Results: %0d write clocks and %0d read clocks compared; %0d entries written, %0d taken; full on %0d write clocks, empty on %0d read clocks; most entries in %0d",
                 write_clocks, read_clocks, written, taken, full_clocks, empty_clocks, most);
        $display("  (read_data not the same while EMPTY, when nothing looks at it: %0d read clocks)", different_while_empty);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && written > 50000 && taken > 50000 && full_clocks > 5000 && empty_clocks > 5000 && most == (1 << ADDR_BITS))
            $display("PASSED: every check is right");
        else $display("FAILED");
        $finish;
    end

endmodule
