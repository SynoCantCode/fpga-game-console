//console_top.v
//The console's real top file: the one design the chip runs. It owns the board's pins and connects the parts.
//Right now: the CPU, the GPU, the display and the memory side together.
//  crystal -> display PLL -> video_timing -> frame_reader <- memory_arbiter <- DDR3 (Gowin's memory controller)
//                                                frame_reader -> 3 x tmds_encoder -> hdmi_output -> HDMI port
//  CPU (Gowin's AE350 system, the hard RISC-V) -> its memory bus (AHB) -> cpu_memory_bridge -> memory_arbiter
//  The CPU boots from the SPI flash (6 MB in); its serial port (UART2) is the board's serial line to the PC
//  GPU (hardware/gpu/gpu.v) -> memory_arbiter; it draws into a free one of 3 frame buffers (frame_buffers.v keeps
//  track), and the frame reader shows the newest finished one
//  The CPU's programs (programs/) put command lists in DDR3 and ring the GPU's doorbell through the device hub
//Arbiter ports: 1 = frame reader (display), 2 = GPU, 3 = CPU; 0 and 4 (the DMA, later) unused.

module console_top (
    input wire clk_50,                 //the board's 50 MHz crystal
    output wire uart_tx,               //the serial line to the PC
    input wire uart_rx,                //the serial line from the PC
    output wire led,                   //the CPU's GPIO pin 0 (lit when 0)

    //Sound: I2S to the dock's PT8211 DAC (-> the 3.5 mm jack), and the dock's speaker amp switch (1 = off)
    output wire audio_bck,
    output wire audio_ws,
    output wire audio_din,
    output wire audio_amp_off,

    //(2026-12-05) EVERY expansion pin: the two PMOD sockets (bits 0 - 15) and the J13 header (bits 16 - 53), each
    //under the CPU's control (io/expansion_pins.v, slot 10; pin table: docs/hardware/wiring/EXPANSION_PINS.md)
    inout wire [53:0] expansion,

    //The dock's micro SD slot (1-bit SD mode)
    output wire sd_clk,
    inout wire sd_cmd,
    inout wire sd_dat0,

    //The flash chip (the CPU's instruction memory; the same chip the FPGA's design loads from)
    inout wire flash_clk,
    inout wire flash_cs_n,
    inout wire flash_mosi,
    inout wire flash_miso,
    inout wire flash_wp_n,
    inout wire flash_hold_n,

    //HDMI
    output wire [2:0] tmds_data_p,
    output wire [2:0] tmds_data_n,
    output wire tmds_clock_p,
    output wire tmds_clock_n,

    //DDR3
    output wire [14:0] ddr_addr,
    output wire [2:0] ddr_bank,
    output wire ddr_cs,
    output wire ddr_ras,
    output wire ddr_cas,
    output wire ddr_we,
    output wire ddr_ck,
    output wire ddr_ck_n,
    output wire ddr_cke,
    output wire ddr_odt,
    output wire ddr_reset_n,
    output wire [3:0] ddr_dm,
    inout wire [31:0] ddr_dq,
    inout wire [3:0] ddr_dqs,
    inout wire [3:0] ddr_dqs_n
);

