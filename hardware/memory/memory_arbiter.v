//memory_arbiter.v
//Shares Gowin's one memory-controller door between several clients ("ports").
//Each port's number is its client number: 0 = refresh (reserved), 1 = display, 2 = GPU, 3 = CPU, 4 = DMA, ... (up to 16)
//Who goes next:
//  1. strict priority for ports 0 and 1 (refresh, display): they ask for a small, fixed amount and then stop,
//     so they can never starve anyone
//  2. every FREE turn (one the top 2 didn't take) is shared by proportion: each other port has a BUDGET of turns
//     (e.g. GPU 6, CPU 3, DMA 1), lowest number first. When no port that's asking has budget left, everyone's
//     budget is refilled: a new "window". The top 2's turns don't count, so the shares can't be overbooked
//  3. a turn nobody with budget can use right now goes to anyone still waiting (a "leftover": no turn is wasted).
//     A leftover is still paid for from the taker's budget, which may go slightly below zero (a small debt, paid
//     back over the next windows), so over time every port's total turns match its share exactly
//     ("deficit round-robin", as in network routers)
//One turn = one command = one 32-byte burst. Read answers come back in order: a small "who asked" FIFO remembers
//whose each answer is, and the answer goes to that port.
//The winner's command goes into a 2-place OUTPUT BUFFER (request_buffer.v), and Gowin's controller is fed from
//there. So "grant" means "your command is in the buffer" (it reaches the controller a tick or two later, in order).
//Why: picking the winner and steering its 256 data wires all the way to Gowin's controller in the same clock was
//too slow for 100 MHz on the chip; now the picker ends at the buffer, and the controller is fed from a register.

module memory_arbiter #(
    parameter PORTS = 5,                       //how many ports (client numbers 0 .. PORTS-1)
    parameter [PORTS*16-1:0] BUDGET = {16'd1, 16'd3, 16'd6, 16'd0, 16'd0}   //shares of the free turns: DMA 1, CPU 3, GPU 6 (ports 4 .. 0)
) (
    input wire clk,                            //the memory controller's clk_out (100 MHz)
    input wire reset,

    //The ports: a client holds its request (and its command) until it's granted
    input wire [PORTS-1:0] req,                //1 = this port is asking
    input wire [PORTS*3-1:0] port_cmd,         //each port's command: 000 write, 001 read
    input wire [PORTS*29-1:0] port_addr,       //each port's address
    input wire [PORTS*256-1:0] port_wr_data,   //each port's 32 bytes to write
    input wire [PORTS*32-1:0] port_wr_mask,    //each port's byte mask (1 = don't write that byte)
    output wire [PORTS-1:0] grant,             //1 for one tick: your command just went to memory
    output wire [PORTS-1:0] rd_valid,          //1 for one tick: rd_data is your read answer
    output wire [255:0] rd_data,               //read answers (the same wires go to every port)

    //To Gowin's memory controller (the same door your memory tester used)
    input wire cmd_ready,
    output wire cmd_en,
    output wire [2:0] cmd,
    output wire [28:0] addr,
    input wire wr_data_rdy,
    output wire wr_data_en,
    output wire wr_data_end,
    output wire [255:0] wr_data,
    output wire [31:0] wr_data_mask,
    input wire mem_rd_valid,                   //the memory controller's rd_data_valid
    input wire [255:0] mem_rd_data             //the memory controller's rd_data
);

localparam CMD_WRITE = 3'b000;
localparam CMD_READ  = 3'b001;
localparam STRICT_PORTS = 2;                   //ports 0 and 1 always go first

//The winner of this tick, and whether a command goes out (worked out in piece 3)
wire [3:0] winner;     //the client number granted this tick
wire send;             //1 = the winner's command goes into the output buffer this tick

