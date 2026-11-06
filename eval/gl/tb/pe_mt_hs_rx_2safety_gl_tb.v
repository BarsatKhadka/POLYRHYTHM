// pe_mt_hs_rx_2safety_gl_tb.v -- bit-exact 2-safety on the submitted netlist. Thread3 runs
// the SAMPLE receive+readback primitive (capture ui_in[5] -> rxu[3] -> RXLD -> uo_out[5],
// DONE on uo_out[6]); threads 0/1/2 are loaded with echo fw and, when +BUSY=1, their inputs
// are driven with heavy toggling so they contend for issue bandwidth. The captured VALUE
// read back must be IDENTICAL for BUSY=0 and BUSY=1 -> the received value is load-invariant
// (a captured pin LEVEL at a scheduled time does not depend on sibling cadence).
`timescale 1ns/1ps
module pe_mt_hs_rx_2safety_gl_tb;
  reg clk=0,rst_n=0,running=0,busy=0; reg [7:0] ui_ctl=0; reg dat=0; reg s0=0,s1=0,s4=0;
  wire [7:0] uo_out,uio_out,uio_oe; wire [7:0] uio_in=8'b0; wire [7:0] ui_in;
  assign ui_in[0]=running?(busy?s0:1'b0):ui_ctl[0]; assign ui_in[1]=running?(busy?s1:1'b0):ui_ctl[1];
  assign ui_in[2]=ui_ctl[2]; assign ui_in[3]=ui_ctl[3]; assign ui_in[4]=running?(busy?s4:1'b0):1'b0;
  assign ui_in[5]=running?dat:1'b0; assign ui_in[6]=1'b0; assign ui_in[7]=1'b0;
  tt_um_barsat_pe_chip_mt_hs_rx dut(.ui_in(ui_in),.uo_out(uo_out),.uio_in(uio_in),
    .uio_out(uio_out),.uio_oe(uio_oe),.ena(1'b1),.clk(clk),.rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf; initial if($value$plusargs("sdf=%s",_sdf)) $sdf_annotate(_sdf,dut);
`endif
  always #10 clk=~clk;
  reg [1023:0] f3,e0,e1,e4; integer BIT; reg [31:0] p3[0:31],q0[0:31],q1[0:31],q4[0:31],img[0:127]; integer wi,bi,k;
  reg sib=0; always #70 sib=~sib;
  always @(posedge clk) if(running&&busy) begin s0<=sib; s1<=~sib; s4<=sib; end
  task spi_bit(input b); begin ui_ctl[1]=b; @(negedge clk); ui_ctl[0]=1; repeat(3)@(negedge clk); ui_ctl[0]=0; repeat(3)@(negedge clk); end endtask
  initial begin
    if(!$value$plusargs("BIT=%d",BIT)) BIT=1;
    void'($value$plusargs("BUSY=%d",busy));
    if(!$value$plusargs("PROG=%s",f3)) begin $display("TB_RESULT FAIL: no +PROG"); $finish; end
    void'($value$plusargs("E0=%s",e0)); void'($value$plusargs("E1=%s",e1)); void'($value$plusargs("E4=%s",e4));
    for(k=0;k<32;k=k+1) begin p3[k]=0;q0[k]=0;q1[k]=0;q4[k]=0; end
    for(k=0;k<128;k=k+1) img[k]=0;
    $readmemh(f3,p3); if(e0[7:0]!=0)$readmemh(e0,q0); if(e1[7:0]!=0)$readmemh(e1,q1); if(e4[7:0]!=0)$readmemh(e4,q4);
    for(k=0;k<32;k=k+1) begin img[0+k]=q0[k]; img[32+k]=q1[k]; img[64+k]=q4[k]; img[96+k]=p3[k]; end
    dat=BIT[0];
    ui_ctl=8'b0; ui_ctl[2]=1; rst_n=0; repeat(64)@(negedge clk); rst_n=1; repeat(32)@(negedge clk); ui_ctl[2]=0;
    for(wi=0;wi<128;wi=wi+1) for(bi=31;bi>=0;bi=bi-1) spi_bit(img[wi][bi]);
    ui_ctl[2]=1; repeat(4)@(negedge clk);
    ui_ctl[3]=1; running<=1;
    while(uo_out[6]!==1'b1) @(negedge clk); repeat(2)@(negedge clk);
    $display("TB_RESULT %s: thread3 received bit=%0d, read back %b under BUSY=%0d (siblings %s)",
      (uo_out[5]===BIT[0])?"VALUE":"FAIL", BIT[0], uo_out[5], busy, busy?"contending":"idle");
    $finish;
  end
  initial begin #80000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
