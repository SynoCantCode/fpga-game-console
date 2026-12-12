// gpu_registers.v
// The GPU's front door: a few 32-bit registers the CPU (later) or the start-up loader (now) writes and reads.
// The CPU will reach them at 0xE803_0000 (its fast device window): a store to an address there lands here instead of
// in RAM ("memory-mapped I/O"). That bridge (from the CPU's 50 MHz device bus) comes later; this part runs in the GPU's
// own clock, with a simple read/write port.
//
//   offset  name          what
//   0x00    DOORBELL      write: a command list's address in DDR3 (in bytes, a multiple of 32): it joins the QUEUE
//                                (4 places). The GPU starts the next queued list when it's idle or reaches a STOP,
//                                or at an END FRAME when SWITCH asks for it. Queue full: dropped, ERRORS bit 3
//                         read:  bit 0 = running (1) / stopped (0), bits 3 - 1 = how many lists are waiting (0 - 4)
//   0x04    FRAMES_DRAWN  read:  how many frames the GPU has finished (counts up forever)
//   0x08    ERRORS        read:  bit 0 = too many triangles or a full shelf, bit 1 = a triangle dropped for being too
//                         close (until clipping exists), bit 2 = dropped for being too far off the screen,
//                         bit 3 = a DOORBELL write was dropped (the queue was full),
//                         bit 4 = the texture path met a quad it could not read in one go (a "wide" quad: its
//                                 texels may be wrong; 2026-11-18: the raster's own level cannot make one)
//                         write: 1s clear those bits
//   0x0C    NEAR_LIMIT    read/write: the near limit (Q16.16; 0.3 = 19,661)
//   0x10    BACKGROUND    read/write: the colour every frame starts from (0xAARRGGBB)
//   0x14    MISC          read/write (2026-11-21): the RASTER SPEED-UPS' switches (docs/RASTER_SPEEDUPS_PLAN.md):
//                         bit 0 = SPEED_A: the group jump (a group of 4 quads outside the triangle is skipped in
//                                 1 clock), bit 1 = SPEED_B: coarse depth (a group behind what is already drawn there
//                                 is skipped in 1 clock). 1 = on. BOTH ON AT POWER-UP (MISC = 3 after reset). Off =
//                                 the raster of before, clock for clock; the pictures are the same either way. Taken
//                                 at the start of the next frame the back half draws (like BACKGROUND). Bits 31 - 2:
//                                 reserved (kept as written, do nothing)
//   0x18    SWITCH        write 1: at the next END FRAME, leave the current list and start the next queued one
//                         (e.g. a looping menu list, left at a clean frame boundary). It waits if no list is queued
//                         read:  1 = still waiting to happen
//   0x1C    PERF          write: which speed counter (0 - 7); read: its value (gpu_perf.v)
//   0x20    FOG_COLOUR    read/write: the colour fogged triangles fade to (0x00RRGGBB), from the next frame drawn
//   0x24    FOG_TABLE     write: one row of the fog table: bits 23 - 16 = the row (0 - 255), bits 7 - 0 = that
//                         row's f (0 = clear ... 255 = all fog), bits 15 - 8 = the NEXT row's f (see fog.v;
//                         hardware/gpu/test/fog/fog_model.py's make_table works the 256 words out). Fill it
//                         before drawing fogged triangles (a row changed mid-frame applies from that moment)
//   0x28    LAMP_TABLE    write (2026-11-15): one row of a LAMP's fade table: bit 24 = which lamp (0 / 1), bits 23 - 16
//                         = the row, bits 7 - 0 = that row's fade (0 = dark ... 255 = full), bits 15 - 8 = the NEXT
//                         row's (light_model.py's make_lamp_table works the 256 words out). Write it only while no lit
//                         triangle is being drawn (between objects / frames, as the LAMPS command)
//   0x2C    TEXTURE_BASE  read/write (2026-11-15): where a texture starts in DDR3 (in bytes, a multiple of 32), kept
//                         for the TEXTURE_SLOT write that follows
//   0x30    TEXTURE_SLOT  write: describes one of the 256 TEXTURE SLOTS (texture_slots.v): bits 7 - 0 = the slot;
//                         11 - 8 = log2 of the width in texels (3 .. 10), 15 - 12 = log2 of the height; 17 - 16 = the
//                         format (0 = RGB 565, 1 = ARGB 1555, 2 = ARGB 4444); 18 = bilinear (0 = nearest); 20 - 19 =
//                         the edge rule for u (0 repeat, 1 clamp, 2 mirror), 22 - 21 = for v; 23 = texture only (not
//                         x the pixel's colour); 24 = cutout; 26 - 25 (2026-11-20) = REFLECTION: 0 = an ordinary
//                         texture, 1 / 2 / 3 = a surroundings picture added to the lit colour at 32 / 64 / 128 of 255
//                         (texture_slots.v). The slot's start is TEXTURE_BASE as last written.
//                         A TEXTURE k command in the list then says "the triangles from here use slot k". Do not
//                         rewrite a slot while frames that use it are still being drawn.
//   0x34    SHINE_TABLE   write (2026-11-18): the 3 kinds of SHINE a triangle can have (the SHINE command picks one;
//                         lighting.v works the highlight out; test/lighting/shine_model.py is the math).
//                         bit 31 = 0: one ROW of a kind's table: bits 26 - 25 = the kind (1 - 3), bits 24 - 16 = the
//                           row (0 - 511: the row for "mirror" = row / 512), bits 7 - 0 = that row's highlight (0 =
//                           none ... 255 = full), bits 15 - 8 = the NEXT row's (the top row's next = 255).
//                           shine_model.py's make_shine_table(sharpness) works the 512 words out: a small sharpness
//                           (8) gives a soft, wide highlight, a big one (128) a small, sharp one.
//                         bit 31 = 1: a kind's STRENGTH: bits 26 - 25 = the kind (1 - 3), bits 7 - 0 = the strength
//                           (0 = no highlight ... 255 = the light's full colour at the highlight's middle).
//                         Kind 0 is "no shine": it has no table and no strength. All tables and strengths are 0
//                         (no highlight) until written. Write them only while no lit triangle is being drawn, as
//                         LAMP_TABLE.
// NEAR_LIMIT and BACKGROUND can be written any time: the GPU takes the new value at the START of its next frame
// (near: when the front half starts a frame; background: when the back half starts drawing one), so a frame never
// mixes the old and the new value. Reading them gives what was last written.
// (No zoom register: the GPU's lens is fixed; a game zooms by scaling its matrices' X and Y rows. The user's choice.)

