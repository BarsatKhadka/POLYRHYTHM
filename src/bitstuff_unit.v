/* bitstuff_unit.v -- ADDITIVE on-chip USB bit-stuffer (the other host-computed op).
 * USB rule: after 5 consecutive 1 bits in the data stream, a 0 is inserted. This is a
 * tiny FSM (3-bit counter), SEPARATE from the fire path -> zero-jitter preserved.
 * Streaming interface with flow control: present in_bit; the unit emits out_bit every
 * cycle and raises `hold` on a stuff cycle (producer must NOT advance its input then).
 *   iverilog -g2012 -o /tmp/bs.vvp test/crc/bitstuff_tb.v src/bitstuff_unit.v ; vvp /tmp/bs.vvp
 */
`default_nettype none
module bitstuff_unit(
    input  wire clk,
    input  wire rst_n,
    input  wire clr,       // start a new stream (reset the ones-run counter)
    input  wire en,        // process one (input or stuff) bit this cycle
    input  wire in_bit,    // the next data bit (valid when en & !hold)
    output wire out_bit,   // emitted bit this cycle
    output wire hold       // 1 => a stuff-0 is being emitted; hold the input bit
);
    reg [2:0] ones;        // consecutive 1s already EMITTED
    wire need_stuff = (ones == 3'd5);
    assign hold    = need_stuff;
    assign out_bit = need_stuff ? 1'b0 : in_bit;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      ones <= 3'd0;
        else if (clr)    ones <= 3'd0;
        else if (en) begin
            if (need_stuff)      ones <= 3'd0;        // emitted the stuffed 0
            else if (in_bit)     ones <= ones + 3'd1; // emitted a 1
            else                 ones <= 3'd0;        // emitted a 0
        end
    end
endmodule
`default_nettype wire