//The "who asked" FIFO: remembers, in order, which port each read answer belongs to
localparam ASKED_DEPTH = 64;              //reads that can be on their way at once
reg [3:0] asked [0:ASKED_DEPTH-1];        //port numbers, in the order their reads were sent
reg [5:0] asked_in;                       //where the next port number is written
reg [5:0] asked_out;                      //where the next answer's owner is read
reg [6:0] asked_count;                    //how many reads are on their way (0 .. 64)
reg asked_full;                           //asked_count == 64: no more reads until answers come back. Kept as a
                                          //ready-made bit (worked out with the count's next value), so the picker
                                          //doesn't have to compare the count first

wire read_sent = send && (port_cmd[winner*3 +: 3] == CMD_READ);     //(counted as soon as it's in the buffer)
wire [6:0] asked_count_next = asked_count + read_sent - mem_rd_valid;
//(harden A, 2026-12-03) the next "full", worked out from the count REGISTER while the picker is still deciding; the
//picker's read_sent only chooses. Before: picker -> read_sent -> add / subtract -> compare 64 -> asked_full in one
//clock (cpu_at_arbiter -> asked_full: +0.009 ns in H4_r2, the memory side's tightest path). The same bit every clock.
wire count_is_63 = (asked_count == ASKED_DEPTH - 1);
wire count_is_64 = (asked_count == ASKED_DEPTH);
wire asked_full_next = (read_sent && !mem_rd_valid) ? count_is_63 :     //one more on its way
                       (read_sent == mem_rd_valid)  ? count_is_64 :     //the same number
                                                      1'b0;             //one fewer: never 64

always @(posedge clk) begin
    if (reset) begin
        asked_in <= 0;
        asked_out <= 0;
        asked_count <= 0;
        asked_full <= 1'b0;
    end else begin
        if (read_sent) begin
            asked[asked_in] <= winner;
            asked_in <= asked_in + 1;     //6 bits: after 63 it wraps back to 0 by itself
        end
        if (mem_rd_valid)
            asked_out <= asked_out + 1;
        asked_count <= asked_count_next;
        asked_full <= asked_full_next;
    end
end

//Sending answers back: the data goes to every port, only the owner's rd_valid goes to 1.
//Both go out from registers, one clock after the memory controller's answer: so looking up the owner gets a clock
//of its own, and the port's own logic starts from a register (on the chip, controller -> lookup -> the port's
//hundreds of registers in one clock was too slow)
wire [3:0] owner = asked[asked_out];
reg [PORTS-1:0] answer_valid;
reg [255:0] answer_data;

always @(posedge clk) begin
    if (reset) answer_valid <= 0;
    else       answer_valid <= mem_rd_valid ? (1 << owner) : 0;
    answer_data <= mem_rd_data;
end

assign rd_data = answer_data;
assign rd_valid = answer_valid;

//===== The output buffer: the winner's command waits here for Gowin's controller =====
//The winner's command, picked out with one wire per port (each port's command ANDed with "you won", then ORed
//together): flatter than steering by the 4-bit winner number, so the picking and the steering overlap
//(2026-12-04) syn_maxfan: Gowin's synthesis copies this signal's driver so no copy drives more than 40 parts.
//won[2] (= grant[2]) steered ~374 parts (the GPU's 320-bit entry here + its buffer in the crossing) from one LUT,
//a 5 ns wire across the chip: the memory side's worst path in H15. Hand-made copies get merged; this asks the tool.
reg [PORTS-1:0] won /* synthesis syn_maxfan=40 */;
//(2026-12-05, fix M) WHOSE entry is offered to the output buffer is picked by data_won, not won: the same pick, but
//from who is ASKING (req, has_credit: registers) without "is there room / is the who-asked FIFO full". On every tick a
//command really goes in (send = 1) the two are the same port, so the buffer gets the same command; on the other ticks
//the buffer's empty slot copies an entry nobody looks at (request_buffer.v: "what's in an empty slot doesn't matter").
//One step fewer on the memory side's worst path (asking -> pick -> 320 picks -> the slot: -0.31 ns in H17, and
//91 - 102 MHz across H15 - H19 for a 100 MHz clock).
reg [PORTS-1:0] data_won /* synthesis syn_maxfan=40 */;
reg [3+29+256+32-1:0] winner_entry;
integer w;
always @(*) begin
    winner_entry = 0;
    for (w = 0; w < PORTS; w = w + 1)
        if (data_won[w])
            winner_entry = winner_entry | {port_cmd[w*3 +: 3], port_addr[w*29 +: 29], port_wr_data[w*256 +: 256],
                                           port_wr_mask[w*32 +: 32]};