module gpu_registers (
    input wire clk,
    input wire reset,

    //===== The register port (one access at a time) =====
    input wire write,                   //1 for one clock: write wdata to offset
    input wire read,                    //1 for one clock: rdata shows offset's value on the next clock
    input wire [5:0] offset,            //byte offset (0x00 .. 0x34)
    input wire [31:0] wdata,
    output reg [31:0] rdata,

    //===== To the GPU =====
    output wire list_waiting,           //a command list is queued...
    output wire [24:0] next_list,       //  ...at this address (in bursts of 32 bytes): the oldest in the queue
    input wire list_taken,              //1 for one clock: the GPU took it (it leaves the queue)
    output reg switch_wanted,           //SWITCH was written: leave the current list at its next END FRAME
    input wire switch_done,             //1 for one clock: done (switch_wanted goes back to 0)
    input wire front_begin,             //1 for one clock: the front half starts a frame (near takes effect)
    input wire draw_begin,              //1 for one clock: the back half starts drawing one (background takes effect)
    output reg [31:0] near,             //the settings the GPU uses (updated at frame starts)
    output reg [31:0] clear_colour,
    output reg [23:0] fog_colour,       //(updated when the back half starts a frame, as the background)
    output reg fog_table_write,         //1 for one clock: fog_table_row = fog_table_word
    output reg [7:0] fog_table_row,
    output reg [15:0] fog_table_word,
    output reg [1:0] lamp_table_write,  //bit k = 1 for one clock: lamp k's row lamp_table_row = lamp_table_word
    output reg [7:0] lamp_table_row,
    output reg [15:0] lamp_table_word,
    output reg [1:0] shine_table_write, //(2026-11-18) for one clock: bit 0 = 1: a shine table row, bit 1 = 1: a strength
    output reg [10:0] shine_table_row,  //  {the kind, the row}
    output reg [15:0] shine_table_word, //  the row's word, or the strength in bits 7 - 0
    output reg texture_slot_write,      //1 for one clock: slot texture_slot_number = texture_slot_description
    output reg [7:0] texture_slot_number,
    output reg [43:0] texture_slot_description,     //(the 42 bits texture_slots.v holds: the start in bursts at 24 - 0)
    output reg speed_a,                 //(2026-11-21) MISC bit 0: the raster's group jump on (taken at a back-half start)
    output reg speed_b,                 //  MISC bit 1: the raster's coarse depth on

    //===== From the GPU =====
    input wire stopped,
    input wire frame_finished,          //1 for one clock: a frame was finished
    input wire overflow,                //the GPU's overflow flag (this frame)
    input wire texture_error,           //1 for a clock: the texture path met a wide quad (ERRORS bit 4)
    input wire [31:0] dropped_near,     //the GPU's counts of dropped triangles
    input wire [31:0] dropped_too_far_out,
    output reg [2:0] perf_select,       //PERF (0x1C, 2026-11-13): which speed counter (gpu_perf.v) a read shows
    input wire [31:0] perf_value
);

