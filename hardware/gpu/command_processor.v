// command_processor.v
// The GPU's reader of instructions. The game (on the CPU) writes a COMMAND LIST into DDR3; this reads it, one command
// at a time, and tells the rest of the GPU what to do. It also runs the frame rhythm.
//
// THE TRIANGLE RECORD (64 bytes = 512 bits; the same in a TRIANGLE command and in a stored shape; main's 847d3f5,
// brought to this line 2026-11-12 for smooth shading):
//   bits   0 - 287   3 corners: corner k's x, y, z (Q16.16, 32 bits each) at bit 96 x k
//   bits 288 - 319   corner 0's colour (0xAARRGGBB)       } 3 colours for smooth shading (to come): until then
//   bits 320 - 351   corner 1's colour                    } the GPU uses corner 0's colour for the whole triangle
//   bits 352 - 383   corner 2's colour                    } (a flat triangle: all three the same)
//   bits 384 - 391   switches: 384 depth test, 385 depth write, 386 colour write, 387 hide back faces, 388 LIT
//                    (light it: 2026-11-13), 389 FOGGED (fog it: 2026-11-13), 390 HAS UV (2026-11-15: a UV RECORD
//                    follows this record, see below), 391 spare
//   bits 392 - 481   3 normals for lighting: corner k's x, y, z, 10 bits each (signed, 512 = 1.0), at bit 392 + 30 x k
//   bits 482 - 483   the BLEND MODE (transparency, 2026-11-19: blend.v): 0 = off (a solid triangle, as before),
//                    1 = NORMAL (the new colour over the old one), 2 = ADDITIVE (its light added), 3 = DARKEN (the
//                    old colour made darker); how much = the colour's alpha (corner alpha x texture alpha)
//   bits 484 - 507   spare
//   bits 508 - 511   kind (2)
// THE UV RECORD (64 bytes, right after a triangle record whose bit 390 is set; in the list and in stored shapes alike;
// textures, 2026-11-15): corner k's texture position: u at bit 64 x k, v at bit 64 x k + 32, each signed, in 1/256
// texel (the art tool takes whole repeats of the texture off them: they stay small). Bits 192 - 507 spare; kind 9.
// A triangle is TEXTURED when it has a UV record AND a texture is on (the TEXTURE command); with no texture on its UV
// record is read and ignored, so a shape stored with UV records can be drawn plain too.
//
// Every command is 64 bytes (2 bursts); its kind is in the top 4 bits:
//   1 MATRIX     the 12 matrix numbers (Q16.16) for the shapes after it               -> projection
//                + bits 384 - 415: the NORMAL SCALE (Q16.16: 1 / the object's size; lighting, 2026-11-13)
//   2 TRIANGLE   one triangle given right here (3 corners + colours + switches)       -> projection
//   3 END FRAME  this frame's list is complete
//   4 JUMP       carry on reading at another address (bits 0 - 24, in bursts): e.g. back to the top, to loop
//   5 DRAW       a shape stored elsewhere: its triangles start at bits 0 - 24 (in bursts), there are bits 32 - 63
//                of them, each a 64-byte TRIANGLE record; they're fed to projection, then the list carries on
//   6 SUN LIGHTS the lights for the lit triangles after it (lighting, 2026-11-13):     -> projection
//                bits 0 - 23 ambient (0xRRGGBB); 24 - 215 the 4 suns' directions toward the light (camera space;
//                sun k's x, y, z, 16-bit signed each, 16,384 = 1.0, at bit 24 + 48 x k); 216 - 311 the 4 suns'
//                colours (0xRRGGBB at bit 216 + 24 x k). They stay until the next SUN LIGHTS.
//   7 LAMPS      the 2 lamps for the lit triangles after it (2026-11-15):                  -> projection
//                lamp k at bit 128 x k: x 0 - 31, y 32 - 63, z 64 - 95 (Q16.16, camera space), colour 96 - 119
//                (0xRRGGBB; 0 = off), range r 120 - 123 (-8 .. 7: where its fade table reaches). They stay until the
//                next LAMPS. (Each lamp's fade table is written through the LAMP_TABLE register, gpu_registers.v.)
//   8 TEXTURE    the texture for the triangles after it (2026-11-15):                  -> with each triangle
//                bits 0 - 7 = the texture slot (described through the TEXTURE_SLOT register: gpu_registers.v),
//                bit 8 = 1: texture on; 0: NO TEXTURE (plain colours again). It stays until the next TEXTURE.
//   A SHINE      the shine KIND of the triangles after it (2026-11-18):               -> with each triangle
//                bits 0 - 1: 0 = no shine (as before the first SHINE), 1 - 3 = one of the 3 kinds whose table and
//                strength the program set through the SHINE_TABLE register (gpu_registers.v). It stays until the
//                next SHINE, like TEXTURE. Only LIT triangles shine (the highlight is worked out with the light:
//                lighting.v); on an unlit triangle the kind does nothing.
//   B REFLECT    (2026-11-20) the REFLECT KIND of the triangles after it:              -> with each triangle
//                bits 0 - 1: 0 = none (as before the first REFLECT), 1 - 3 = one of the 3 kinds the REFLECT SETUP
//                gave a slot (the surroundings picture; its description says how strongly it is added). It stays
//                until the next REFLECT, like SHINE. Only LIT triangles reflect; a reflective triangle's own texture
//                and UV record are not used (its u, v come from the light unit: projection.v, REFLECTIONS).
//   C REFLECT SETUP (2026-11-20) the reflections' settings, for the triangles after it:  -> projection
//                bits 0 - 143 the picture's FRAME: 3 x 3, Q1.14 (16-bit signed, 16,384 = 1.0), row i column j at
//                bit 16 x (3 i + j): the camera-space bounce direction is turned by it into the picture's frame
//                (for a picture fixed to the world: the camera's turn x the picture's own, set once a frame);
//                bits 144 - 151 / 152 - 159 / 160 - 167 the texture slot of reflect kind 1 / 2 / 3; bits 168 - 171
//                log2 of the picture's width (= height) in texels (3 .. 10). Taken (as SUN LIGHTS) only when no
//                corner is in projection's line. They stay until the next REFLECT SETUP.
//   F STOP       nothing more
//
// THE FRAME RHYTHM (two sets of cards + shelves, A and B; three frame buffers, kept by frame_buffers.v):
//   the front half fills one set with frame N  ->  END FRAME: wait until it's complete (front_done)
//   -> wait until the back half is free, a frame buffer is free (draw_ok), and the TV has started a new frame since
//      the last one began (so frames come at the TV's pace, 60 a second, not as fast as the GPU can go)
//   -> the back half draws frame N from that set into the free buffer; meanwhile the front half fills the OTHER set
//      with frame N + 1
//   -> when the back half finishes, that buffer becomes "ready" and the TV shows it at its next frame
//
// THE STREAM: commands are read ahead (up to 16 bursts asked for or waiting), so the GPU rarely waits for DDR3. When
// reading has to go somewhere else (a DRAW's shape, the way back, a JUMP), the bursts already asked for from the old
// place are thrown away as they arrive.