//===== Power-on: hold the PLLs and the memory controller in reset for a moment =====
reg [7:0] power_on_count = 0;
wire powered_up = (power_on_count == 8'd255);

always @(posedge clk_50) begin
    if (!powered_up)
        power_on_count <= power_on_count + 1;
end

//===== The display's clocks: 74.17 MHz pixel + 370.8 MHz serial =====
wire pixel_clk, serial_clk, display_pll_locked;

display_pll pll (
    .clkin(clk_50), .clkout0(pixel_clk), .clkout1(serial_clk), .lock(display_pll_locked)
);

reg [1:0] pixel_reset_delay = 2'b11;

always @(posedge pixel_clk or negedge display_pll_locked) begin
    if (!display_pll_locked)
        pixel_reset_delay <= 2'b11;
    else
        pixel_reset_delay <= {pixel_reset_delay[0], 1'b0};
end

wire pixel_reset = pixel_reset_delay[1];

//===== The memory side: DDR3 PLL (400 MHz) + Gowin's memory controller (gives us clk_100) =====
wire memory_clk, ddr_pll_lock, pll_stop;

Gowin_PLL ddr_pll (
    .clkin(clk_50), .init_clk(clk_50), .reset(!powered_up),
    .enclk0(1'b1), .enclk1(1'b1), .enclk2(pll_stop),
    .clkout0(), .clkout1(), .clkout2(memory_clk),
    .lock(ddr_pll_lock)
);

wire clk_100;
wire calibrated;
wire cmd_ready, cmd_en, wr_data_rdy, wr_data_en, wr_data_end, mem_rd_valid;
wire [2:0] cmd;
wire [28:0] addr;
wire [255:0] wr_data, mem_rd_data;
wire [31:0] wr_data_mask;

DDR3_Memory_Interface_Top memory_controller (
    .clk(clk_50), .memory_clk(memory_clk), .pll_lock(ddr_pll_lock), .pll_stop(pll_stop), .rst_n(powered_up),
    .clk_out(clk_100), .ddr_rst(), .init_calib_complete(calibrated),
    .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
    .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_data_en), .wr_data_end(wr_data_end),
    .wr_data_mask(wr_data_mask),
    .rd_data(mem_rd_data), .rd_data_valid(mem_rd_valid), .rd_data_end(),
    .sr_req(1'b0), .ref_req(1'b0), .sr_ack(), .ref_ack(), .burst(1'b0),
    .O_ddr_addr(ddr_addr), .O_ddr_ba(ddr_bank), .O_ddr_cs_n(ddr_cs), .O_ddr_ras_n(ddr_ras),
    .O_ddr_cas_n(ddr_cas), .O_ddr_we_n(ddr_we), .O_ddr_clk(ddr_ck), .O_ddr_clk_n(ddr_ck_n),
    .O_ddr_cke(ddr_cke), .O_ddr_odt(ddr_odt), .O_ddr_reset_n(ddr_reset_n), .O_ddr_dqm(ddr_dm),
    .IO_ddr_dq(ddr_dq), .IO_ddr_dqs(ddr_dqs), .IO_ddr_dqs_n(ddr_dqs_n)
);

//The memory side stays in reset until the memory controller is calibrated (let go in step with clk_100)
reg [1:0] mem_reset_delay = 2'b11;

always @(posedge clk_100)
    mem_reset_delay <= {mem_reset_delay[0], !(powered_up && calibrated)};

wire mem_reset = mem_reset_delay[1];

//===== The arbiter: 5 ports =====
wire [4:0] req, grant, rd_valid;
wire [255:0] rd_data;
wire [2:0] reader_cmd, cpu_cmd;
wire [28:0] reader_addr, cpu_addr;
wire [255:0] cpu_data;
wire [31:0] cpu_mask;
wire [2:0] gpu_cmd;
wire [28:0] gpu_addr;
wire [255:0] gpu_data;
wire [31:0] gpu_mask;

assign req[0] = 1'b0;      //refresh: done inside Gowin's controller
assign req[4] = 1'b0;      //the DMA: not built yet

memory_arbiter #(.PORTS(5)) arbiter (
    .clk(clk_100), .reset(mem_reset),
    .req(req),
    .port_cmd({3'b001, cpu_cmd, gpu_cmd, reader_cmd, 3'b001}),
    .port_addr({29'd0, cpu_addr, gpu_addr, reader_addr, 29'd0}),
    .port_wr_data({256'd0, cpu_data, gpu_data, 256'd0, 256'd0}),
    .port_wr_mask({32'd0, cpu_mask, gpu_mask, 32'd0, 32'd0}),
    .grant(grant), .rd_valid(rd_valid), .rd_data(rd_data),
    .cmd_ready(cmd_ready), .cmd_en(cmd_en), .cmd(cmd), .addr(addr),
    .wr_data_rdy(wr_data_rdy), .wr_data_en(wr_data_en), .wr_data_end(wr_data_end),
    .wr_data(wr_data), .wr_data_mask(wr_data_mask),
    .mem_rd_valid(mem_rd_valid), .mem_rd_data(mem_rd_data)
);

//===== Port 3: the CPU (Gowin's AE350 system) through the memory bridge =====
//Its clocks: 800 MHz core, 50 MHz device buses, 10 MHz RTC (the CPU's own PLL). Its memory bus runs on clk_100,
//the memory side's clock, so the bridge and the arbiter tick together with it (no clock crossing)
wire cpu_core_clk, cpu_bus_clk, cpu_apb_clk, cpu_rtc_clk;

cpu_pll cpu_clocks (
    .clkin(clk_50),
    .clkout0(), .clkout1(cpu_core_clk), .clkout2(cpu_bus_clk), .clkout3(cpu_apb_clk), .clkout4(cpu_rtc_clk),
    .enclk0(1'b1), .enclk1(1'b1), .enclk2(1'b1), .enclk3(1'b1), .enclk4(1'b1)
);

//The CPU starts once the memory is ready (its program runs from flash, but its data lives in DDR3)
wire cpu_reset_n = !mem_reset;

//===== Our interrupt lines into the CPU's interrupt controller (the PLIC), 2026-12-08 =====
//EXT_INT bit 0 = "GP0" = PLIC source 4; bits 1 - 15 = "GP1 - GP15" = sources 11 - 25 (Gowin MUG1029 table 4-2).
//Bit 0: the C6 link's line (io/spi_link.v: attn_seen AND its enable bit, a level that stays up until software clears
//it). The link runs on gpu_clk and the PLIC on the CPU's bus clock, two unrelated clocks, so the line passes through
//2 flip-flops on the bus clock first.
//Bit 1: SD controller B (the breakout), bit 2: SD controller A (the dock's slot), 2026-12-11 (io/sd_controller.v:
//(IRQ_STATUS AND IRQ_ENABLE) != 0, a level until software clears it). Also on gpu_clk: 2 flip-flops each.
wire link_interrupt;
(* syn_preserve = 1 *) reg link_interrupt_1, link_interrupt_2;
always @(posedge cpu_bus_clk) begin
    link_interrupt_1 <= link_interrupt;
    link_interrupt_2 <= link_interrupt_1;
end
wire sdb_interrupt;
(* syn_preserve = 1 *) reg sdb_interrupt_1, sdb_interrupt_2;
always @(posedge cpu_bus_clk) begin
    sdb_interrupt_1 <= sdb_interrupt;
    sdb_interrupt_2 <= sdb_interrupt_1;
end
wire sda_interrupt;
(* syn_preserve = 1 *) reg sda_interrupt_1, sda_interrupt_2;
always @(posedge cpu_bus_clk) begin
    sda_interrupt_1 <= sda_interrupt;
    sda_interrupt_2 <= sda_interrupt_1;
end
wire [15:0] ext_int = {13'd0, sda_interrupt_2, sdb_interrupt_2, link_interrupt_2};

//The CPU's fast device window (AHB, 32 bits, 50 MHz) -> the device hub
wire hub_hsel, hub_hwrite, hub_hready, hub_hresp, hub_hrstn;
wire [31:0] hub_haddr, hub_hwdata, hub_hrdata;
wire [1:0] hub_htrans;

//The CPU's memory bus (AHB, 64 bits)
wire [31:0] cpu_haddr;
wire [1:0] cpu_htrans;
wire cpu_hwrite;
wire [2:0] cpu_hsize;
wire [63:0] cpu_hwdata, cpu_hrdata;
wire cpu_hready, cpu_hresp;

wire [31:0] cpu_gpio_out;

RiscV_AE350_SOC_Top cpu (
    //instruction memory: the flash chip
    .FLASH_SPI_CSN(flash_cs_n), .FLASH_SPI_MISO(flash_miso), .FLASH_SPI_MOSI(flash_mosi),
    .FLASH_SPI_CLK(flash_clk), .FLASH_SPI_HOLDN(flash_hold_n), .FLASH_SPI_WPN(flash_wp_n),
    //data memory: our bridge
    .DDR_HRDATA(cpu_hrdata), .DDR_HREADY(cpu_hready), .DDR_HRESP(cpu_hresp),
    .DDR_HADDR(cpu_haddr), .DDR_HBURST(), .DDR_HPROT(), .DDR_HSIZE(cpu_hsize), .DDR_HTRANS(cpu_htrans),
    .DDR_HWDATA(cpu_hwdata), .DDR_HWRITE(cpu_hwrite), .DDR_HCLK(), .DDR_HRSTN(),
    //debugging (JTAG): not connected yet. Held idle the way an unplugged debugger leaves it: TRST high (the debug
    //port NOT in reset; 0 here might keep the core from starting), TMS high, TCK low
    .TCK_IN(1'b0), .TMS_IN(1'b1), .TRST_IN(1'b1), .TDI_IN(1'b1), .TDO_OUT(), .TDO_OE(),
    //our hardware's interrupt lines (above)
    .EXT_INT(ext_int),
    //the fast device window (0xE800_0000): our devices' registers, through the device hub
    .EXTS_HRDATA(hub_hrdata), .EXTS_HREADYIN(hub_hready), .EXTS_HRESP(hub_hresp),
    .EXTS_HADDR(hub_haddr), .EXTS_HBURST(), .EXTS_HPROT(), .EXTS_HSEL(hub_hsel), .EXTS_HSIZE(), .EXTS_HTRANS(hub_htrans),
    .EXTS_HWDATA(hub_hwdata), .EXTS_HWRITE(hub_hwrite), .EXTS_HCLK(), .EXTS_HRSTN(hub_hrstn),
    //the simple device window (0xF800_0000): nothing there yet, answers 0 straight away
    .APB_PRDATA(32'd0), .APB_PREADY(1'b1), .APB_PSLVERR(1'b0),
    .APB_PADDR(), .APB_PENABLE(), .APB_PSEL(), .APB_PWDATA(), .APB_PWRITE(), .APB_PPROT(), .APB_PSTRB(),
    .APB_PCLK(), .APB_PRSTN(),
    //the serial port: the board's serial line to the PC
    .UART2_TXD(uart_tx), .UART2_RTSN(), .UART2_RXD(uart_rx),
    .UART2_CTSN(1'b0), .UART2_DCDN(1'b0), .UART2_DSRN(1'b0), .UART2_RIN(1'b0),
    .UART2_DTRN(), .UART2_OUT1N(), .UART2_OUT2N(),
    //general-purpose pins: inputs all 0 for now, output 0 drives the LED
    .GPIO_IN(32'd0), .GPIO_OE(), .GPIO_OUT(cpu_gpio_out),
    //clocks and resets
    .CORE_CLK(cpu_core_clk), .DDR_CLK(clk_100), .AHB_CLK(cpu_bus_clk),
    //APB_CLK = the SAME wire as AHB_CLK (2026-11-12, night): Gowin's MUG1031 4.1: "AHB clock and APB clock are
    //synchronous with a 1:1 ratio". From two PLL outputs (cpu_bus_clk, cpu_apb_clk: 50 MHz each, routed apart, the
    //CPU block's own AHB -> APB crossing never timed) they arrived apart by however the placement made them, and in
    //build S4C_place3 the CPU stopped in a serial-port read (APB) in 6 of 10 runs. One wire = one clock.
    .APB_CLK(cpu_bus_clk),
    .RTC_CLK(cpu_rtc_clk),
    .POR_RSTN(cpu_reset_n), .HW_RSTN(cpu_reset_n)
);

//The bridge's side of its 2-slot buffer (below)
wire cpu_door_req, cpu_door_grant;
wire [2:0] cpu_door_cmd;
wire [28:0] cpu_door_addr;
wire [255:0] cpu_door_data;
wire [31:0] cpu_door_mask;

cpu_memory_bridge bridge (
    .clk(clk_100), .reset(mem_reset),
    .haddr(cpu_haddr), .htrans(cpu_htrans), .hwrite(cpu_hwrite), .hsize(cpu_hsize), .hwdata(cpu_hwdata),
    .hrdata(cpu_hrdata), .hready(cpu_hready), .hresp(cpu_hresp),
    .req(cpu_door_req), .cmd(cpu_door_cmd), .addr(cpu_door_addr), .wr_data(cpu_door_data), .wr_mask(cpu_door_mask),
    .grant(cpu_door_grant), .rd_valid(rd_valid[3]), .rd_data(rd_data)
);

//===== The bridge's requests -> a 2-slot buffer -> the arbiter's port 3 (2026-11-12, from 74820d3) =====
//The bridge must sit by the CPU block (top-right corner: the CPU's bus answers it within the clock) and the arbiter
//sits by the DDR3 controller (left side). Straight connected, the bridge was always far from one of them (up to
//-4.4 ns in an unlucky layout). With this buffer, the wire between them runs register to register. Requests stay in
//order, so a read straight after a write to the same place still sees the new data. (Its wires are declared ABOVE
//the bridge: the 74820d3 version declared them after the bridge used them.) The memory-bug hunt showed this buffer
//on its own passes the 512-write test (suspect 3); the bug was the two-tick arbiter.
wire cpu_mid_valid, cpu_mid_room;                 //between the two CPU request buffers (the second: below)
wire [3 + 29 + 256 + 32 - 1:0] cpu_mid_data;
request_buffer #(.WIDTH(3 + 29 + 256 + 32)) cpu_to_arbiter (
    .clk(clk_100), .reset(mem_reset),
    .in_valid(cpu_door_req), .in_data({cpu_door_cmd, cpu_door_addr, cpu_door_data, cpu_door_mask}),
    .in_ready(cpu_door_grant),
    .out_valid(cpu_mid_valid), .out_data(cpu_mid_data), .out_ready(cpu_mid_room)
);
//A SECOND 2-slot buffer, BY THE ARBITER (2026-11-14, timing rule 4; as the GPU's side: gpu_clock_crossing's by_fifo ->
//by_arbiter). With one buffer, it sat by the CPU (column ~82 in layout 2) and the arbiter's decision reached into it
//and back (synthesis shared its "taken" logic): 2.9 + 2.7 ns of wire, -3.6 ns (FA_place2). Now the arbiter only sees
//this buffer, beside it; the long wire runs buffer to buffer, register to register. Requests stay in order. Cost:
//one more clock (10 ns) on the way to memory for the CPU.
request_buffer #(.WIDTH(3 + 29 + 256 + 32)) cpu_at_arbiter (
    .clk(clk_100), .reset(mem_reset),
    .in_valid(cpu_mid_valid), .in_data(cpu_mid_data), .in_ready(cpu_mid_room),
    .out_valid(req[3]), .out_data({cpu_cmd, cpu_addr, cpu_data, cpu_mask}), .out_ready(grant[3])
);

//===== The GPU's own clock (2026-11-12, the user's OK: "do the 80mhz if u see fit"): gpu_clk, 80 MHz =====
//From gpu_pll (hardware/gpu/pll/gpu_pll.v: 50 MHz x 16 / 10). The GPU, its registers (the hub's device side) and the
//screen check's register side run on it. Every wire between the GPU and the memory side (clk_100) goes through
//gpu_clock_crossing (below): nowhere else. (At 100 MHz with the memory side, a dozen GPU paths had < 0.1 ns to spare;
//at 80 MHz every GPU path gets 2.5 ns more.)
wire gpu_clk, gpu_pll_lock;

gpu_pll gpu_clocks (.clkin(clk_50), .clkout0(gpu_clk), .lock(gpu_pll_lock));

//The GPU's reset: held while the memory side is in reset or the GPU's PLL hasn't locked, let go in step with gpu_clk
//(2 flip-flops: the first may catch mem_reset mid-change, the second has a whole tick to settle)
reg [1:0] gpu_reset_delay = 2'b11;

always @(posedge gpu_clk)
    gpu_reset_delay <= {gpu_reset_delay[0], mem_reset || !gpu_pll_lock};

wire gpu_reset = gpu_reset_delay[1];

//===== The GPU (port 2, through the crossing) and its three frame buffers =====
//The frame buffer keeper runs on clk_100 with the frame reader; the GPU asks it for buffers through the crossing.
//Where things go in DDR3, in bursts of 32 bytes (see docs/reference/MAP.md): frame buffers at 0, 3.7 and 7.4 MB;
//shelves A / B at 128 / 160 MB; cards A / B at 192 / 224 MB
wire [24:0] show_start;           //the frame buffer the TV should show (to the frame reader)
wire tv_frame;                    //1 for one clk_100 tick: the frame reader just started a TV frame
wire buffer_ok, buffer_begin, buffer_end;                  //the GPU's side (gpu_clk)
wire [24:0] buffer_start;
wire m_buffer_ok, m_buffer_begin, m_buffer_end;            //the keeper's side (clk_100)
wire [24:0] m_buffer_start;
wire gpu_tv_frame;                                         //tv_frame, crossed to gpu_clk

frame_buffers #(.BUFFER0(25'd0), .BUFFER1(25'd115200), .BUFFER2(25'd230400)) buffers (
    .clk(clk_100), .reset(mem_reset),
    .show_start(show_start), .switched(tv_frame),
    .draw_ok(m_buffer_ok), .draw_start(m_buffer_start), .draw_begin(m_buffer_begin), .draw_end(m_buffer_end),
    .showing(), .ready_valid(), .ready(), .drawing_valid(), .drawing()
);

//===== The device hub: the CPU's device window (0xE80n_xxxx, 50 MHz) -> device n's registers (gpu_clk) =====
//One clock crossing for every device (see hardware/cpu/device_hub.v). Slots: 3 = the GPU; the rest answer 0 for now
wire dev_write, dev_read;
wire [3:0] dev_select;
wire [15:0] dev_offset;
wire [31:0] dev_wdata;
wire [31:0] gpu_reg_rdata;
wire [31:0] screen_rdata;          //slot 5: the screen check (debug/screen_check.v, wired below the colour stage)
wire [31:0] sd_rdata;              //slot 4: the micro SD slot (io/sd_controller.v)
wire [31:0] audio_rdata;           //slot 9: sound (io/audio_out.v)
wire [31:0] expansion_rdata;       //slot 10: every expansion pin (io/expansion_pins.v)
wire [31:0] link_rdata;            //slot 6: the link to the ESP32-C6 (io/spi_link.v)
wire [31:0] i2c_rdata;             //slot 11: I2C (io/i2c_master.v)
wire [31:0] sdb_rdata;             //slot 13: SD controller B, the 4-bit breakout (io/sd_controller.v)
//slot 3 = the GPU (bits 96 - 127), 4 = the SD card (128 - 159), 5 = the screen check (160 - 191),
//6 = the C6 link (192 - 223), 9 = sound (288 - 319), 10 = the expansion pins (320 - 351), 11 = I2C (352 - 383),
//13 = SD controller B (416 - 447); the rest answer 0
wire [16*32-1:0] dev_rdata = {64'd0, sdb_rdata, 32'd0, i2c_rdata, expansion_rdata, audio_rdata, 64'd0, link_rdata,
                              screen_rdata, sd_rdata, gpu_reg_rdata, 96'd0};

device_hub hub (
    .bus_clk(cpu_bus_clk), .bus_reset(!hub_hrstn),
    .hsel(hub_hsel), .haddr(hub_haddr), .htrans(hub_htrans), .hwrite(hub_hwrite), .hwdata(hub_hwdata),
    .hrdata(hub_hrdata), .hready(hub_hready), .hresp(hub_hresp),
    .dev_clk(gpu_clk), .dev_reset(gpu_reset),              //(the devices: the GPU and the screen check's registers)
    .dev_write(dev_write), .dev_read(dev_read), .dev_select(dev_select), .dev_offset(dev_offset),
    .dev_wdata(dev_wdata), .dev_rdata(dev_rdata)
);

//The GPU's memory door, on the GPU's side of the crossing (gpu_clk)
wire g_req, g_grant, g_rd_valid;
wire [2:0] g_cmd;
wire [28:0] g_addr;
wire [255:0] g_data, g_rd_data;
wire [31:0] g_mask;

//===== Sound (slot 9, 0xE809_0000): hardware/io/audio_out.v =====
//(its bit clock math assumes the hub's device clock, gpu_clk, is 80 MHz)
wire audio_amp_on;                  //CONTROL bit 1 (below)
audio_out sound (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(dev_write && dev_select == 4'd9), .read(dev_read && dev_select == 4'd9),
    .offset(dev_offset), .wdata(dev_wdata), .rdata(audio_rdata),
    .i2s_bck(audio_bck), .i2s_ws(audio_ws), .i2s_din(audio_din), .amp_on(audio_amp_on),
    .need_samples()
);
//The dock's speaker amp: the software's switch (CONTROL bit 1), off after reset. Its enable pin PA_EN is
//0 = on (Sipeed's example: "assign PA_EN = 1'b0; //PA always on"). 2026-12-03: with it held off, the jack was
//barely audible, so the jack's sound seems to pass through the amp.
assign audio_amp_off = !audio_amp_on;

//===== Every expansion pin (slot 10, 0xE80A_0000): hardware/io/expansion_pins.v =====
//Each pin: driven by us only when its DIR bit is 1, otherwise free (the pin file's pull-up, or whatever is wired to it)
wire [53:0] expansion_level, expansion_drive;      //the pin part's own OUT and DIR
wire [2:0] expansion_owner;                        //OWNER: 1 = that controller has its pins (below)
//(2026-12-05) the four devices on the expansion pins sit far from the hub (by their pins): each is reached through
//a device_relay (cpu/device_relay.v: one row of flip-flops each way; the hub takes read answers 3 clocks after the read)
wire pins_far_write, pins_far_read;
wire [15:0] pins_far_offset;
wire [31:0] pins_far_wdata, pins_far_answer;
device_relay pins_far_relay (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(dev_write && dev_select == 4'd10), .read(dev_read && dev_select == 4'd10),
    .offset(dev_offset), .wdata(dev_wdata), .rdata(expansion_rdata),
    .far_write(pins_far_write), .far_read(pins_far_read), .far_offset(pins_far_offset), .far_wdata(pins_far_wdata), .far_rdata(pins_far_answer)
);
expansion_pins #(.PINS(54)) pins (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(pins_far_write), .read(pins_far_read),
    .offset(pins_far_offset), .wdata(pins_far_wdata), .rdata(pins_far_answer),
    .pin_in(expansion), .pin_level(expansion_level), .pin_drive(expansion_drive), .owner(expansion_owner)
);
//===== The controllers that can take pins over (2026-12-05). Each runs all the time, but reaches its pins only
//while its OWNER bit is 1; until then the pin part's OUT / DIR decide. Every controller always SEES its pins. =====
//SD controller B (slot 13, 0xE80D_0000): the 4-bit breakout on PMOD 0. Pins 0 CLK, 1 CMD, 2 DAT0, 3 - 5 DAT1 - DAT3
wire sdb_clk, sdb_cmd_out, sdb_cmd_drive, sdb_dat0_out, sdb_dat0_drive, sdb_hi_drive;
wire [2:0] sdb_hi_out;
wire sdb_far_write, sdb_far_read;
wire [15:0] sdb_far_offset;
wire [31:0] sdb_far_wdata, sdb_far_answer;
device_relay sdb_far_relay (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(dev_write && dev_select == 4'd13), .read(dev_read && dev_select == 4'd13),
    .offset(dev_offset), .wdata(dev_wdata), .rdata(sdb_rdata),
    .far_write(sdb_far_write), .far_read(sdb_far_read), .far_offset(sdb_far_offset), .far_wdata(sdb_far_wdata), .far_rdata(sdb_far_answer)
);
sd_controller #(.FOUR_BIT(1)) sd_card_b (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(sdb_far_write), .read(sdb_far_read),
    .offset(sdb_far_offset), .wdata(sdb_far_wdata), .rdata(sdb_far_answer),
    .sd_clk(sdb_clk),
    .cmd_out(sdb_cmd_out), .cmd_drive(sdb_cmd_drive), .cmd_in(expansion[1]),
    .dat0_out(sdb_dat0_out), .dat0_drive(sdb_dat0_drive), .dat0_in(expansion[2]),
    .dat_hi_out(sdb_hi_out), .dat_hi_drive(sdb_hi_drive), .dat_hi_in(expansion[5:3]),
    .interrupt(sdb_interrupt), .busy()
);
//The link to the ESP32-C6 (slot 6, 0xE806_0000): PMOD 1. Pins 8 SCLK, 9 MOSI, 10 MISO, 11 CS, 12 ATTN, 13 RESET, 14 BOOT
wire link_sclk, link_mosi, link_cs_n, link_reset_n, link_boot;
wire link_far_write, link_far_read;
wire [15:0] link_far_offset;
wire [31:0] link_far_wdata, link_far_answer;
device_relay link_far_relay (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(dev_write && dev_select == 4'd6), .read(dev_read && dev_select == 4'd6),
    .offset(dev_offset), .wdata(dev_wdata), .rdata(link_rdata),
    .far_write(link_far_write), .far_read(link_far_read), .far_offset(link_far_offset), .far_wdata(link_far_wdata), .far_rdata(link_far_answer)
);
spi_link c6_link (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(link_far_write), .read(link_far_read),
    .offset(link_far_offset), .wdata(link_far_wdata), .rdata(link_far_answer),
    .sclk(link_sclk), .mosi(link_mosi), .cs_n(link_cs_n), .miso(expansion[10]), .attn(expansion[12]),
    .c6_reset_n(link_reset_n), .c6_boot(link_boot), .interrupt(link_interrupt), .busy()
);
//I2C (slot 11, 0xE80B_0000): J13 pins 1, 2. Pins 16 SDA, 17 SCL. Open drain: a line is pulled low or let go, never driven high
wire i2c_sda_low, i2c_scl_low;
wire i2c_far_write, i2c_far_read;
wire [15:0] i2c_far_offset;
wire [31:0] i2c_far_wdata, i2c_far_answer;
device_relay i2c_far_relay (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(dev_write && dev_select == 4'd11), .read(dev_read && dev_select == 4'd11),
    .offset(dev_offset), .wdata(dev_wdata), .rdata(i2c_rdata),
    .far_write(i2c_far_write), .far_read(i2c_far_read), .far_offset(i2c_far_offset), .far_wdata(i2c_far_wdata), .far_rdata(i2c_far_answer)
);
i2c_master i2c (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(i2c_far_write), .read(i2c_far_read),
    .offset(i2c_far_offset), .wdata(i2c_far_wdata), .rdata(i2c_far_answer),
    .sda_pull_low(i2c_sda_low), .scl_pull_low(i2c_scl_low), .sda_in(expansion[16]), .scl_in(expansion[17])
);
//Who drives each pin, and with what: the owner's controller, or the pin part
reg [53:0] pin_drive_now, pin_level_now;
always @(*) begin
    pin_drive_now = expansion_drive;
    pin_level_now = expansion_level;
    if (expansion_owner[0]) begin
        pin_drive_now[5:0] = {{3{sdb_hi_drive}}, sdb_dat0_drive, sdb_cmd_drive, 1'b1};
        pin_level_now[5:0] = {sdb_hi_out, sdb_dat0_out, sdb_cmd_out, sdb_clk};
    end
    if (expansion_owner[1]) begin
        //                     BOOT        RESET         ATTN  CS         MISO  MOSI       SCLK
        pin_drive_now[14:8] = {1'b1,       1'b1,         1'b0, 1'b1,      1'b0, 1'b1,      1'b1};
        pin_level_now[14:8] = {link_boot,  link_reset_n, 1'b0, link_cs_n, 1'b0, link_mosi, link_sclk};
    end
    if (expansion_owner[2]) begin
        pin_drive_now[17:16] = {i2c_scl_low, i2c_sda_low};
        pin_level_now[17:16] = 2'b00;
    end
end
genvar expansion_i;
generate
    for (expansion_i = 0; expansion_i < 54; expansion_i = expansion_i + 1) begin : expansion_pin
        assign expansion[expansion_i] = pin_drive_now[expansion_i] ? pin_level_now[expansion_i] : 1'bz;
    end
endgenerate

//===== The micro SD slot (slot 4, 0xE804_0000): hardware/io/sd_controller.v =====
wire sd_cmd_out, sd_cmd_drive, sd_dat0_out, sd_dat0_drive;
sd_controller sd_card (
    .clk(gpu_clk), .reset(gpu_reset),
    .write(dev_write && dev_select == 4'd4), .read(dev_read && dev_select == 4'd4),
    .offset(dev_offset), .wdata(dev_wdata), .rdata(sd_rdata),
    .sd_clk(sd_clk),
    .cmd_out(sd_cmd_out), .cmd_drive(sd_cmd_drive), .cmd_in(sd_cmd),
    .dat0_out(sd_dat0_out), .dat0_drive(sd_dat0_drive), .dat0_in(sd_dat0),
    .dat_hi_out(), .dat_hi_drive(), .dat_hi_in(3'b111),                //(the dock's slot has 1 data wire)
    .interrupt(sda_interrupt), .busy()
);
//CMD and DAT0 go both ways: driven by us only while we send, otherwise the card (or the pull-up) sets them
assign sd_cmd = sd_cmd_drive ? sd_cmd_out : 1'bz;
assign sd_dat0 = sd_dat0_drive ? sd_dat0_out : 1'bz;

//The GPU's register port: the CPU, through the hub (slot 3)
wire cpu_to_gpu = (dev_select == 4'd3);
wire gpu_reg_write = dev_write && cpu_to_gpu;
wire gpu_reg_read = dev_read && cpu_to_gpu;
wire [5:0] gpu_reg_offset = dev_offset[5:0];
wire [31:0] gpu_reg_wdata = dev_wdata;

gpu #(.CARDS_A(25'd6291456), .SHELVES_A(25'd4194304), .CARDS_B(25'd7340032), .SHELVES_B(25'd5242880)) the_gpu (
    .clk(gpu_clk), .reset(gpu_reset),
    .reg_write(gpu_reg_write), .reg_read(gpu_reg_read), .reg_offset(gpu_reg_offset), .reg_wdata(gpu_reg_wdata),
    .reg_rdata(gpu_reg_rdata), .stopped(),
    .buffer_ok(buffer_ok), .buffer_start(buffer_start), .buffer_begin(buffer_begin), .buffer_end(buffer_end),
    .tv_frame(gpu_tv_frame),
    .front_busy(), .draw_busy(), .dropped_near(), .dropped_too_far_out(), .dropped_back(), .dropped_flat(),
    .dropped_off_screen(), .cards_made(), .overflow(),
    .mem_req(g_req), .mem_cmd(g_cmd), .mem_addr(g_addr), .mem_wr_data(g_data), .mem_wr_mask(g_mask),
    .mem_grant(g_grant), .mem_rd_valid(g_rd_valid), .mem_rd_data(g_rd_data)
);

//===== Between the GPU (gpu_clk) and the memory side (clk_100): requests, answers, frame buffers, the TV's tick =====
//(see hardware/gpu/gpu_clock_crossing.v: async FIFOs for requests and answers, a held handshake for the frame buffer,
//a toggle for the TV's tick). Its memory side ends in a 2-place buffer by the arbiter's GPU port.
gpu_clock_crossing gpu_crossing (
    .gpu_clk(gpu_clk), .gpu_reset(gpu_reset),
    .g_req(g_req), .g_cmd(g_cmd), .g_addr(g_addr), .g_wr_data(g_data), .g_wr_mask(g_mask),
    .g_grant(g_grant), .g_rd_valid(g_rd_valid), .g_rd_data(g_rd_data),
    .g_buffer_ok(buffer_ok), .g_buffer_start(buffer_start), .g_buffer_begin(buffer_begin), .g_buffer_end(buffer_end),
    .g_tv_frame(gpu_tv_frame),
    .mem_clk(clk_100), .mem_reset(mem_reset),
    .m_req(req[2]), .m_cmd(gpu_cmd), .m_addr(gpu_addr), .m_wr_data(gpu_data), .m_wr_mask(gpu_mask),
    .m_grant(grant[2]), .m_rd_valid(rd_valid[2]), .m_rd_data(rd_data),
    .m_buffer_ok(m_buffer_ok), .m_buffer_start(m_buffer_start), .m_buffer_begin(m_buffer_begin),
    .m_buffer_end(m_buffer_end), .m_tv_frame(tv_frame)
);


//===== The display: timing, the frame reader (port 1), the encoders, the HDMI output =====
wire [10:0] x;
wire [9:0] y;
wire visible, hsync, vsync;

video_timing timing (
    .clk(pixel_clk), .reset(pixel_reset),
    .x(x), .y(y), .visible(visible), .hsync(hsync), .vsync(vsync)
);

wire [7:0] red, green, blue;
wire [31:0] underruns;

//(2026-11-14, timing rule 4) TWO more pipeline stages around the frame reader's pixel side: its few gates sit by its
//FIFO (near the memory, columns ~20 - 35), while the timing and the HDMI registers are ~100 columns away; in one
//layout the path timing -> reader -> colour registers was 6 + 5 ns of wire in a 13.5 ns tick. Now: the timing's
//signals are caught in registers (stage 1), the reader's colour is caught in registers (stage 2), then the existing
//stage 3 below. EVERY signal that goes to the encoders (colour, visible, hsync, vsync) passes through exactly 3
//registers from the timing's outputs, so the picture and the syncs stay lined up (the picture shows 2 ticks later).
reg visible_in, below_in, hsync_in, vsync_in;             //stage 1: the timing's signals, caught
always @(posedge pixel_clk)
    {visible_in, below_in, hsync_in, vsync_in} <= {visible, y >= 720, hsync, vsync};

frame_reader reader (
    .mem_clk(clk_100), .mem_reset(mem_reset),
    .show_start(show_start), .switched(tv_frame),        //which buffer to show (from the buffer keeper)
    .req(req[1]), .cmd(reader_cmd), .addr(reader_addr), .grant(grant[1]), .rd_valid(rd_valid[1]), .rd_data(rd_data),
    .pixel_clk(pixel_clk), .pixel_reset(pixel_reset),
    .visible(visible_in), .below_picture(below_in),
    .red(red), .green(green), .blue(blue), .underruns(underruns)
);

//A pipeline stage: the frame reader's pixel and the encoders are too much work for one 13.5 ns tick together,
//so the colour is caught in registers here and encoded on the NEXT tick. The sync signals are delayed by the same
//tick, so the picture and the syncs stay lined up.
//(2026-11-12: this stage used to be the TEMPORARY debug strip, hardware/debug/debug_strip.v, which drew 8 squares in
//the top-left corner while the CPU was being brought up. It's out now that the CPU runs; the file is kept. To use it
//again: put debug_strip's instance back in place of the 3 colour registers below, with its 8 "seen" flags; see the
//file's header and git history before 2026-11-12 for the flags' wiring.)
reg [7:0] red_mid, green_mid, blue_mid;                   //stage 2: the reader's colour, caught (2026-11-14)
reg visible_mid, hsync_mid, vsync_mid;
reg [7:0] red_late, green_late, blue_late;                //stage 3
reg visible_late, hsync_late, vsync_late;

always @(posedge pixel_clk) begin
    {visible_mid, hsync_mid, vsync_mid} <= {visible_in, hsync_in, vsync_in};
    {red_mid, green_mid, blue_mid} <= {red, green, blue};
    {visible_late, hsync_late, vsync_late} <= {visible_mid, hsync_mid, vsync_mid};
    {red_late, green_late, blue_late} <= {red_mid, green_mid, blue_mid};
end

//===== The SCREEN CHECK (2026-11-12): sums each row exactly as it goes to the TV (these registers feed the HDMI
//encoders), so a test can compare what is really on the screen with the frame the GPU drew. Device window slot 5.
screen_check screen (
    .pixel_clk(pixel_clk), .pixel_reset(pixel_reset), .visible(visible_late), .vsync(vsync_late),
    .red(red_late), .green(green_late), .blue(blue_late),
    .dev_clk(gpu_clk), .dev_reset(gpu_reset),              //(the hub's device side runs on gpu_clk)
    .reg_write(dev_write && dev_select == 4'd5), .reg_read(dev_read && dev_select == 4'd5),
    .reg_offset(dev_offset[4:0]), .reg_wdata(dev_wdata), .reg_rdata(screen_rdata)
);

wire [9:0] blue_code, green_code, red_code;

tmds_encoder encode_blue  (.clk(pixel_clk), .visible(visible_late), .color(blue_late),  .control({vsync_late, hsync_late}), .tmds(blue_code));
tmds_encoder encode_green (.clk(pixel_clk), .visible(visible_late), .color(green_late), .control(2'b00),                    .tmds(green_code));
tmds_encoder encode_red   (.clk(pixel_clk), .visible(visible_late), .color(red_late),   .control(2'b00),                    .tmds(red_code));

hdmi_output out (
    .pixel_clk(pixel_clk), .serial_clk(serial_clk), .reset(pixel_reset),
    .blue_code(blue_code), .green_code(green_code), .red_code(red_code),
    .data_p(tmds_data_p), .data_n(tmds_data_n),
    .clock_p(tmds_clock_p), .clock_n(tmds_clock_n)
);

//===== The LED: the CPU's GPIO pin 0 (a program can switch it) =====
assign led = !cpu_gpio_out[0];

endmodule
