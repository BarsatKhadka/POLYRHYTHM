// crc_tb.v -- self-checking TB for the additive on-chip CRC coprocessor (src/crc_unit.v).
// Cross-checks against INDEPENDENTLY-KNOWN values:
//   CRC5 (USB token field 0x0A, 11 bits) = 0x1B   (sigrok usb_packet verified)
//   CRC16 (USB device descriptor bytes)  = 0x7711 (sigrok usb_packet verified)
//   CRC32 ("123456789")                  = 0xCBF43926 (the PUBLISHED CRC-32 check value)
//   run: iverilog -g2012 -o /tmp/crc.vvp test/crc/crc_tb.v src/crc_unit.v ; vvp /tmp/crc.vvp
`default_nettype none
module crc_tb;
  reg clk=0; always #5 clk=~clk;
  reg rst_n, init, feed, din;
  integer errors=0;

  // ---- CRC5 (USB) ----
  wire [4:0]  crc5_o;
  crc_unit #(.W(5), .POLY_R(5'h14), .INIT(5'h1F), .XOROUT(5'h1F)) u5
    (.clk(clk),.rst_n(rst_n),.init(init),.feed(feed),.din(din),.crc_out(crc5_o));
  // ---- CRC16 (USB) ----
  reg feed16; wire [15:0] crc16_o;
  crc_unit #(.W(16),.POLY_R(16'hA001),.INIT(16'hFFFF),.XOROUT(16'hFFFF)) u16
    (.clk(clk),.rst_n(rst_n),.init(init),.feed(feed16),.din(din),.crc_out(crc16_o));
  // ---- CRC32 (Ethernet) ----
  reg feed32; wire [31:0] crc32_o;
  crc_unit #(.W(32),.POLY_R(32'hEDB88320),.INIT(32'hFFFFFFFF),.XOROUT(32'hFFFFFFFF)) u32
    (.clk(clk),.rst_n(rst_n),.init(init),.feed(feed32),.din(din),.crc_out(crc32_o));

  integer i,k;
  reg [7:0] desc [0:7];
  reg [7:0] chk  [0:8];
  task feedbit(input b); begin din=b; feed=1; feed16=1; feed32=1; @(posedge clk); #1 feed=0; feed16=0; feed32=0; end endtask

  initial begin
    desc[0]=8'h12;desc[1]=8'h01;desc[2]=8'h10;desc[3]=8'h01;desc[4]=8'h00;desc[5]=8'h00;desc[6]=8'h00;desc[7]=8'h08;
    chk[0]="1";chk[1]="2";chk[2]="3";chk[3]="4";chk[4]="5";chk[5]="6";chk[6]="7";chk[7]="8";chk[8]="9";
    rst_n=0; init=0; feed=0; feed16=0; feed32=0; din=0; #12 rst_n=1; @(posedge clk);

    // ---- CRC5: feed field11=0x0A, 11 bits LSB-first ----
    init=1; @(posedge clk); #1 init=0;
    for (i=0;i<11;i=i+1) begin din=(16'h000A>>i)&1; feed=1; @(posedge clk); #1 feed=0; end
    if (crc5_o===5'h1B) $display("  CRC5  = 0x%02X  PASS (USB token, sigrok-verified 0x1B)",crc5_o);
    else begin $display("  CRC5  = 0x%02X  FAIL (expected 0x1B)",crc5_o); errors=errors+1; end

    // ---- CRC16: feed 8 descriptor bytes LSB-first ----
    init=1; @(posedge clk); #1 init=0;
    for (i=0;i<8;i=i+1) for (k=0;k<8;k=k+1) begin din=(desc[i]>>k)&1; feed16=1; @(posedge clk); #1 feed16=0; end
    if (crc16_o===16'h7711) $display("  CRC16 = 0x%04X  PASS (USB descriptor, sigrok-verified 0x7711)",crc16_o);
    else begin $display("  CRC16 = 0x%04X  FAIL (expected 0x7711)",crc16_o); errors=errors+1; end

    // ---- CRC32: feed "123456789" LSB-first ----
    init=1; @(posedge clk); #1 init=0;
    for (i=0;i<9;i=i+1) for (k=0;k<8;k=k+1) begin din=(chk[i]>>k)&1; feed32=1; @(posedge clk); #1 feed32=0; end
    if (crc32_o===32'hCBF43926) $display("  CRC32 = 0x%08X  PASS (PUBLISHED CRC-32 check value)",crc32_o);
    else begin $display("  CRC32 = 0x%08X  FAIL (expected 0xCBF43926)",crc32_o); errors=errors+1; end

    if (errors==0) $display("CRC_UNIT: ALL PASS -- on-chip arithmetic matches independent references");
    else $display("CRC_UNIT: %0d FAIL", errors);
    $finish;
  end
endmodule
`default_nettype wire
