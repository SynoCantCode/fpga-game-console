// fog_split_equal_tb.v (2026-12-04)
// The fog unit against its earlier form (build/oldnew/old_fog_net.v, the module renamed fog_net): random q, fogged,
// colours, THE SPLIT, fog colour and table rows, and EVERY output compared on EVERY clock (pixels_out, term_out,
// grey_out). The older equal benches keep split_in at 0 and compare pixels_out only.
//   sh test/verilate.sh fog_split_equal_tb fog.v build/oldnew/old_fog_net.v test/fog_split_equal_tb.v
`timescale 1ns / 1ps
module fog_split_equal_tb;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [31:0] q_in = 0;
    reg fogged_in = 0, split_in = 0, table_write = 0;
    reg [4*32-1:0] pixels_in = 0;
    reg [23:0] fog_colour = 0;
    reg [7:0] table_row = 0;
    reg [15:0] table_word = 0;
    wire [4*32-1:0] p_new, p_old;
    wire [23:0] t_new, t_old;
    wire [7:0] g_new, g_old;

    fog unit (.clk(clk), .q_in(q_in), .fogged_in(fogged_in), .pixels_in(pixels_in), .split_in(split_in),
        .pixels_out(p_new), .term_out(t_new), .grey_out(g_new), .fog_colour(fog_colour), .table_write(table_write),
        .table_row(table_row), .table_word(table_word));
    fog_net unit_net (.clk(clk), .q_in(q_in), .fogged_in(fogged_in), .pixels_in(pixels_in), .split_in(split_in),
        .pixels_out(p_old), .term_out(t_old), .grey_out(g_old), .fog_colour(fog_colour), .table_write(table_write),
        .table_row(table_row), .table_word(table_word));

    integer clocks = 0, different = 0, k;
    always @(posedge clk) begin
        clocks <= clocks + 1;
        if (clocks > 40 && (p_new !== p_old || t_new !== t_old || g_new !== g_old)) begin
            if (different < 8) $display("  different at clock %0d: pixels %h / %h  term %h / %h  grey %h / %h",
                                        clocks, p_new, p_old, t_new, t_old, g_new, g_old);
            different <= different + 1;
        end
    end

    initial begin
        // fill the whole table first (both copies see the same rows)
        for (k = 0; k < 256; k = k + 1) begin
            @(negedge clk); table_write = 1; table_row = k; table_word = $random;
        end
        @(negedge clk); table_write = 0;
        for (k = 0; k < 400000; k = k + 1) begin
            @(negedge clk);
            case ($random & 3)
                0: q_in = $random;
                1: q_in = $random >> ($random & 31);
                2: q_in = 0;
                3: q_in = 32'hFFFFFFFF >> ($random & 31);
            endcase
            fogged_in = ($random & 7) != 0;
            split_in = $random;
            pixels_in = {$random, $random, $random, $random};
            if (($random & 1023) == 0) fog_colour = $random;
            table_write = (($random & 255) == 0);
            table_row = $random; table_word = $random;
        end
        repeat (40) @(negedge clk);
        $display("Results: %0d clocks compared, %0d different", clocks - 40, different);
        if (different == 0) $display("PASSED"); else $display("FAILED");
        $finish;
    end
endmodule
