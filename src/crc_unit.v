/* crc_unit.v -- ADDITIVE on-chip arithmetic coprocessor (CRC / checksum).
 *
 * FRONTIER PUSH: TEMPO's thesis is "chip is the timing engine, host is compute"
 * (CRC / bit-stuffing host-computed). This unit shows on-chip arithmetic FITS while
 * PRESERVING that architecture: it is a SEPARATE combinational+1-flop LFSR, NOT on
 * the appointment fire / multi-apply path, so the zero-jitter guarantee is untouched
 * by construction. A firmware drives it via a new additive ISA opcode (8) during
 * program setup; the fire path never sees it.
 *
 * Reflected serial CRC (LSB-first), matching the host reference in test/usb_rtl/gen.ml:
 *   per bit:  fb = crc[0] ^ din;  crc >>= 1;  if (fb) crc ^= POLY_R;
 *   output:   crc ^ XOROUT
 * One generic engine covers USB CRC5 (POLY_R=0x14,INIT=0x1F,XOROUT=0x1F),
 * USB CRC16 (POLY_R=0xA001,INIT=0xFFFF,XOROUT=0xFFFF), and Ethernet CRC32
 * (POLY_R=0xEDB88320,INIT=0xFFFFFFFF,XOROUT=0xFFFFFFFF) by parameter.
 */
`default_nettype none
module crc_unit #(
    parameter             W      = 16,
    parameter [W-1:0]     POLY_R = 16'hA001,
    parameter [W-1:0]     INIT   = 16'hFFFF,
    parameter [W-1:0]     XOROUT = 16'hFFFF
)(
    input  wire          clk,
    input  wire          rst_n,   // async power-on / chip reset
    input  wire          init,    // synchronous: reload INIT (start a new message)
    input  wire          feed,    // synchronous: clock one data bit in (din)
    input  wire          din,     // data bit (LSB-first)
    output wire [W-1:0]  crc_out  // current CRC, XOROUT applied (the value to transmit)
);
    reg [W-1:0] crc;
    wire fb = crc[0] ^ din;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)      crc <= INIT;
        else if (init)   crc <= INIT;
        else if (feed)   crc <= (crc >> 1) ^ (fb ? POLY_R : {W{1'b0}});
    end
    assign crc_out = crc ^ XOROUT;
endmodule
`default_nettype wire
