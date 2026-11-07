`timescale 1ns/1ps
module probe_tb;
  reg clk=0, rst_n=0; reg [7:0] ui_in=0, uio_in=0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi,bi; reg [31:0] prog[0:63]; integer PROGN; integer fire_cyc=-1, cyc=0;
  tt_um_barsat_pe_chip dut(.ui_in(ui_in),.uo_out(uo_out),.uio_in(uio_in),
    .uio_out(uio_out),.uio_oe(uio_oe),.ena(1'b1),.clk(clk),.rst_n(rst_n));
  always #10 clk=~clk;
  task spi_bit(input b); begin ui_in[1]=b; @(negedge clk); ui_in[0]=1;
    repeat(3)@(negedge clk); ui_in[0]=0; repeat(3)@(negedge clk); end endtask
  task load_and_run(input integer ncyc); begin
    ui_in=8'b0; ui_in[2]=1; rst_n=0; repeat(4)@(negedge clk); rst_n=1; ui_in[2]=0;
    for(wi=0;wi<PROGN;wi=wi+1) for(bi=31;bi>=0;bi=bi-1) spi_bit(prog[wi][bi]);
    ui_in[2]=1; repeat(4)@(negedge clk);
    ui_in[3]=1;
    begin:runblk integer j; for(j=0;j<ncyc;j=j+1) begin @(negedge clk); cyc=cyc+1;
      if(uo_out[0]===1'b1 && fire_cyc<0) fire_cyc=cyc; end end
  end endtask
  initial begin
    // SET p0=HIGH delay=5 (0x1<<28 | pin0 | hi<<16 | delay) then spin
    prog[0]=32'h10010005; prog[1]=32'h30000001; prog[2]=32'h40000001; PROGN=3;
    load_and_run(120);
    $display("PROBE first uo_out[0] high at run-cycle %0d", fire_cyc);
    $finish;
  end
endmodule
