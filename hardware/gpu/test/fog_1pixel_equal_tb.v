// fog_1pixel_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE FOG UNIT THE SAME CIRCUIT AS THE VERILOG? The plain Verilog fog and Gowin's netlist of it
// (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and the fogged pixels (the one output) are compared on EVERY clock.
// The stimulus is fog_tb.v's (this file is that bench with the netlist added by tools/make_equal_bench.py): 12 groups
// of 1,000 quads from test/fog/make_fog_vectors.py: random q values with every doubling and its edges, random and
// real tables (so NON-ZERO tables: each group writes all 256 rows), all fog, no fog, fogged and not; a new quad every
// clock. The Verilog is also checked against test/fog/fog_model.py as before; both must hold.
// This bench: AS THE RASTER USES IT (PIXELS 1, WAIT 9): each quad's first colour only (the vectors' pixel 0).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both; the
// quad list has no end marker there, so the zero quads after the real ones are run too: 65,536 in all).
`timescale 1ns / 1ps

module fog_1pixel_equal_tb;

    localparam WAIT = 9, MAX_GROUPS = 64, MAX_QUADS = 65536;
    localparam LATE = WAIT + 4;                    // the pixels come this many clocks after their q
    localparam OUT = 3;                            // the fogged pixels come this many clocks after the pixels (3 since 2026-11-15)

    reg clk = 0;
    always #5 clk = ~clk;

    reg [4119:0] tables [0:MAX_GROUPS-1];
    reg [171:0] quads [0:MAX_QUADS-1];
    reg [127:0] expected [0:MAX_QUADS-1];
    integer n_quads;

    reg [31:0] q_in = 0;  reg fogged_in = 0;  reg [31:0] pixels_in = 0;
    wire [31:0] pixels_out;
    reg [23:0] fog_colour = 0;
    reg table_write = 0;  reg [7:0] table_row = 0;  reg [15:0] table_word = 0;

    fog #(.PIXELS(1), .WAIT(WAIT)) unit (
        .clk(clk), .q_in(q_in), .fogged_in(fogged_in), .pixels_in(pixels_in), .split_in(1'b0), .pixels_out(pixels_out),
        .fog_colour(fog_colour), .table_write(table_write), .table_row(table_row), .table_word(table_word)
    );

    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire [31:0] n_pixels_out;
    fog_net unit_net (.clk(clk), .q_in(q_in), .fogged_in(fogged_in), .pixels_in(pixels_in), .split_in(1'b0),
        .pixels_out(n_pixels_out), .fog_colour(fog_colour), .table_write(table_write), .table_row(table_row),
        .table_word(table_word));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    always @(posedge clk) begin
        equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (pixels_out !== n_pixels_out) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, pixels_out: Verilog %h, netlist %h", $time, pixels_out, n_pixels_out);
        end
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (1 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


    task tick;
        begin @(posedge clk); #1; end
    endtask

    integer group, first, last, t, r, checked = 0, wrong = 0, changed = 0;
    initial begin
        $readmemh("build/fog/fog_tables.hex", tables);
        $readmemh("build/fog/fog_quads.hex", quads);
        $readmemh("build/fog/fog_expected.hex", expected);
        n_quads = 0;
        while (n_quads < MAX_QUADS && quads[n_quads] !== 172'bx) n_quads = n_quads + 1;
        $display("fog test: %0d quads", n_quads);
        first = 0;
        while (first < n_quads) begin
            // this group: quads first .. last
            group = quads[first][7:0];
            last = first;
            while (last + 1 < n_quads && quads[last + 1][7:0] == group) last = last + 1;
            // its table and fog colour, through the write port (the unit is empty now)
            fog_colour = tables[group][4119:4096];
            for (r = 0; r < 256; r = r + 1) begin
                table_write = 1;  table_row = r[7:0];  table_word = tables[group][16 * r +: 16];
                tick;
            end
            table_write = 0;
            changed = changed + 1;
            // clock t: quad (first + t) gives its q; quad (first + t - LATE) gives its pixels; the fogged pixels of
            // quad (first + t - LATE - OUT) have come out
            for (t = 0; t <= (last - first) + LATE + OUT; t = t + 1) begin
                if (first + t <= last) begin
                    q_in = quads[first + t][40:9];  fogged_in = quads[first + t][8];
                end else begin
                    q_in = 0;  fogged_in = 0;
                end
                if (t >= LATE && first + t - LATE <= last) pixels_in = quads[first + t - LATE][72:41];
                else pixels_in = 0;
                if (t >= LATE + OUT && first + t - LATE - OUT <= last) begin
                    if (pixels_out !== expected[first + t - LATE - OUT][31:0]) begin
                        wrong = wrong + 1;
                        if (wrong <= 10) $display("  WRONG quad %0d: got %h, the reference says %h", first + t - LATE - OUT,
                                                  pixels_out, expected[first + t - LATE - OUT][31:0]);
                    end
                    checked = checked + 1;
                end
                tick;
            end
            first = last + 1;
        end
        $display("  quads checked: %0d, wrong: %0d (tables set: %0d)", checked, wrong, changed);
        if (checked == n_quads && n_quads > 0 && wrong == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end
        else $display("the Verilog's own checks: WRONG");
        $finish;
    end

endmodule
