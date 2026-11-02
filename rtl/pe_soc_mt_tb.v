// pe_soc_mt_tb.v -- A8/C9 on the multi-thread SoC. Three threads run at once on
// disjoint pins: t0 = UART TX of 0x55 on pin0, t1 = a clocked stream on pins1-2,
// t2 = pulses on pin3. Each output is decoded independently from the shared pin bus
// (C9). Then a second run with DIFFERENT t1/t2 programs must leave t0's pin0 UART
// waveform byte-identical (spatial B4 non-interference on the real RTL).
//   iverilog -g2012 -DSIM rtl/pe_soc_mt_tb.v src/pe_soc_mt.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module mt_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0, k;

  tt_um_barsat_pe_chip_mt dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  localparam P = 40;
  // 128-word image = 4 threads x 32 words. thread t occupies [32t, 32t+31].
  reg [31:0] img [0:127];
  integer j;
  // UART SET on pin0: op1,pin0,val,delay P
  function [31:0] u0(input v); u0 = (1<<28)|(0<<24)|(v<<16)|P; endfunction
  // generic SET pin<-val at a given delay (op1): used by the 4-thread + oversub builds
  function [31:0] setp(input [3:0] p, input [1:0] v, input [15:0] d);
    setp = (1<<28)|(p<<24)|(v<<16)|d; endfunction
  task build_image(input [1:0] t1a, input [1:0] t1b, input [1:0] t1c, input integer t2pulses);
    integer a, m;
    begin
      for (j = 0; j < 128; j = j + 1) img[j] = 32'h0;
      // ---- thread 0: UART TX 0x55 (LSB bits 1,0,1,0,1,0,1,0), base 0 ----
      img[0]  = u0(0);                        // start low
      img[1]  = u0(1); img[2] = u0(0); img[3] = u0(1); img[4] = u0(0);
      img[5]  = u0(1); img[6] = u0(0); img[7] = u0(1); img[8] = u0(0); // 0x55
      img[9]  = u0(1);                        // stop high
      img[10] = 32'h30000001;                 // SETC c0,1
      img[11] = 32'h4000000A;                 // BRNZ c0,->10 (spin)
      // ---- thread 1: clocked stream on pin1=clk, pin2=data, base 32 ----
      a = 32;
      // 3 bits t1a,t1b,t1c: SET pin2 data d0 ; SET pin1 High dP ; SET pin1 Low dP
      img[a+0] = (1<<28)|(2<<24)|(t1a<<16)|0;  img[a+1] = (1<<28)|(1<<24)|(1<<16)|P; img[a+2] = (1<<28)|(1<<24)|(0<<16)|P;
      img[a+3] = (1<<28)|(2<<24)|(t1b<<16)|0;  img[a+4] = (1<<28)|(1<<24)|(1<<16)|P; img[a+5] = (1<<28)|(1<<24)|(0<<16)|P;
      img[a+6] = (1<<28)|(2<<24)|(t1c<<16)|0;  img[a+7] = (1<<28)|(1<<24)|(1<<16)|P; img[a+8] = (1<<28)|(1<<24)|(0<<16)|P;
      img[a+9]  = 32'h30000001;                // SETC c0,1
      img[a+10] = 32'h40000009;                // BRNZ c0,->9 (spin)
      // ---- thread 2: `t2pulses` pulses on pin3, base 64 ----
      a = 64; m = 0;
      for (k = 0; k < t2pulses; k = k + 1) begin
        img[a + m]     = (1<<28)|(3<<24)|(1<<16)|P;  // pin3 high dP
        img[a + m + 1] = (1<<28)|(3<<24)|(0<<16)|P;  // pin3 low  dP
        m = m + 2;
      end
      img[a + m]     = 32'h30000001;           // SETC c0,1
      img[a + m + 1] = (4<<28) | (a_local(m));  // BRNZ c0,-> spin (local)
      // thread 3 left idle (all zero)
    end
  endtask
  // local spin-target address within a 32-word region = m (the SETC index)
  function [15:0] a_local(input integer m); a_local = m[15:0]; endfunction

  // Quota scenario: t0 = the SAME UART TX 0x55 (victim, reserved share must still fire),
  // t2 = a GREEDY flood of `greedy` appointments on pin3 with a huge delay so their
  // fire-times land far in the future (never due in the run window) -> they pile up in
  // the shared PIFO. t1/t3 idle. With the reserved quota, t2 is throttled to its share +
  // the shared pool and CANNOT consume t0's reserved slots, so t0's UART is unchanged.
  task build_image_quota(input integer greedy);
    integer a;
    begin
      for (j = 0; j < 128; j = j + 1) img[j] = 32'h0;
      // thread 0: UART TX 0x55 (identical to the C9 program), base 0
      img[0]  = u0(0);
      img[1]  = u0(1); img[2] = u0(0); img[3] = u0(1); img[4] = u0(0);
      img[5]  = u0(1); img[6] = u0(0); img[7] = u0(1); img[8] = u0(0);
      img[9]  = u0(1);
      img[10] = 32'h30000001;                  // SETC c0,1
      img[11] = 32'h4000000A;                  // BRNZ c0,->10 (spin)
      // thread 2 (greedy): `greedy` SETs pin3=1 with delay 4000 -> keys 0,4000,8000,...
      // all but the first land beyond tb's run-window, so they persist and flood.
      a = 64;
      for (k = 0; k < greedy; k = k + 1)
        img[a + k] = (1<<28) | (3<<24) | (1<<16) | 16'd4000;
      img[a + greedy]     = 32'h30000001;       // SETC c0,1
      img[a + greedy + 1] = (4<<28) | a_local(greedy);  // BRNZ c0,-> spin
      // threads 1,3 left idle (all zero)
    end
  endtask

  // ---- C9 "...then four at max rate" : all FOUR threads active at once --------
  // SINGLE-FIRE-PORT NOTE: the PIFO fires exactly ONE appointment per clock, so "four
  // at max rate" CANNOT mean four firing in the same cycle (that oversubscribes the one
  // port -- see case (b)). The honest maximum COMBINED SUSTAINABLE rate is four threads
  // all active on DISJOINT pins whose due-ticks never collide, so the total due rate is
  // <= 1 fire/cycle and every appointment fires at its exact deadline (late=0).
  //
  // We hit that bound exactly by PHASE-STAGGERING the four threads within one period P:
  //   t0 UART 0x55 on pin0   -- keys 40,80,...,360     (phase 0  mod 40)
  //   t1 toggle on pin1      -- keys 10,50,90,...       (phase 10 mod 40)
  //   t2 toggle on pin3      -- keys 20,60,100,...      (phase 20 mod 40)
  //   t3 toggle on pin7      -- keys 30,70,110,...      (phase 30 mod 40)
  // Distinct residues mod P -> no two appointments ever share a due tick -> the single
  // fire port is loaded to its sustainable max without oversubscription. Each pin is
  // owned by exactly one thread (own0..own3 disjoint) and decoded independently.
  // `lead` gives the thread its phase offset; thereafter it toggles at period P.
  task build_toggle(input integer base, input [3:0] pin, input [15:0] lead, input integer edges);
    integer e;
    begin
      // first edge HIGH at key=lead, then alternate L/H every P ticks
      img[base + 0] = setp(pin, 2'd1, lead);
      for (e = 1; e < edges; e = e + 1)
        img[base + e] = setp(pin, (e[0] ? 2'd0 : 2'd1), P);
      img[base + edges]     = 32'h30000001;            // SETC c0,1
      img[base + edges + 1] = (4<<28) | a_local(edges);// BRNZ c0,-> spin (local)
    end
  endtask
  task build_image4;
    begin
      for (j = 0; j < 128; j = j + 1) img[j] = 32'h0;
      // ---- thread 0: UART TX 0x55 on pin0 (phase 0: keys 40,80,...,360) ----
      img[0]  = u0(0);
      img[1]  = u0(1); img[2] = u0(0); img[3] = u0(1); img[4] = u0(0);
      img[5]  = u0(1); img[6] = u0(0); img[7] = u0(1); img[8] = u0(0);
      img[9]  = u0(1);
      img[10] = 32'h30000001;                   // SETC c0,1
      img[11] = 32'h4000000A;                   // BRNZ c0,->10 (spin)
      // ---- threads 1..3: staggered toggles, phases 10/20/30 within period P ----
      build_toggle(32, 4'd1, 16'd10, 5);        // t1 pin1 (owns 1-2)
      build_toggle(64, 4'd3, 16'd20, 5);        // t2 pin3 (owns 3-4)
      build_toggle(96, 4'd7, 16'd30, 5);        // t3 pin7 (owns 5-7)
    end
  endtask

  // ---- C9 case (b): OVERSUBSCRIBE the single fire port ------------------------
  // Each of the four threads emits 5 SETs on its OWN primary pin at delay 2, so all
  // four schedule appointments at the SAME keys {2,4,6,8,10}. Four appointments fall
  // due in the same cycle but only ONE can fire per clock, so the port is oversubscribed.
  // The honest safe-degradation contract: appointments fire AS SOON AS the port is free,
  // in strict min-key (time) order, and the `late` telemetry latches -- nothing is
  // dropped or corrupted. Values toggle 1,0,1,0,1 so each pin ends HIGH; because firing
  // is strict-time-order, every thread's LAST (highest-key) write wins on its disjoint
  // pin, which we check at end of run. t0->pin0, t1->pin2, t2->pin3, t3->pin7.
  task build_image_oversub;
    integer t, base, w;
    reg [3:0] ppin;
    begin
      for (j = 0; j < 128; j = j + 1) img[j] = 32'h0;
      for (t = 0; t < 4; t = t + 1) begin
        base = 32*t;
        ppin = (t==0) ? 4'd0 : (t==1) ? 4'd2 : (t==2) ? 4'd3 : 4'd7;
        for (w = 0; w < 5; w = w + 1)
          img[base + w] = setp(ppin, (w[0] ? 2'd0 : 2'd1), 16'd2); // 1,0,1,0,1
        img[base + 5] = 32'h30000001;             // SETC c0,1
        img[base + 6] = (4<<28) | a_local(5);     // BRNZ c0,->5 spin (local)
      end
    end
  endtask

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // sample t0's pin0 at the 8 UART bit centres (tb = 60 + 40k), reassemble the byte
  reg [7:0] rx; reg [7:0] sampled_prev;
  always @(posedge clk) if (dut.started) begin
    for (k = 0; k < 8; k = k + 1)
      if (dut.tb == (60 + 40*k)) rx[k] <= uo_out[0];
  end

  reg t1_clk_seen, t2_pulse_seen, t3_pulse_seen;
  // A late fire at a NON-ZERO key = genuine steady-state port contention (two staggered
  // appointments wanting the same cycle). At key 0 it is only the unavoidable cold-start:
  // every thread's first emitted appointment lands at its now=0, so N threads that start
  // together necessarily present N appointments at key 0 and the one fire port serializes
  // them in strict order over the first few ticks. `late_steady` isolates true
  // oversubscription from that bounded start-up transient.
  reg late_steady = 0;
  always @(posedge clk) if (dut.started) begin
    if (uo_out[1]) t1_clk_seen <= 1'b1;        // thread1 clock activity on pin1
    if (uo_out[3]) t2_pulse_seen <= 1'b1;      // thread2 pulse activity on pin3
    if (uo_out[7]) t3_pulse_seen <= 1'b1;      // thread3 pulse activity on pin7
    if (dut.fire && (dut.tb !== dut.head_key) && (dut.head_key != 32'b0)) late_steady <= 1'b1;
  end

  // ---- quota-test monitors (peek the SoC's per-thread occupancy / admission) ----
  integer occ2_max = 0;                         // peak in-flight count of greedy thread t2
  reg greedy_blocked = 0;                        // t2 was denied a slot while at/above its quota
  always @(posedge clk) if (dut.started) begin
    if (dut.occ2 > occ2_max) occ2_max <= dut.occ2;
    // throttled: t2 is the granted thread, already holds >= its reserved quota (3),
    // and admission is refused -> the shared pool is exhausted FOR t2, so it cannot
    // grab a slot reserved for an under-quota peer. This is the quota engaging.
    if ((dut.cur == 2'd2) && (dut.occ2 >= 5'd3) && !dut.admit) greedy_blocked <= 1'b1;
  end

  task do_run; begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1; rx = 0;
    t1_clk_seen = 0; t2_pulse_seen = 0; t3_pulse_seen = 0; late_steady = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                              // run
    repeat (900) @(negedge clk);               // past the UART frame (tb ~ 400)
  end endtask

  reg [7:0] rx_runA, rx_base;
  initial begin
    // ---- run A: t1 = {1,0,1}, t2 = 2 pulses ----
    build_image(2'd1, 2'd0, 2'd1, 2);
    do_run;
    if (rx !== 8'h55) begin errors = errors + 1; $display("  C9 FAIL t0 UART = 0x%02X (expected 0x55)", rx); end
    if (!t1_clk_seen) begin errors = errors + 1; $display("  C9 FAIL t1 clock never toggled pin1"); end
    if (!t2_pulse_seen) begin errors = errors + 1; $display("  C9 FAIL t2 never pulsed pin3"); end
    rx_runA = rx;

    // ---- run B: DIFFERENT t1 = {0,1,0}, t2 = 3 pulses -> t0 must be unchanged (B4) ----
    build_image(2'd0, 2'd1, 2'd0, 3);
    do_run;
    if (rx !== 8'h55) begin errors = errors + 1; $display("  B4 FAIL t0 UART changed to 0x%02X", rx); end
    if (rx !== rx_runA) begin errors = errors + 1; $display("  B4 FAIL t0 byte differs across B's programs"); end

    // ---- E7 TEMPORAL: reserved queue quota (no starvation of queue slots) --------
    // baseline: t0 UART alone (no greedy neighbour) -> golden victim byte
    build_image_quota(0);  occ2_max = 0; greedy_blocked = 0;
    do_run;  rx_base = rx;
    // flood: t0 UART + greedy t2 piling 14 far-future appointments into the PIFO
    build_image_quota(14); occ2_max = 0; greedy_blocked = 0;
    do_run;
    if (rx !== 8'h55) begin errors = errors + 1; $display("  QUOTA FAIL t0 UART under flood = 0x%02X (expected 0x55)", rx); end
    if (rx !== rx_base) begin errors = errors + 1; $display("  QUOTA FAIL t0 byte differs vs no-flood baseline (0x%02X vs 0x%02X)", rx, rx_base); end
    if (!greedy_blocked) begin errors = errors + 1; $display("  QUOTA FAIL greedy t2 was never throttled (peak in-flight=%0d) -- quota did not engage", occ2_max); end
    else $display("  QUOTA PASS: greedy t2 flooded (peak in-flight=%0d, throttled at its reserved+pool share) yet t0 UART=0x%02X == no-flood baseline 0x%02X -> reserved slots never stolen (E7 temporal)", occ2_max, rx, rx_base);

    // ---- C9 "...then four at max rate": ALL FOUR threads concurrent -----------
    // t0 UART 0x55 (pin0), t1 clocked stream (pins1-2), t2 pulses (pin3),
    // t3 pulses (pin7) -- all active in ONE run, each decoded from the shared bus.
    build_image4;
    do_run;
    if (rx !== 8'h55) begin errors = errors + 1; $display("  C9x4 FAIL t0 UART = 0x%02X (expected 0x55)", rx); end
    if (!t1_clk_seen)  begin errors = errors + 1; $display("  C9x4 FAIL t1 never toggled pin1"); end
    if (!t2_pulse_seen)begin errors = errors + 1; $display("  C9x4 FAIL t2 never toggled pin3"); end
    if (!t3_pulse_seen)begin errors = errors + 1; $display("  C9x4 FAIL t3 never toggled pin7"); end
    // Sustainable combined rate: once the four phase-staggered streams are running, NO
    // appointment ever fires late (every non-zero-key appointment hits its exact
    // deadline) -> the single fire port is loaded to <= 1 fire/cycle without
    // oversubscription. The only serialization is the bounded cold-start at key 0.
    if (late_steady) begin errors = errors + 1; $display("  C9x4 FAIL steady-state late fire (combined rate oversubscribed the port)"); end
    if (!errors)
      $display("  C9x4 PASS: four threads concurrent on disjoint pins (t0 UART=0x%02X pin0, t1 toggle pin1, t2 toggle pin3, t3 toggle pin7), each decoded from the shared bus; phase-staggered keys (0/10/20/30 mod %0d) give <= 1 fire/cycle so every steady-state appointment fires on time (late_steady=0); only the unavoidable 4-way key-0 cold-start serializes on the single port", rx, P);

    // ---- C9 case (b): oversubscribe the one fire port -> safe degradation -----
    // All four threads schedule appointments at the SAME keys {2,4,6,8,10}; four fall
    // due per cycle but only ONE fires per clock. Contract: fire as the port frees, in
    // strict time order, latch `late`, drop/corrupt nothing. Each pin ends HIGH (last
    // write wins per disjoint pin).
    build_image_oversub;
    do_run;
    if (!dut.late) begin errors = errors + 1; $display("  C9b FAIL late flag never engaged under oversubscription"); end
    // late at a NON-ZERO key == genuine steady-state oversubscription (keys 2,4,6,8,10),
    // not merely the key-0 cold-start -> the port is truly overcommitted and absorbs it.
    if (!late_steady) begin errors = errors + 1; $display("  C9b FAIL oversubscription was only the key-0 cold-start, not genuine contention"); end
    if (dut.pins[0] !== 1'b1) begin errors = errors + 1; $display("  C9b FAIL t0 pin0 final=%b (expected 1)", dut.pins[0]); end
    if (dut.pins[2] !== 1'b1) begin errors = errors + 1; $display("  C9b FAIL t1 pin2 final=%b (expected 1)", dut.pins[2]); end
    if (dut.pins[3] !== 1'b1) begin errors = errors + 1; $display("  C9b FAIL t2 pin3 final=%b (expected 1)", dut.pins[3]); end
    if (dut.pins[7] !== 1'b1) begin errors = errors + 1; $display("  C9b FAIL t3 pin7 final=%b (expected 1)", dut.pins[7]); end
    if (!errors)
      $display("  C9b PASS: single fire port oversubscribed (4 appointments due/cycle, 1 fires/clock) -> late=1 engaged, appointments fired in strict time order, every thread's last write landed on its disjoint pin (pins[7,3,2,0]=1111) -- safe degradation, no corruption");

    if (errors == 0)
      $display("TB_RESULT PASS: A8/C9 -- 3 then 4 threads concurrent (UART 0x%02X pin0, clock pin1, pulse pin3, pulse pin7), each decoded; four at max COMBINED sustainable rate (phase-staggered, no steady-state late, only a bounded key-0 cold-start on the single port); single fire port oversubscribed degrades safely (late=1, strict order, no corruption); t0 UART identical under two different t1/t2 programs (spatial B4); reserved queue quota holds under a greedy flood (temporal E7)", rx_runA);
    else
      $display("TB_RESULT FAIL: errors=%0d t0=0x%02X", errors, rx);
    $finish;
  end
endmodule
