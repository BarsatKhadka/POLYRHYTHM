// pe_mt_hs_rx_bit_gl_tb.v -- gate-level single-bit level RECEIVE+readback on the submitted
// netlist. TB holds ui_in[5]=BIT (constant); thread3 SAMPLEs it into rxu[3], RXLDs, drives
// uo_out[5]=captured, raises uo_out[6]=DONE. TB reads uo_out[5] after pin6 rises; must == BIT.
`timescale 1ns/1ps
module pe_mt_hs_rx_bit_gl_tb;
  reg clk=0,rst_n=0,running=0; reg [7:0] ui_ctl=0; reg dat=0;
  wire [7:0] uo_out,uio_out,uio_oe; wire [7:0] uio_in=8'b0; wire [7:0] ui_in;
  assign ui_in[0]=running?1'b0:ui_ctl[0]; assign ui_in[1]=running?1'b0:ui_ctl[1];
  assign ui_in[2]=ui_ctl[2]; assign ui_in[3]=ui_ctl[3]; assign ui_in[4]=1'b0;
  assign ui_in[5]=running?dat:1'b0; assign ui_in[6]=1'b0; assign ui_in[7]=1'b0;
  tt_um_barsat_pe_chip_mt_hs_rx dut(.ui_in(ui_in),.uo_out(uo_out),.uio_in(uio_in),
    .uio_out(uio_out),.uio_oe(uio_oe),.ena(1'b1),.clk(clk),.rst_n(rst_n));
  always #10 clk=~clk;
  reg [1023:0] f3; integer BIT; reg [31:0] p3[0:31],img[0:127]; integer wi,bi,k;
  task spi_bit(input b); begin ui_ctl[1]=b; @(negedge clk); ui_ctl[0]=1; repeat(3)@(negedge clk); ui_ctl[0]=0; repeat(3)@(negedge clk); end endtask
  initial begin
    if(!$value$plusargs("BIT=%d",BIT)) BIT=1;
    if(!$value$plusargs("PROG=%s",f3)) begin $display("TB_RESULT FAIL: no +PROG"); $finish; end
    for(k=0;k<32;k=k+1) p3[k]=0; for(k=0;k<128;k=k+1) img[k]=0;
    $readmemh(f3,p3); for(k=0;k<32;k=k+1) img[96+k]=p3[k];
    dat=BIT[0];
    ui_ctl=8'b0; ui_ctl[2]=1; rst_n=0; repeat(64)@(negedge clk); rst_n=1; repeat(32)@(negedge clk); ui_ctl[2]=0;
    for(wi=0;wi<128;wi=wi+1) for(bi=31;bi>=0;bi=bi-1) spi_bit(img[wi][bi]);
    ui_ctl[2]=1; repeat(4)@(negedge clk);
    ui_ctl[3]=1; running<=1;
    while(uo_out[6]!==1'b1) @(negedge clk);     // wait for DONE marker
    repeat(2)@(negedge clk);
    $display("TB_RESULT %s: thread3 SAMPLE-received bit=%0d, read back uo_out[5]=%b on the netlist",
      (uo_out[5]===BIT[0])?"PASS":"FAIL", BIT[0], uo_out[5]);
    $finish;
  end
  initial begin #60000000; $display("TB_RESULT FAIL: timeout (no DONE marker)"); $finish; end
endmodule