localparam DOORBELL = 6'h00, FRAMES_DRAWN = 6'h04, ERRORS = 6'h08, NEAR_LIMIT = 6'h0C, BACKGROUND = 6'h10,
           MISC = 6'h14, SWITCH = 6'h18, PERF = 6'h1C, FOG_COLOUR = 6'h20, FOG_TABLE = 6'h24,
           LAMP_TABLE = 6'h28, TEXTURE_BASE = 6'h2C, TEXTURE_SLOT = 6'h30, SHINE_TABLE = 6'h34;

//===== The doorbell's queue: 4 list addresses, first in first out =====
reg [24:0] queue [0:3];
reg [1:0] q_in, q_out;
reg [2:0] q_count;                      //0 - 4
assign list_waiting = (q_count != 0);
assign next_list = queue[q_out];
wire ring = write && (offset == DOORBELL);
wire q_push = ring && (q_count != 3'd4);

//===== The settings as written (the GPU gets them at its next frame start) =====
reg [31:0] near_written, background_written;
reg [23:0] fog_colour_written;
reg [24:0] texture_base_written;        //TEXTURE_BASE, in bursts

reg [31:0] frames_drawn;
reg [4:0] errors;                       //sticky: stay set until cleared
reg [31:0] misc;
reg [31:0] last_near, last_far;         //the drop counts last time we looked (a new drop = they went up)

always @(posedge clk) begin
    if (reset) begin
        q_in <= 0;  q_out <= 0;  q_count <= 0;
        switch_wanted <= 1'b0;
        near <= 32'd19661;              near_written <= 32'd19661;
        clear_colour <= 32'hFF1C_2230;  background_written <= 32'hFF1C_2230;
        fog_colour <= 24'h1C_2230;      fog_colour_written <= 24'h1C_2230;
        fog_table_write <= 1'b0;
        lamp_table_write <= 2'b00;
        shine_table_write <= 2'b00;
        texture_slot_write <= 1'b0;
        texture_base_written <= 0;
        frames_drawn <= 0;
        errors <= 5'b00000;
        misc <= 32'd3;                  //(2026-11-21) the raster speed-ups: both on at power-up
        speed_a <= 1'b1;  speed_b <= 1'b1;
        perf_select <= 0;
        last_near <= 0;
        last_far <= 0;
        rdata <= 0;
    end else begin
        //----- the doorbell's queue: a ring joins it, the GPU taking one leaves it (both on one tick: fine) -----
        if (q_push) begin
            queue[q_in] <= wdata[29:5];                 //bytes -> bursts of 32
            q_in <= q_in + 1'b1;
        end
        if (list_taken) q_out <= q_out + 1'b1;
        q_count <= q_count + q_push - list_taken;

        //----- the settings take effect at the GPU's frame starts -----
        if (front_begin) near <= near_written;
        if (draw_begin) clear_colour <= background_written;
        if (draw_begin) fog_colour <= fog_colour_written;
        if (draw_begin) {speed_b, speed_a} <= misc[1:0];
        fog_table_write <= write && (offset == FOG_TABLE);      //(from registers: one clock after the write)
        fog_table_row <= wdata[23:16];
        fog_table_word <= wdata[15:0];
        lamp_table_write <= (write && (offset == LAMP_TABLE)) ? (wdata[24] ? 2'b10 : 2'b01) : 2'b00;
        lamp_table_row <= wdata[23:16];
        lamp_table_word <= wdata[15:0];
        //a SHINE_TABLE write: a table row (bit 31 = 0) or a strength (bit 31 = 1), one clock after the write
        shine_table_write <= (write && (offset == SHINE_TABLE)) ? (wdata[31] ? 2'b10 : 2'b01) : 2'b00;
        shine_table_row <= wdata[26:16];
        shine_table_word <= wdata[15:0];
        //a texture slot's description = TEXTURE_SLOT's bits 24 - 8 above the start (TEXTURE_BASE, written before)
        texture_slot_write <= write && (offset == TEXTURE_SLOT);
        texture_slot_number <= wdata[7:0];
        texture_slot_description <= {wdata[26:8], texture_base_written};
        if (switch_done) switch_wanted <= 1'b0;

        //----- writes -----
        if (write) begin
            case (offset)
                ERRORS:     errors <= errors & ~wdata[4:0];     //1s clear (a new error on this same tick wins: below)
                NEAR_LIMIT: near_written <= wdata;
                BACKGROUND: background_written <= wdata;
                MISC:       misc <= wdata;
                SWITCH:     if (wdata[0]) switch_wanted <= 1'b1;
                PERF:       perf_select <= wdata[2:0];
                FOG_COLOUR: fog_colour_written <= wdata[23:0];
                TEXTURE_BASE: texture_base_written <= wdata[29:5];      //bytes -> bursts of 32
                default: ;
            endcase
        end

        //----- what the GPU reports (after the writes, so a new error is never lost to a clear) -----
        if (frame_finished) frames_drawn <= frames_drawn + 1;
        last_near <= dropped_near;
        last_far <= dropped_too_far_out;
        if (overflow) errors[0] <= 1'b1;
        if (dropped_near != last_near) errors[1] <= 1'b1;
        if (dropped_too_far_out != last_far) errors[2] <= 1'b1;
        if (texture_error) errors[4] <= 1'b1;
        if (ring && !q_push) errors[3] <= 1'b1;         //the queue was full: that list was dropped

        //----- reads -----
        if (read) begin
            case (offset)
                DOORBELL:     rdata <= {28'd0, q_count, !stopped};
                FRAMES_DRAWN: rdata <= frames_drawn;
                ERRORS:       rdata <= {27'd0, errors};
                NEAR_LIMIT:   rdata <= near_written;
                BACKGROUND:   rdata <= background_written;
                MISC:         rdata <= misc;
                SWITCH:       rdata <= {31'd0, switch_wanted};
                PERF:         rdata <= perf_value;
                FOG_COLOUR:   rdata <= {8'd0, fog_colour_written};
                TEXTURE_BASE: rdata <= {2'd0, texture_base_written, 5'd0};
                default:      rdata <= 0;
            endcase
        end
    end
end

endmodule