end
localparam ENTRY = 3 + 29 + 256 + 32;     //cmd, addr, data, mask
wire buffer_room;                         //the buffer can take a command this tick (straight from a register)
wire out_valid;
wire [ENTRY-1:0] out_entry;
wire [2:0] out_cmd = out_entry[ENTRY-1 -: 3];
//The controller takes it when its command door is open, and (for a write) its data door too
wire out_taken = out_valid && cmd_ready && (out_cmd == CMD_READ || wr_data_rdy);

request_buffer #(.WIDTH(ENTRY)) out_buffer (
    .clk(clk), .reset(reset),
    .in_valid(send),
    .in_data(winner_entry),
    .in_ready(buffer_room),
    .out_valid(out_valid), .out_data(out_entry), .out_ready(out_taken)
);

//Can this port's command go into the buffer right now? There must be room, and room in the who-asked FIFO.
//(Only a read needs the FIFO, but when it's full (64 reads on their way: rare) everyone waits a moment. That way the
//picker doesn't have to look at each port's command first: one step shorter, which mattered for 100 MHz on the chip)
reg [PORTS-1:0] eligible;   //1 = this port is asking AND its command could go in right now
integer p;

always @(*) begin
    for (p = 0; p < PORTS; p = p + 1)
        eligible[p] = req[p] && buffer_room && !asked_full;
end

//The budgets: each budgeted port's turns left in this window. Signed: below zero = in debt (it took leftovers)
//(one plain vector, port q's at [q * 18 +: 18], q a loop number = a FIXED position once built: as a list Gowin merged
//it into one register RAM, credit_credit_RAMREG: the structure that has picked wrong bits elsewhere. 2026-11-12)
reg [PORTS*18-1:0] credit;
reg [PORTS-1:0] has_credit;   //credit > 0, kept as ready-made bits (worked out with the new credit), so the picker
                              //doesn't have to compare 18-bit numbers first

//The window ends when no port that's asking still has budget left (a port that isn't asking doesn't hold it open)
reg budget_left;

always @(*) begin
    budget_left = 0;
    for (p = STRICT_PORTS; p < PORTS; p = p + 1)
        if (req[p] && has_credit[p]) budget_left = 1;
end

//The picker: the first "yes" wins
reg [3:0] pick;
reg found;

always @(*) begin
    found = 0;
    pick = 0;
    //1. strict ports (refresh, display), lowest number first
    for (p = 0; p < STRICT_PORTS; p = p + 1)
        if (!found && eligible[p]) begin found = 1; pick = p; end
    //2. budgeted ports that still have budget left, lowest number first
    for (p = STRICT_PORTS; p < PORTS; p = p + 1)
        if (!found && eligible[p] && has_credit[p]) begin found = 1; pick = p; end
    //3. anyone else still waiting gets the leftover turn
    for (p = STRICT_PORTS; p < PORTS; p = p + 1)
        if (!found && eligible[p]) begin found = 1; pick = p; end
end

assign winner = pick;
assign send = found;
always @(*) won = found ? (1 << pick) : 0;

//data_won: the picker again, from "asking" alone (see fix M above)
reg [3:0] data_pick;
reg data_found;
always @(*) begin
    data_found = 0;
    data_pick = 0;
    for (p = 0; p < STRICT_PORTS; p = p + 1)
        if (!data_found && req[p]) begin data_found = 1; data_pick = p; end
    for (p = STRICT_PORTS; p < PORTS; p = p + 1)
        if (!data_found && req[p] && has_credit[p]) begin data_found = 1; data_pick = p; end
    for (p = STRICT_PORTS; p < PORTS; p = p + 1)
        if (!data_found && req[p]) begin data_found = 1; data_pick = p; end
    data_won = data_found ? (1 << data_pick) : 0;
