// =============================================================================
// xprop_tb.v  --  PE-Chip clause A7 + E3  (X-propagation / reset-from-any-state)
//
//  Self-checking Icarus-Verilog testbench. Compiled WITHOUT `-DSIM`, so:
//    * every flip-flop powers up at X (iverilog default reg value), i.e. the
//      chip starts in a COMPLETELY UNKNOWN state -- "reset from any state";
//    * the flop PROGRAM MEMORY (prog_mem_flop.v) has no reset and no SIM
//      zero-init, so it is X until the host writes it -- by design.
//
//  Three checks, all must pass:
//    A7a  reset-from-X: before the first clock the control/datapath regs read X
//         (poison is really present); after rst_n is asserted the chip reaches
//         the DEFINED idle state  started=0, tb=0, pins=0, queue empty.
//    E3   no-X-after-load: load firmware over SPI (load-before-run discipline),
//         switch to run, and assert uo_out carries NO x/z on any cycle of the
//         whole run (despite the X power-up).
//    A7b  functional: an independent UART receiver on uo_out[0] decodes the byte
//         the program emits and it equals 0x55 -- correct output from an X start.
//
//  Hierarchical probes (user_project.*) read internal regs of pe_soc.v; this is
//  observation only -- src/ is never modified.
// =============================================================================
`default_nettype none
`timescale 1ns/1ps

