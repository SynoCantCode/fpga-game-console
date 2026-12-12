//memory_report.v
//Tells the PC the memory test's result over the serial line, once a second:
//  "MEMORY OK"               when no block was wrong
//  "MEMORY FAIL 0000002A"    when some were: how many bad blocks, in hexadecimal
//Each message ends with a new line (carriage return + line feed), so each one shows on its own line.

module memory_report #(
    parameter TICKS_BETWEEN = 100_000_000    //time between messages: 100 million ticks at 100 MHz = 1 second
) (
    input wire clk,
    input wire reset,
    input wire done,                 //from the memory tester: 1 = the result is ready
    input wire [31:0] errors,        //from the memory tester: how many blocks were wrong
    input wire uart_busy,            //from the UART sender: 1 = still sending a character
    output wire uart_send,           //to the UART sender: 1 = send this character now
    output wire [7:0] uart_byte      //to the UART sender: the character
);

//The words, as text. Each character is 8 bits (its ASCII number); the first character is at the top (left)
localparam [8*9-1:0]  TEXT_OK   = "MEMORY OK";
localparam [8*12-1:0] TEXT_FAIL = "MEMORY FAIL ";
localparam CR = 8'd13;   //carriage return: back to the start of the line
localparam LF = 8'd10;   //line feed: down to the next line

//One hex digit (0..15) as its character: '0'..'9', then 'A'..'F'
function [7:0] hex_char(input [3:0] digit);
    hex_char = (digit < 10) ? ("0" + digit) : ("A" + digit - 10);
endfunction

//Character number i of the message (0 = the first)
function [7:0] message_char(input [4:0] i, input passed, input [31:0] count);
    if (passed) begin
        if (i < 9)       message_char = TEXT_OK[8*(8 - i) +: 8];
        else if (i == 9) message_char = CR;
        else             message_char = LF;
    end else begin
        if (i < 12)       message_char = TEXT_FAIL[8*(11 - i) +: 8];
        else if (i < 20)  message_char = hex_char(count[4*(19 - i) +: 4]);   //8 hex digits, biggest first
        else if (i == 20) message_char = CR;
        else              message_char = LF;
    end
endfunction

//The result decides which message
wire passed = (errors == 0);
wire [4:0] length = passed ? 5'd11 : 5'd22;   //"MEMORY OK" + CR LF = 11, "MEMORY FAIL " + 8 digits + CR LF = 22

//Where the reporter is
reg sending;             //1 = in the middle of a message
reg [4:0] index;         //which character goes next
reg [26:0] wait_ticks;   //counts the time between messages (up to 134 million)

//A character goes out on a tick where we're sending and the UART is free
assign uart_send = sending && !uart_busy;
assign uart_byte = message_char(index, passed, errors);

always @(posedge clk) begin
    if (reset) begin
        sending <= 0;
        index <= 0;
        wait_ticks <= 0;
    end else if (!sending) begin
        //waiting: once there's a result, count to the next message
        if (done) begin
            if (wait_ticks == TICKS_BETWEEN - 1) begin
                wait_ticks <= 0;
                index <= 0;
                sending <= 1;
            end else begin
                wait_ticks <= wait_ticks + 1;
            end
        end
    end else if (uart_send) begin
        //sending: this character just went out, move to the next one
        if (index == length - 1)
            sending <= 0;
        index <= index + 1;
    end
end

endmodule
