// bitstuff_tb.v -- self-check the on-chip USB bit-stuffer vs a software reference.
// Feeds a bit stream; the unit must insert a 0 after every run of 5 ones.
// Reference checked here: input 0xFF,0xFF (16 ones LSB-first) -> stuffed stream has a
// 0 inserted after each 5th one: 11111 0 11111 0 11111 0 1  (16 ones -> 3 stuffs).
`default_nettype none
module bitstuff_tb;
  reg clk=0; always #5 clk=~clk;
  reg rst_n, clr, en, in_bit;
  wire out_bit, hold;
  bitstuff_unit u(.clk(clk),.rst_n(rst_n),.clr(clr),.en(en),.in_bit(in_bit),.out_bit(out_bit),.hold(hold));

  // 16 input ones (two 0xFF bytes). Drive producer with flow control.
  integer consumed, emitted, run, stuffs, errors;
  reg prev_run_bad;
  initial begin
    rst_n=0; clr=0; en=0; in_bit=1; consumed=0; emitted=0; run=0; stuffs=0; errors=0;
    #12 rst_n=1; clr=1; @(posedge clk); #1 clr=0;
    // feed 16 ones with flow control: advance input only when !hold.
    // out_bit/hold are combinational from the registered ones-run, so sample them
    // DURING the cycle (after they settle) and commit ones at the following edge.
    in_bit = 1'b1; en = 1'b1;
    while (consumed < 16) begin
      #1;                                           // let out_bit/hold settle for this cycle
      emitted = emitted + 1;
      if (out_bit===1'b1) begin
        run = run + 1;
        if (run > 5) begin errors=errors+1; end     // never more than 5 consecutive ones out
      end else begin
        if (run != 5) begin errors=errors+1; end     // a 0 must appear exactly after 5 ones
        run = 0; stuffs = stuffs + 1;
      end
      if (!hold) consumed = consumed + 1;             // input advanced only when not stuffing
      @(posedge clk);                                 // commit the ones-run register
    end
    // after 16 ones, 3 stuff-0s must have been inserted (after ones #5,#10,#15)
    if (stuffs===3 && errors===0)
      $display("  bitstuff: 16 ones -> %0d stuffed-0 inserted, no run>5  PASS (USB bit-stuffing)", stuffs);
    else
      $display("  bitstuff: stuffs=%0d errors=%0d  FAIL", stuffs, errors);
    $display("%s", (stuffs===3 && errors===0) ? "BITSTUFF: PASS" : "BITSTUFF: FAIL");
    $finish;
  end
endmodule
`default_nettype wire
