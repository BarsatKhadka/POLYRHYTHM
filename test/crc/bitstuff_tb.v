// bitstuff_tb.v -- boundary test of the parameterized bit-stuffer (src/bitstuff_unit.v).
// Verifies the exact cases a reviewer flagged for USB (STUFF_AFTER=6) vs CAN (=5):
//   * a run of (N-1) ones emits NO stuff;
//   * a run of >= N ones emits a stuffed 0 EXACTLY after the N-th one;
//   * the emitted stream never has more than N consecutive ones, including runs that
//     continue (N+1, and a 16-one run crossing byte boundaries -> a stuff every N).
// out_bit/hold are combinational from the registered ones-run, so sample DURING the
// cycle (after settle) and commit at the following posedge.
//   iverilog -g2012 -Pbitstuff_tb.N=6 -o /tmp/bs.vvp test/crc/bitstuff_tb.v src/bitstuff_unit.v ; vvp /tmp/bs.vvp
`default_nettype none
module bitstuff_tb #(parameter N = 6);
  reg clk=0; always #5 clk=~clk;
  reg rst_n, clr, en, in_bit;
  wire out_bit, hold;
  bitstuff_unit #(.STUFF_AFTER(N)) u
    (.clk(clk),.rst_n(rst_n),.clr(clr),.en(en),.in_bit(in_bit),.out_bit(out_bit),.hold(hold));

  integer errors;

  // feed `nones` consecutive 1s (continuous, flow-controlled); report the output run
  // pattern: first-stuff position and max run. Returns via the globals below.
  integer first_stuff, maxrun, run, fed, guard;
  task feed_ones(input integer nones); begin
    clr=1; @(posedge clk); #1 clr=0;
    first_stuff=-1; maxrun=0; run=0; fed=0; guard=0;
    in_bit=1'b1; en=1'b1;
    while (fed < nones && guard < 4*nones+40) begin
      #1;
      if (hold===1'b1) begin if (first_stuff<0) first_stuff=run; run=0; end
      else begin run=run+1; if (run>maxrun) maxrun=run; fed=fed+1; end
      @(posedge clk); guard=guard+1;
    end
    en=0; @(posedge clk);
  end endtask

  task check(input integer nones, input integer exp_first, input [255:0] label); begin
    feed_ones(nones);
    // exp_first = -1 means no stuff expected
    if (exp_first < 0) begin
      if (first_stuff>=0) begin $display("  FAIL %0s: unexpected stuff after %0d ones (N=%0d)",label,first_stuff,N); errors=errors+1; end
      else $display("  PASS %0s: %0d ones, no stuff (N=%0d)",label,nones,N);
    end else begin
      if (first_stuff!==exp_first) begin $display("  FAIL %0s: first stuff after %0d ones, expected %0d",label,first_stuff,exp_first); errors=errors+1; end
      else if (maxrun>N) begin $display("  FAIL %0s: max run %0d > N=%0d",label,maxrun,N); errors=errors+1; end
      else $display("  PASS %0s: first stuff after %0d ones, max run %0d<=%0d",label,first_stuff,maxrun,N);
    end
  end endtask

  initial begin
    errors=0;
    rst_n=0; clr=0; en=0; in_bit=1; #20 rst_n=1;
    check(N-1, -1, "run of N-1 ones");            // no stuff (5 ones for USB)
    check(N+1, N,  "run of N+1 ones");            // stuff EXACTLY after N (7 ones for USB)
    check(N+2, N,  "run of N+2 ones");            // (8 ones) still stuff after N
    check(16,  N,  "16-one cross-byte run");      // first stuff after N; max run capped
    $display("BITSTUFF N=%0d: %s", N, (errors==0)?"PASS":"FAIL");
    if (errors!=0) $finish;
    $finish;
  end
endmodule
`default_nettype wire
