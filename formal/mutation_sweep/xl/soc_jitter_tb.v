// pe_soc_a3_tb.v -- A3 input appointments on the real integrated SoC. A UART-RX
// recogniser program (TSTAMP the start edge, then SAMPLE the 8 bit-centres) runs
// against a live UART frame driven on input pin6 (ui_in[6]); the captured bits are
// checked to reassemble the byte, the start-edge timestamp is checked, and the
// A4 parallel read-back port (ui_in[4]=read-enable, ui_in[5]=advance) is exercised.
//   iverilog -g2012 -DSIM rtl/pe_soc_a3_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module soc_jitter_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0, k;
  // new-coverage state: program checksum + serial read-back + overflow
  reg [31:0] exp_xor;
  reg [15:0] exp_csum, got_csum, exp_rx, got_rx;
  reg        drive_frame = 1'b1;     // gates the UART frame driver during read-back
  reg [31:0] ovf [0:49];             // sample-heavy program used to overflow the RX FIFO

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // ---- ADDED zero-jitter / zero-late oracle (the gap E16-XL found): the committed
  //      single-thread SoC TBs check appointment VALUES + relative timing but never
  //      assert the EXACT absolute fire tick or late==0, so a uniform timing offset in
  //      the due-precompute (tb_next / due_r) survives. Assert it here. ----
  integer jit_err = 0;
  always @(posedge clk) begin
    if (dut.started) begin
      if (dut.fire && (dut.tb !== dut.head_key)) begin
        jit_err = jit_err + 1;
        $display("  FAIL jitter: fire at tb=%0d but head_key=%0d", dut.tb, dut.head_key);
      end
      if (dut.late === 1'b1) begin
        jit_err = jit_err + 1;
        $display("  FAIL late asserted at tb=%0d (appointment fired after its deadline)", dut.tb);
      end
    end
  end

  // Recogniser program (pin6 = UART RX line, mask 0x40):
  //  TSTAMP pin6 falling      -> rx[0] = (tag 10, start-edge time)
  //  LOAD 110 ; SAMPLE 0x40   -> rx[1] = bit0  (fires at tb=110)
  //  (LOAD 40 ; SAMPLE 0x40) x7 -> rx[2..8] = bits 1..7 (tb 150,190,...,390)
  // encodings: SETM family op=7 (0x7.......). kind in flags[5:4]: SAMPLE=01 (0x10<<16
  //   -> flags byte 0x10 => word bit 20). TSTAMP=10 (flags 0x20), edge rising=bit0.
  //  TSTAMP pin6 falling: op7, kind=10 (flags[5:4]=10 -> flags=0x20), edge=0, operand=1<<6=0x40
  //     word = 0x7000_0000 | (0x20<<16) | 0x40 = 0x70200040
  //  SAMPLE mask 0x40: op7, kind=01 (flags=0x10), operand=0x40 -> 0x70100040
  //  LOAD n: 0x0000_00nn
  localparam [31:0] TSTAMP6 = 32'h70200040;
  localparam [31:0] SAMPLE6 = 32'h70100040;
  // ends with a 2-instruction spin (SETC c0,1 ; BRNZ c0,->17) so pc never runs off
  // into uninitialised memory (which would decode as spurious ops and re-arm TSTAMP).
  reg [31:0] prog [0:18];
  initial begin
    prog[0]  = TSTAMP6;
    prog[1]  = 32'h0000006E;  // LOAD 110
    prog[2]  = SAMPLE6;
    for (k = 0; k < 7; k = k + 1) begin
      prog[3 + 2*k] = 32'h00000028; // LOAD 40
      prog[4 + 2*k] = SAMPLE6;
    end
    prog[17] = 32'h30000001;  // SETC c0, 1   (addr 17 = loop top)
    prog[18] = 32'h40000011;  // BRNZ c0, ->17 (spin forever)
  end

  // UART frame on pin6, timed against the internal time base dut.tb.
  // byte 0x53 = 0b01010011, LSB-first. P=40 ticks/bit, start falls at tb=50.
  localparam [7:0] BYTE = 8'h53;
  localparam P = 40, START = 50;
  always @(posedge clk) begin
    if (dut.started && drive_frame) begin
      if (dut.tb < START)                       ui_in[6] <= 1'b1;             // idle
      else if (dut.tb < START + P)              ui_in[6] <= 1'b0;             // start bit
      else if (dut.tb < START + P + 8*P) begin                               // 8 data bits
        ui_in[6] <= BYTE[(dut.tb - START - P) / P];
      end else                                  ui_in[6] <= 1'b1;             // stop/idle
    end
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // A4 serial read-back: latch the selected source (ui_in[5] rising), then shift
  // 16 bits out of the MISO pin uo_out[7], MSB first, one bit per serial-clock
  // (ui_in[0]) rising edge. Caller has already set the serial domain
  // (ui_in[7]=1, ui_in[4]=0) and the source select ui_in[6].
  task serial_read16(output [15:0] val);
    integer kk;
    begin
      ui_in[5] = 1; repeat (4) @(negedge clk); ui_in[5] = 0; repeat (4) @(negedge clk);
      val = 16'b0;
      for (kk = 0; kk < 16; kk = kk + 1) begin
        @(negedge clk);
        val = {val[14:0], uo_out[7]};                 // MSB first
        if (kk < 15) begin                            // one SRCLK rising edge -> shift
          ui_in[0] = 1; repeat (3) @(negedge clk);
          ui_in[0] = 0; repeat (3) @(negedge clk);
        end
      end
    end
  endtask

  reg [7:0] recovered;
  integer start_ts;
  initial begin
    ui_in = 8'b0; ui_in[2] = 1; ui_in[6] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 19; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                       // run
    repeat (600) @(negedge clk);        // run past the whole frame (tb ~ 390)

    // --- check captures via the RX FIFO (hierarchical) ---
    // Expect 9 entries: rx[0]=start timestamp (tag 10), rx[1..8]=bit samples (tag 01).
    if (dut.rx_wr !== 5'd9) begin
      errors = errors + 1; $display("  FAIL capture count: rx_wr=%0d (expected 9)", dut.rx_wr);
    end
    if (dut.rx_mem[0][17:16] !== 2'b10) begin
      errors = errors + 1; $display("  FAIL rx[0] tag=%b (expected 10 TSTAMP)", dut.rx_mem[0][17:16]);
    end
    start_ts = dut.rx_mem[0][15:0];
    // start edge is at tb=50, +2 sync +~1 detect -> expect ~52..54
    if (start_ts < 50 || start_ts > 56) begin
      errors = errors + 1; $display("  FAIL start timestamp=%0d (expected ~52)", start_ts);
    end
    recovered = 8'b0;
    for (k = 0; k < 8; k = k + 1) begin
      if (dut.rx_mem[1 + k][17:16] !== 2'b01) begin
        errors = errors + 1; $display("  FAIL rx[%0d] tag not SAMPLE", 1 + k);
      end
      recovered[k] = dut.rx_mem[1 + k][6];   // sampled pin6 bit
    end
    if (recovered !== BYTE) begin
      errors = errors + 1; $display("  FAIL recovered byte 0x%02X (expected 0x%02X)", recovered, BYTE);
    end

    // --- exercise the A4 parallel read-back port: read rx[0] out on the pins ---
    drive_frame = 1'b0;                                          // stop driving pin6; TB owns ui_in[6]
    ui_in[3] = 1; ui_in[4] = 1; repeat (4) @(negedge clk);       // read-enable (allow sync)
    if ({uio_out, uo_out} !== dut.rx_mem[0][15:0]) begin
      errors = errors + 1;
      $display("  FAIL readback head = %h (expected %h)", {uio_out, uo_out}, dut.rx_mem[0][15:0]);
    end
    ui_in[5] = 1; repeat (4) @(negedge clk); ui_in[5] = 0;       // advance (pop) -- hold through the 2-flop sync + edge detect
    repeat (4) @(negedge clk);
    if ({uio_out, uo_out} !== dut.rx_mem[1][15:0]) begin
      errors = errors + 1;
      $display("  FAIL readback after pop = %h (expected %h)", {uio_out, uo_out}, dut.rx_mem[1][15:0]);
    end

    // ============================================================================
    // NEW COVERAGE (A4 serial read-back + overflow surfacing, H1 checksum)
    // ============================================================================

    // --- (c) program-memory CHECKSUM read-back (H1) ---
    // The chip XOR-accumulates every loaded word; read the 16-bit folded value back
    // over the serial port (source-select ui_in[6]=1) and compare to the checksum
    // computed here over the known program (prog[0..18]).
    exp_xor = 32'b0;
    for (k = 0; k < 19; k = k + 1) exp_xor = exp_xor ^ prog[k];
    exp_csum = exp_xor[15:0] ^ exp_xor[31:16];
    ui_in[4] = 0; ui_in[0] = 0; ui_in[5] = 0;                    // leave parallel port
    ui_in[6] = 1; ui_in[7] = 1;                                  // serial domain, checksum source
    repeat (6) @(negedge clk);                                   // settle ser_en + source
    serial_read16(got_csum);
    if (got_csum !== exp_csum) begin
      errors = errors + 1;
      $display("  FAIL checksum read-back = %h (expected %h)", got_csum, exp_csum);
    end else
      $display("  OK   checksum read-back = 0x%04X (XOR-fold of 19 program words)", got_csum);
    // sanity: the live RTL accumulator must match too
    if (dut.csum16 !== exp_csum) begin
      errors = errors + 1;
      $display("  FAIL dut.csum16 = %h (expected %h)", dut.csum16, exp_csum);
    end

    // --- (a) SERIAL read-back of an RX word, bit-exact ---
    // Source-select ui_in[6]=0 => RX FIFO head data[15:0]. Snapshot the head the
    // chip will present, stream it out serially, and require an exact match.
    ui_in[6] = 0; repeat (6) @(negedge clk);                     // source = RX head
    exp_rx = dut.rx_mem[dut.rx_rd[3:0]][15:0];                   // word the chip will shift
    serial_read16(got_rx);
    if (got_rx !== exp_rx) begin
      errors = errors + 1;
      $display("  FAIL serial RX read-back = %h (expected %h)", got_rx, exp_rx);
    end else
      $display("  OK   serial RX read-back = 0x%04X (bit-exact)", got_rx);
    ui_in[7] = 0; repeat (2) @(negedge clk);                     // leave serial domain

    // --- (b) rx_overflow becomes observable to the host ---
    // Reload a sample-heavy program (20 SAMPLE appts) so the 16-entry RX FIFO
    // overflows, then read the sticky rx_overflow flag back: first in the A13
    // status word (uo_out[1]), then on the dedicated serial-mode pin (uo_out[6]).
    ui_in[3] = 0; ui_in[4] = 0;                                  // halt (seq_clear): clears FIFO + overflow
    repeat (4) @(negedge clk);
    rst_n = 0; ui_in[2] = 1;                                     // reset rezeros load_addr; deselect
    repeat (6) @(negedge clk);
    rst_n = 1; ui_in[2] = 0;                                     // release; select
    repeat (2) @(negedge clk);
    for (k = 0; k < 20; k = k + 1) begin
      ovf[2*k]   = 32'h00000028;   // LOAD 40
      ovf[2*k+1] = 32'h70100040;   // SAMPLE mask 0x40
    end
    ovf[40] = 32'h30000001;        // SETC c0,1
    ovf[41] = 32'h40000028;        // BRNZ c0 -> 40 (spin)
    for (wi = 0; wi < 42; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(ovf[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                                                // run
    repeat (2000) @(negedge clk);                                // 20 samples fire (keys 40..800)
    if (dut.rx_overflow !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL rx_overflow not set after 20 samples into a 16-deep FIFO");
    end
    // observe through the A13 status word: ui_in[4]=1 & ui_in[7]=1, bit[1]=rx_overflow
    ui_in[4] = 1; ui_in[7] = 1; repeat (4) @(negedge clk);
    if (uo_out[1] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL rx_overflow not visible in status word (uo_out[1]=%b)", uo_out[1]);
    end else
      $display("  OK   rx_overflow visible in A13 status word uo_out[1]");
    // observe on the dedicated serial-mode pin uo_out[6]
    ui_in[4] = 0; ui_in[6] = 0; repeat (4) @(negedge clk);       // serial domain
    if (uo_out[6] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL rx_overflow not visible on serial-mode pin (uo_out[6]=%b)", uo_out[6]);
    end else
      $display("  OK   rx_overflow visible on serial-mode pin uo_out[6]");

    errors = errors + (jit_err > 0 ? 1 : 0);
    if (errors == 0)
      $display("TB_RESULT PASS: zero-jitter + zero-late verified (every fire at tb==head_key, late stayed 0); A3 UART-RX byte 0x%02X recovered; start-edge TSTAMP=%0d; A4 parallel + SERIAL read-back OK; H1 checksum 0x%04X verified; rx_overflow surfaced", recovered, start_ts, got_csum);
    else
      $display("TB_RESULT FAIL: errors=%0d recovered=0x%02X", errors, recovered);
    $finish;
  end
endmodule