module command_processor #(
    parameter [24:0] CARDS_A = 25'd0,          //the two sets of cards and shelves (in bursts)
    parameter [24:0] SHELVES_A = 25'd0,
    parameter [24:0] CARDS_B = 25'd0,
    parameter [24:0] SHELVES_B = 25'd0
) (
    input wire clk,
    input wire reset,

    //===== Orders =====
    input wire list_waiting,                   //a command list is queued (the doorbell's queue)...
    input wire [24:0] next_list,               //  ...at this address, in bursts
    output reg list_taken,                     //1 for one clock: this processor took it
    input wire switch_wanted,                  //leave the current list at its next END FRAME (SWITCH register)
    output reg switch_done,                    //1 for one clock: done that
    output reg stopped,                        //1 = a STOP command was reached (or not started yet)

    //===== Reading DDR3 =====
    output wire mem_req,
    output wire [2:0] mem_cmd,
    output wire [28:0] mem_addr,
    input wire mem_grant,
    input wire mem_rd_valid,
    input wire [255:0] mem_rd_data,

    //===== To projection =====
    output reg matrix_valid,
    input wire matrix_ready,
    output reg [415:0] matrix,                 //(+ the normal scale at 384 - 415)
    output reg tri_valid,
    input wire tri_ready,
    output reg [287:0] corners,
    output reg [95:0] colour,                  //the 3 corners' colours (corner k at bits 32 x k)
    output reg [3:0] switches,
    output reg [1:0] blend,                    //(2026-11-19) the record's blend mode (0 = off)
    output reg [89:0] normals,                 //the 3 corners' normals (corner k at bits 30 x k)
    output reg lit,                            //the LIT switch
    output reg [1:0] shine,                    //(2026-11-18) this triangle's shine kind (the SHINE command's state)
    output reg [1:0] reflect,                  //(2026-11-20) this triangle's reflect kind (the REFLECT command's state)
    output reg fogged,                         //the FOGGED switch
    output reg textured,                       //(2026-11-15) this triangle is textured: slot texture_slot, positions uvs
    output reg [7:0] texture_slot,
    output reg [191:0] uvs,                    //corner k's u at bits 64 x k, v at 64 x k + 32 (signed, 1/256 texel)
    output reg lights_valid,                   //a SUN LIGHTS command for projection
    input wire lights_ready,
    output reg [311:0] lights,
    output reg reflect_valid,                  //(2026-11-20) a REFLECT SETUP for projection: its numbers are "lights"' bits
    input wire reflect_ready,                  //  0 - 171 (the same register: the two are never sent at once)
    output reg lamps_valid,                    //a LAMPS command for projection (2026-11-15)
    input wire lamps_ready,
    output reg [255:0] lamps,

    //===== The front half's frame =====
    output reg front_begin,
    output wire [24:0] front_cards,
    output wire [24:0] front_shelves,
    output reg front_end,
    input wire front_done,

    //===== The back half's frame =====
    output reg draw_start,
    output reg [24:0] draw_cards,
    output reg [24:0] draw_shelves,
    output reg [24:0] frame_buffer,
    input wire draw_done,
    input wire draw_busy,

    //===== The frame buffers (frame_buffers.v) and the TV's rhythm =====
    input wire buffer_ok,                      //a buffer is free to draw into
    input wire [24:0] buffer_start,            //  which one
    output reg buffer_begin,                   //1 for one clock: drawing into it starts
    output reg buffer_end,                     //1 for one clock: drawing into it is done
    input wire tv_frame                        //1 for one clock: the TV started a new frame
);