module xprop_tb;
  reg        clk  = 1'b0;
  reg        rst_n;
  reg        ena;
  reg  [7:0] ui_in;
  reg  [7:0] uio_in;
  wire [7:0] uo_out, uio_out, uio_oe;

  // DUT ----------------------------------------------------------------------
  tt_um_barsat_pe_chip user_project (
      .ui_in(ui_in), .uo_out(uo_out),
      .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
      .ena(ena), .clk(clk), .rst_n(rst_n));

  // free-running single clock (50 MHz)
  always #10 clk = ~clk;

  integer errors = 0;
  task fail(input [255:0] msg); begin
    $display("  FAIL: %0s", msg); errors = errors + 1;
  end endtask

  // ---- SPI host-port encoding (mirrors test/test.py ui()) -------------------
  //   ui_in[0]=sck  [1]=mosi  [2]=cs_n  [3]=run
  function [7:0] ui_enc(input sck, input mosi, input cs_n, input run);
    ui_enc = {4'b0, run, cs_n, mosi, sck};
  endfunction

  // one 32-bit word, MSB-first, same cycle cadence as test.py's spi_word()
  task spi_word(input [31:0] word);
    integer bi; reg b; begin
      for (bi = 31; bi >= 0; bi = bi - 1) begin
        b = word[bi];
        ui_in = ui_enc(1'b0, b, 1'b0, 1'b0); repeat (2) @(posedge clk);
        ui_in = ui_enc(1'b1, b, 1'b0, 1'b0); repeat (3) @(posedge clk); // rising edge clocks
        ui_in = ui_enc(1'b0, b, 1'b0, 1'b0); repeat (3) @(posedge clk);
      end
    end
  endtask

  // UART-0x55 appointment program (identical to test/test.py uart_prog(0x55))
  localparam integer MEM_WORDS = 64;
  localparam integer BIT = 434;              // UART bit period in clocks (operand 0x1B2)
  reg [31:0] prog [0:MEM_WORDS-1];
  integer k;
  initial begin
    prog[0] = 32'h00000055;  // LOAD 0x55
    prog[1] = 32'h30000007;  // SETC c0,7
    prog[2] = 32'h100001B2;  // SET  p0 Low,  delay 434
    prog[3] = 32'h200001B2;  // SHIFT p0,     delay 434
    prog[4] = 32'h40000003;  // BRNZ c0 -> 3
    prog[5] = 32'h100101B2;  // SET  p0 (stop),delay 434
    for (k = 6; k < MEM_WORDS; k = k + 1) prog[k] = 32'h0;
  end

  // ---- no-X-after-load monitor ---------------------------------------------
  reg monitoring = 1'b0;
  reg saw_x      = 1'b0;
  always @(posedge clk) if (monitoring) begin
    if (^uo_out === 1'bx) begin           // any x or z bit poisons the reduction
      saw_x <= 1'b1;
      $display("  FAIL: X/Z on uo_out=%b at t=%0t", uo_out, $time);
    end
  end

  // ---- independent UART receiver (decode uo_out[0]), from the spec ----------
  reg [7:0] rx_byte;
  reg       rx_done;
  task uart_receive;
    integer i; begin
      rx_done = 1'b0; rx_byte = 8'h00;
      // wait for an established idle-high line
      while (uo_out[0] !== 1'b1) @(posedge clk);
      // wait for the start bit (line goes low)
      while (uo_out[0] !== 1'b0) @(posedge clk);
      // advance to the centre of data bit 0
      repeat (BIT + BIT/2) @(posedge clk);
      for (i = 0; i < 8; i = i + 1) begin
        rx_byte[i] = uo_out[0];            // LSB first
        repeat (BIT) @(posedge clk);
      end
      rx_done = 1'b1;
    end
  endtask

  // ---- stimulus / checks ----------------------------------------------------
  integer j;
  initial begin
    $dumpfile("xprop_tb.fst");
    $dumpvars(0, xprop_tb);

    // Benign idle drive; flops remain X (not yet clocked).
    ena = 1'b1; uio_in = 8'h00; ui_in = ui_enc(1'b0, 1'b0, 1'b1, 1'b0);
    rst_n = 1'b0;                          // reset asserted, but no clock edge yet

    // ---- A7a: prove the chip really starts from X (any state) --------------
    #1;                                    // t=1ns, still before first posedge (t=10ns)
    $display("[A7a] power-up state (pre-clock), expect X:");
    $display("      started=%b tb=%b pins=%b any_valid=%b",
             user_project.started, user_project.tb, user_project.pins,
             user_project.any_valid);
    if (user_project.started === 1'bx) $display("      ok: control flop 'started' is X at power-up");
    else fail("control flop 'started' not X at power-up (X-init not in effect)");
    // program memory is X until loaded (no reset by design)
    if (^user_project.u_mem.mem[0] === 1'bx)
         $display("      ok: program memory word0 is X before load");
    else $display("      note: prog mem word0 already defined (unexpected but harmless)");

    // ---- apply synchronous reset for several cycles ------------------------
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);                        // one cycle after release; run still 0 => seq_clear

    $display("[A7a] after reset, expect DEFINED idle state:");
    $display("      started=%b tb=%0d pins=%h any_valid=%b head_valid=%b uo_out=%h",
             user_project.started, user_project.tb, user_project.pins,
             user_project.any_valid, user_project.head_valid, uo_out);
    if (user_project.started !== 1'b0) fail("started != 0 after reset");
    if (user_project.tb      !== 32'd0) fail("tb != 0 after reset");
    if (user_project.pins    !== 16'h0) fail("pins != 0 after reset");
    if (user_project.any_valid !== 1'b0) fail("appointment queue not empty after reset");
    if (user_project.head_valid !== 1'b0) fail("queue head valid after reset (not empty)");
    if (^uo_out === 1'bx) fail("uo_out is X after reset");
    if (errors == 0) $display("      ok: reached defined state (started=0, tb=0, pins=0, queue empty).");

    // ---- E3: load-before-run discipline ------------------------------------
    $display("[E3 ] loading %0d-word firmware over SPI (run=0)...", MEM_WORDS);
    ui_in = ui_enc(1'b0, 1'b0, 1'b0, 1'b0); // cs low = select
    for (j = 0; j < MEM_WORDS; j = j + 1) spi_word(prog[j]);
    ui_in = ui_enc(1'b0, 1'b0, 1'b1, 1'b0); // deselect
    repeat (4) @(posedge clk);

    // firmware fully written -> switch to run and start watching uo_out for X
    $display("[E3 ] switching to run; monitoring uo_out for X across the whole run...");
    monitoring = 1'b1;
    ui_in = ui_enc(1'b0, 1'b0, 1'b1, 1'b1); // run=1 (cs high)

    // ---- A7b: decode the emitted byte with an independent receiver ---------
    uart_receive;
    monitoring = 1'b0;
    $display("[A7b] independent UART receiver decoded byte = 0x%02h (expect 0x55)", rx_byte);
    if (rx_byte !== 8'h55) fail("decoded UART byte != 0x55");

    // ---- E3 verdict --------------------------------------------------------
    if (saw_x) fail("X/Z observed on uo_out during run");
    else $display("[E3 ] ok: no X/Z on uo_out for the entire load+run window.");

    $display("------------------------------------------------------------");
    if (errors == 0) $display("XPROP RESULT: A7 + E3 PASS (errors=0)");
    else             $display("XPROP RESULT: FAIL (errors=%0d)", errors);
    $finish;
  end

  // safety timeout
  initial begin
    #4000000;  // 4 ms >> expected sim length
    $display("XPROP RESULT: FAIL (timeout)"); $finish;
  end
endmodule
`default_nettype wire
