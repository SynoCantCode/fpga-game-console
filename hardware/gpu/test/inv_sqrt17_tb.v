`timescale 1ns/1ps
// inv_sqrt17_tb.v (2026-11-15): the 17-bit inverse square root vs light_model.py inv_sqrt_v3, every number exactly
// The numbers come from test/lighting/make_inv_sqrt_vectors.py (build/light/inv_sqrt17_vectors.hex). The line stops
// at random ("advance" = 0 on ~1 clock in 4), to check that nothing moves or gets lost while it waits.
module inv_sqrt17_tb;
    reg clk = 0; always #5 clk = !clk;
    localparam MAX = 40000;
    reg [35:0] v_list [0:MAX-1];
    reg [31:0] y_list [0:MAX-1];
    reg [7:0] half_list [0:MAX-1];
    reg [35:0] v; reg valid_in = 0; reg advance = 0;
    wire [17:0] y; wire [5:0] half; wire valid_out;
    inv_sqrt17 dut (.clk(clk), .advance(advance), .v(v), .valid_in(valid_in), .y(y), .half(half), .valid_out(valid_out));
    integer fd, n = 0, sent = 0, got = 0, bad = 0, r, seed = 5;
    reg [35:0] a; reg [31:0] b; reg [7:0] c;
    initial begin
        fd = $fopen("build/light/inv_sqrt17_vectors.hex", "r");
        while (!$feof(fd) && n < MAX) begin
            r = $fscanf(fd, "%h %h %h\n", a, b, c);
            if (r == 3) begin v_list[n] = a; y_list[n] = b; half_list[n] = c; n = n + 1; end
        end
        $fclose(fd);
        v = 1;
        while (got < n) begin
            @(negedge clk);
            advance = ($random(seed) & 3) != 0;
            if (advance) begin
                if (sent < n) begin v = v_list[sent]; valid_in = 1; sent = sent + 1; end
                else begin v = 1; valid_in = 0; end
            end
            @(posedge clk); #1;
            if (advance && valid_out) begin
                if (y !== y_list[got][17:0] || half !== half_list[got][5:0]) begin
                    bad = bad + 1;
                    if (bad <= 5) $display("  v %h: got y %h half %0d, want y %h half %0d", v_list[got], y, half, y_list[got], half_list[got]);
                end
                got = got + 1;
            end
        end
        $display("inv_sqrt17: %0d numbers, %0d different from light_model.py: %s", n, bad, bad == 0 ? "PASS" : "FAIL");
        if (bad == 0) $display("PASSED: every check is right"); else $display("FAILED: %0d wrong", bad);   // (the gate counts this line)
        $finish;
    end
endmodule