localparam CMD_READ = 3'b001;
localparam K_MATRIX = 4'h1, K_TRIANGLE = 4'h2, K_END_FRAME = 4'h3, K_JUMP = 4'h4, K_DRAW = 4'h5, K_LIGHTS = 4'h6, K_LAMPS = 4'h7,
           K_TEXTURE = 4'h8, K_SHINE = 4'hA, K_REFLECT = 4'hB, K_REFLECT_SETUP = 4'hC, K_STOP = 4'hF;      //(9 is the UV record's kind)

//==================================================================================================================
//  THE STREAM: reads bursts ahead from stream_address into a small queue (16 bursts)
//==================================================================================================================
reg streaming;
reg [24:0] stream_address;               //the next burst to ask for
reg [4:0] outstanding;                   //asked for, answers not here yet
reg [4:0] discard;                       //answers still to come from an old place: thrown away
reg [255:0] queue [0:15];
reg [3:0] q_in, q_out;
reg [4:0] q_count;
reg room;                                //queue + reads on their way < 15: room to ask for one more. A register,
                                         //worked out a clock ahead from the counts' next values (so the request
                                         //comes straight from registers: on the chip, adding and comparing here
                                         //and then deciding the memory door's turn in the same clock was too slow)

assign mem_cmd = CMD_READ;
assign mem_addr = {1'b0, stream_address, 3'b000};
assign mem_req = streaming && room;

//The decoder asks the stream to go somewhere else
reg redirect;
reg [24:0] redirect_to;
reg pop2;                                //the decoder takes two bursts (one command) this clock

wire keep_answer = mem_rd_valid && (discard == 0) && !redirect;
wire [4:0] outstanding_next = outstanding + (mem_req && mem_grant) - mem_rd_valid;
wire [4:0] q_count_next = redirect ? 5'd0 : q_count + keep_answer - (pop2 ? 5'd2 : 5'd0);
//for "room": the reads on their way next clock, counting this clock's request as granted even if it isn't yet (so the
//memory door's grant isn't part of this sum; if it wasn't granted, the read-ahead is one burst shorter for a clock)
wire [4:0] outstanding_guess = outstanding + mem_req - mem_rd_valid;

