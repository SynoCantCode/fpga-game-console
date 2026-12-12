// display_pll_tb.v
// Test for pll/display_pll.v (made by Gowin's generator), using Gowin's simulation stand-in for the PLL.
// Feeds it the board's 50 MHz, waits for lock, then measures the two clocks it makes:
//   clkout0 must be 74.25 MHz (the pixel clock), clkout1 371.25 MHz (5x, for the serializers).
// Run it with run_tests.sh in this folder.
`timescale 1ns / 1ps

module display_pll_tb;

    GSR GSR (.GSRI(1'b1));   // Gowin's global reset, expected by the stand-ins (1 = not resetting)

    // ---- The board's crystal: 50 MHz = one tick every 20 ns ----
    reg crystal = 0;
    always #10 crystal = ~crystal;

    // ---- The block being tested ----
    wire lock, pixel_clk, serial_clk;
    display_pll pll (.clkin(crystal), .lock(lock), .clkout0(pixel_clk), .clkout1(serial_clk));

    // ---- Reporting helper ----
    // Allows 0.05% off: Gowin's PLL stand-in can only step time in whole picoseconds, so a 371.25 MHz clock
    // (a tick every 2.6936 ns) gets rounded to 2.694 ns in simulation. The real PLL has no such rounding.
    integer failures = 0;

    task check_mhz(input string what, input real got_mhz, input real expected_mhz);
        if (got_mhz > expected_mhz * 0.9995 && got_mhz < expected_mhz * 1.0005) begin
            $display("  ok    %0s: %0.3f MHz", what, got_mhz);
        end else begin
            $display("  FAIL  %0s: got %0.3f MHz, expected %0.3f MHz", what, got_mhz, expected_mhz);
            failures = failures + 1;
        end
    endtask

    // ---- Measure a clock: time 1000 of its rising edges ----
    realtime start, stop;

    task measure(input integer which, output real mhz);
        begin
            if (which == 0) begin
                @(posedge pixel_clk); start = $realtime;
                repeat (1000) @(posedge pixel_clk); stop = $realtime;
            end else begin
                @(posedge serial_clk); start = $realtime;
                repeat (1000) @(posedge serial_clk); stop = $realtime;
            end
            mhz = 1000.0 / ((stop - start) / 1000.0);   // 1000 ticks in (stop - start) ns
        end
    endtask

    // ---- The test itself ----
    real pixel_mhz, serial_mhz;

    initial begin
        $display("display_pll test: 50 MHz in");

        fork
            begin wait (lock === 1'b1); end
            begin #200000; end   // give up after 200 microseconds
        join_any
        if (lock !== 1'b1) begin
            $display("  FAIL  the PLL never locked");
            failures = failures + 1;
        end else begin
            $display("  ok    locked after %0.1f microseconds", $realtime / 1000.0);
            measure(0, pixel_mhz);  check_mhz("clkout0 (pixel clock)", pixel_mhz, 74.1667);
            measure(1, serial_mhz); check_mhz("clkout1 (serial clock, 5x)", serial_mhz, 370.8333);
        end

        $display("");
        if (failures == 0) $display("PASSED: every check is right");
        else               $display("FAILED: %0d check(s) wrong", failures);
        $finish;
    end

endmodule