end

//Counting the budgets: every free turn a port takes costs 1 (budgeted or leftover). When the window ends, everyone
//is topped up by its share (not reset), so a debt is paid back; a port's budget never goes above one share
//(2026-11-14, timing rule 4: the same result, worked out in a different order. The worst memory-side path was
//asked_full -> the picker -> "took a turn?" -> subtract 1 -> add the share -> compare -> credit: 9.89 of 10 ns.
//Now the FOUR possible next budgets (took a turn or not) x (new window or not), and whether each is above zero, are
//worked out from the registers alone, while the picker is still deciding; the picker's answer only chooses one of
//four ready-made values. "New window" (budget_left) comes from req and has_credit only, also not the picker.)
integer q;
reg signed [17:0] share;     //this port's BUDGET as a SIGNED number: comparing a negative debt with an unsigned
                             //number would treat the debt as a huge positive one (a classic Verilog trap)
reg signed [17:0] now;       //this port's budget now (harden A)
reg signed [17:0] stay, stay_new, paid, paid_new;    //the 4 possible next budgets: no turn / took a turn,
                                                     //same window / new window (topped up by one share)
reg took;                                            //this port took a turn this tick (counts for budgeted ports)

//the next budget: minus the turn taken, plus a share in a new window, never more than one share saved up
function signed [17:0] next_credit(input signed [17:0] now, input turn, input new_window, input signed [17:0] top);
    reg signed [17:0] t;
    begin
        t = now - (turn ? 18'sd1 : 18'sd0);
        if (new_window) t = t + top;
        if (t > top) t = top;
        next_credit = t;
    end
endfunction

always @(posedge clk) begin
    for (q = 0; q < PORTS; q = q + 1) begin
        share = $signed({2'b00, BUDGET[q*16 +: 16]});
        if (reset) begin
            credit[q*18 +: 18] <= share;
            has_credit[q] <= (share > 0);
        end else begin
            //(harden A, 2026-12-03) the same 4 budgets, shorter: a budget is never above one share (it starts at the
            //share and every result is cut to it), so "cut to one share" can only happen in a new window, and there
            //exactly when the budget was above 0 (stay) or above 1 (paid). Every "above zero?" is then a compare of
            //the register with a constant, beside the adder instead of after it. Before: credit -> subtract ->
            //add -> compare -> compare -> credit, 12 levels (-0.44 ns in H4_r0). The same numbers every clock.
            now = $signed(credit[q*18 +: 18]);
            stay     = now;
            stay_new = (now > 0) ? share : now + share;
            paid     = now - 18'sd1;
            paid_new = (now > 1) ? share : now + share - 18'sd1;
            took = won[q] && (q >= STRICT_PORTS);            //won[q] = send && winner == q
            case ({took, !budget_left})
                2'b00: begin credit[q*18 +: 18] <= stay;     has_credit[q] <= (now > 0);                    end
                2'b01: begin credit[q*18 +: 18] <= stay_new; has_credit[q] <= (now > 0) ? (share > 0) : (now > -share);  end
                2'b10: begin credit[q*18 +: 18] <= paid;     has_credit[q] <= (now > 1);                    end
                2'b11: begin credit[q*18 +: 18] <= paid_new; has_credit[q] <= (now > 1) ? (share > 0) : (now > 18'sd1 - share); end
            endcase
        end
    end
end

//The buffer's oldest command goes to the memory controller
assign cmd_en       = out_taken;
assign cmd          = out_cmd;
assign addr         = out_entry[ENTRY-4 -: 29];
assign wr_data      = out_entry[32 +: 256];
assign wr_data_mask = out_entry[31:0];
assign wr_data_en   = out_taken && (out_cmd == CMD_WRITE);
assign wr_data_end  = wr_data_en;
//"granted" = your command is in the buffer (you can let go of it / move on to the next)
assign grant        = won;     //the same bits (won = found ? 1 << pick : 0), so the fanout limit covers grant too

endmodule