always @(posedge clk) begin
    if (reset) begin
        streaming <= 1'b0;
        outstanding <= 0;
        discard <= 0;
        q_in <= 0;  q_out <= 0;  q_count <= 0;
        room <= 1'b1;
    end else begin
        outstanding <= outstanding_next;
        room <= (q_count_next + outstanding_guess < 5'd15);
        if (redirect) begin
            //everything already asked for from the old place is thrown away when it arrives; the queue is emptied
            stream_address <= redirect_to;
            streaming <= 1'b1;
            discard <= outstanding_next;
            q_in <= 0;  q_out <= 0;  q_count <= 0;
        end else begin
            if (mem_req && mem_grant) stream_address <= stream_address + 1'b1;
            if (mem_rd_valid && discard != 0) discard <= discard - 1'b1;
            if (keep_answer) begin
                queue[q_in] <= mem_rd_data;
                q_in <= q_in + 1'b1;
            end
            if (pop2) q_out <= q_out + 2'd2;
            q_count <= q_count + keep_answer - (pop2 ? 5'd2 : 5'd0);
        end
    end
end

//The command at the front of the queue (two bursts)
wire have_command = (q_count >= 2);
wire [511:0] command = {queue[q_out + 1'b1], queue[q_out]};
wire [3:0] kind = command[511:508];

//==================================================================================================================
//  THE DECODER and THE FRAME RHYTHM
//==================================================================================================================
localparam IDLE        = 4'd0;
localparam READ_NEXT   = 4'd1;     //take the next command (from the list, or from a DRAW's shape)
localparam SEND_MATRIX = 4'd2;
localparam SEND_TRI    = 4'd3;
localparam END_WAIT    = 4'd4;     //END FRAME: wait for the front half to finish this frame
localparam DRAW_WAIT   = 4'd5;     //  ... then for the back half, a free buffer and the TV's next frame
localparam BEGIN_NEXT  = 4'd6;     //  ... then start the back half on it, and the front half on the next frame
localparam STOPPED     = 4'd7;
localparam SEND_LIGHTS = 4'd8;     //SUN LIGHTS: until projection takes them
localparam SEND_LAMPS  = 4'd9;     //LAMPS: until projection takes them (2026-11-15)
localparam READ_UV     = 4'd10;    //a triangle with a UV record: take that record too, then send the triangle
localparam SEND_REFLECT = 4'd11;   //REFLECT SETUP: until projection takes it (2026-11-20)
reg [3:0] state;

reg [24:0] here;                   //the address of the command at the front of the queue (in the list)
reg in_shape;                      //reading a DRAW's triangles (not the list)
reg [31:0] shape_left;             //triangles of the shape still to come
reg shape_done;                    //shape_left == 0, kept as a ready-made bit (set whenever shape_left changes)
reg [24:0] back_to;                //where the list carries on after the shape
reg front_set;                     //which set (A = 0, B = 1) the front half is filling
reg tv_ticked;                     //the TV has started a frame since the last draw began
reg front_finished;
reg texture_on;                    //the TEXTURE command's state: a texture is on ...
reg [7:0] slot_now;                //  ... this slot
reg [1:0] shine_now;               //the SHINE command's state: the shine kind (0 = none) (2026-11-18)
reg [1:0] reflect_now;             //the REFLECT command's state: the reflect kind (0 = none) (2026-11-20)

assign front_cards = front_set ? CARDS_B : CARDS_A;

//The command's numbers (a triangle's corners, colour, switches; a matrix) are copied from the front of the queue on
//EVERY tick while the decoder is looking at it (READ_NEXT). When it takes the command, it moves on to SEND_TRI /
//SEND_MATRIX and the copy stops, holding exactly that command's numbers. Projection only looks at them once
//tri_valid / matrix_valid say so, so the extra copies don't matter. Why: loading these 700 registers only on the
//exact "this command, this kind" decision made that decision's wire to all of them too slow for 100 MHz.
always @(posedge clk) begin
    if (state == READ_NEXT) begin
        corners <= command[287:0];
        colour <= command[383:288];
        switches <= command[387:384];
        blend <= command[483:482];
        lit <= command[388];
        fogged <= command[389];
        normals <= command[481:392];
        matrix <= command[415:0];
        lights <= command[311:0];
        lamps <= command[255:0];
        textured <= command[390] && texture_on;     //(a UV record follows AND a texture is on)
        texture_slot <= slot_now;
        shine <= shine_now;                         //(the shine kind travels with the triangle, as the slot does)
        reflect <= reflect_now;                     //(2026-11-20: the reflect kind too)
    end
    //the UV record's numbers, the same way: copied while the decoder looks at it (READ_UV), held once it's taken
    if (state == READ_UV)
        uvs <= command[191:0];
end
assign front_shelves = front_set ? SHELVES_B : SHELVES_A;

always @(posedge clk) begin
    if (reset) begin
        state <= IDLE;
        stopped <= 1'b1;
        matrix_valid <= 1'b0;
        tri_valid <= 1'b0;
        lights_valid <= 1'b0;
        reflect_valid <= 1'b0;
        lamps_valid <= 1'b0;
        front_begin <= 1'b0;  front_end <= 1'b0;
        draw_start <= 1'b0;
        buffer_begin <= 1'b0;  buffer_end <= 1'b0;
        redirect <= 1'b0;
        pop2 <= 1'b0;
        list_taken <= 1'b0;
        switch_done <= 1'b0;
        in_shape <= 1'b0;
        front_set <= 1'b0;
        tv_ticked <= 1'b1;
        front_finished <= 1'b0;
        texture_on <= 1'b0;
        shine_now <= 2'd0;
        reflect_now <= 2'd0;
    end else begin
        front_begin <= 1'b0;  front_end <= 1'b0;
        draw_start <= 1'b0;
        buffer_begin <= 1'b0;  buffer_end <= 1'b0;
        redirect <= 1'b0;
        pop2 <= 1'b0;
        list_taken <= 1'b0;
        switch_done <= 1'b0;

        if (tv_frame) tv_ticked <= 1'b1;
        if (draw_done) buffer_end <= 1'b1;               //the back half's frame is complete: its buffer is ready
        if (front_done) front_finished <= 1'b1;

        case (state)
            IDLE: begin
                //the very first list (since power-on): it starts the first frame too
                if (list_waiting && !list_taken) begin
                    list_taken <= 1'b1;
                    redirect <= 1'b1;  redirect_to <= next_list;
                    here <= next_list;
                    in_shape <= 1'b0;
                    stopped <= 1'b0;
                    front_set <= 1'b0;
                    front_begin <= 1'b1;                  //the first frame starts filling set A
                    state <= READ_NEXT;
                end
            end

            READ_NEXT: begin
                if (in_shape && shape_done) begin
                    //the shape is done: back to the list
                    in_shape <= 1'b0;
                    redirect <= 1'b1;  redirect_to <= back_to;
                    here <= back_to;
                end else if (have_command && !redirect && !pop2) begin
                    pop2 <= 1'b1;                         //this command is taken off the queue
                    if (in_shape) begin
                        //a shape's triangle record
                        shape_left <= shape_left - 1'b1;
                        shape_done <= (shape_left == 32'd1);
                        if (command[390])
                            state <= READ_UV;             //its UV record comes next in the shape
                        else begin
                            tri_valid <= 1'b1;            //(the corners themselves: see "The command's numbers")
                            state <= SEND_TRI;
                        end
                    end else begin
                        here <= here + 2'd2;
                        case (kind)
                            K_MATRIX: begin
                                matrix_valid <= 1'b1;     //(the matrix itself: see "The command's numbers")
                                state <= SEND_MATRIX;
                            end
                            K_TRIANGLE: begin
                                if (command[390])
                                    state <= READ_UV;     //its UV record comes next in the list
                                else begin
                                    tri_valid <= 1'b1;
                                    state <= SEND_TRI;
                                end
                            end
                            K_TEXTURE: begin              //kept here; it travels with each triangle after it
                                texture_on <= command[8];
                                slot_now <= command[7:0];
                            end
                            K_SHINE:                      //kept here, like TEXTURE (2026-11-18)
                                shine_now <= command[1:0];
                            K_REFLECT:                    //kept here, like SHINE (2026-11-20)
                                reflect_now <= command[1:0];
                            K_REFLECT_SETUP: begin        //(2026-11-20; its numbers: "lights", see "The command's numbers")
                                reflect_valid <= 1'b1;
                                state <= SEND_REFLECT;
                            end
                            K_LIGHTS: begin
                                lights_valid <= 1'b1;     //(the lights themselves: see "The command's numbers")
                                state <= SEND_LIGHTS;
                            end
                            K_LAMPS: begin
                                lamps_valid <= 1'b1;      //(the lamps themselves: see "The command's numbers")
                                state <= SEND_LAMPS;
                            end
                            K_END_FRAME: begin
                                front_end <= 1'b1;
                                state <= END_WAIT;
                            end
                            K_JUMP: begin
                                redirect <= 1'b1;  redirect_to <= command[24:0];
                                here <= command[24:0];
                            end
                            K_DRAW: begin
                                in_shape <= 1'b1;
                                shape_left <= command[63:32];
                                shape_done <= (command[63:32] == 32'd0);
                                back_to <= here + 2'd2;
                                redirect <= 1'b1;  redirect_to <= command[24:0];
                            end
                            default: begin                //STOP (or anything unknown)
                                stopped <= 1'b1;
                                state <= STOPPED;
                            end
                        endcase
                    end
                end
            end

            READ_UV: begin
                //the triangle's UV record: once it's at the front of the queue, take it and send the triangle
                //(the same care as READ_NEXT: not on the tick a pop is still on its way)
                if (have_command && !redirect && !pop2) begin
                    pop2 <= 1'b1;
                    if (!in_shape) here <= here + 2'd2;
                    tri_valid <= 1'b1;
                    state <= SEND_TRI;
                end
            end

            SEND_MATRIX: begin
                if (matrix_ready) begin                   //projection takes it on this tick
                    matrix_valid <= 1'b0;
                    state <= READ_NEXT;
                end
            end
            SEND_TRI: begin
                if (tri_ready) begin
                    tri_valid <= 1'b0;
                    state <= READ_NEXT;
                end
            end
            SEND_LIGHTS: begin
                if (lights_ready) begin                   //projection takes them on this tick
                    lights_valid <= 1'b0;
                    state <= READ_NEXT;
                end
            end
            SEND_LAMPS: begin
                if (lamps_ready) begin                    //projection takes them on this tick
                    lamps_valid <= 1'b0;
                    state <= READ_NEXT;
                end
            end
            SEND_REFLECT: begin
                if (reflect_ready) begin                  //projection takes them on this tick (2026-11-20)
                    reflect_valid <= 1'b0;
                    state <= READ_NEXT;
                end
            end

            END_WAIT: begin
                if (front_finished || front_done) begin
                    front_finished <= 1'b0;
                    state <= DRAW_WAIT;
                end
            end
            DRAW_WAIT: begin
                if (!draw_busy && !draw_start && buffer_ok && tv_ticked) begin
                    //the back half draws this frame from the set just filled, into the free buffer
                    draw_start <= 1'b1;
                    draw_cards <= front_cards;  draw_shelves <= front_shelves;
                    frame_buffer <= buffer_start;
                    buffer_begin <= 1'b1;
                    tv_ticked <= 1'b0;
                    state <= BEGIN_NEXT;
                end
            end
            BEGIN_NEXT: begin
                //the front half moves on to the other set with the next frame
                front_set <= !front_set;
                front_begin <= 1'b1;
                state <= READ_NEXT;
                //SWITCH: this frame was the current list's last one; the next frame comes from the next queued list
                if (switch_wanted && list_waiting) begin
                    list_taken <= 1'b1;
                    switch_done <= 1'b1;
                    redirect <= 1'b1;  redirect_to <= next_list;
                    here <= next_list;
                    in_shape <= 1'b0;
                end
            end

            STOPPED: begin
                //the next queued list carries straight on (the frame it fills was already begun after the last
                //END FRAME, so nothing else needs starting)
                if (list_waiting && !list_taken) begin
                    list_taken <= 1'b1;
                    redirect <= 1'b1;  redirect_to <= next_list;
                    here <= next_list;
                    in_shape <= 1'b0;
                    stopped <= 1'b0;
                    state <= READ_NEXT;
                end
            end
            default: state <= IDLE;
        endcase
    end
end

endmodule
