// tb_netlist.v -- E15 netlist-arm testbench.
//
// Drives the yosys gate-level netlist of the sequencer (netlist.v) with the
// SAME PC-feedback / instruction-ROM wiring the OCaml Cyclesim harness
// (test/fuzz, test/execsim) uses, and dumps the emitted appointment stream so
// run_netlist.sh can diff it against the emulator golden (exp_<k>.txt).
//
//   vvp a.out +rom=rom_K.hex +len=N +out=act_K.txt
//
// Deterministic arm only: q_ready=q_empty=1, pin_in=rx_data=0, no reactive
// verbs -- so the appointment stream is input-independent and the differential
// is exact.
`timescale 1ns/1ps
module tb;
  reg         clock = 0;
  reg         clear = 0;
  reg         q_ready = 1;
  reg         q_empty = 1;
  reg  [15:0] pin_in = 0;
  reg  [15:0] rx_data = 0;

  wire [31:0] instr;
  wire [8:0]  pc;
  wire        q_write;
  wire [15:0] q_delta;
  wire [3:0]  q_pin;
  wire [1:0]  q_value;

  reg  [31:0] rom [0:511];
  integer     romlen;
  integer     fd;
  integer     cyc;
  reg [1023:0] romfile;
  reg [1023:0] outfile;

  // combinational instruction fetch: instr = rom[pc]
  assign instr = rom[pc];

  sequencer dut (
    .rx_data (rx_data),
    .q_ready (q_ready),
    .pin_in  (pin_in),
    .q_empty (q_empty),
    .instr   (instr),
    .clear   (clear),
    .clock   (clock),
    .pc      (pc),
    .q_write (q_write),
    .q_delta (q_delta),
    .q_pin   (q_pin),
    .q_value (q_value)
    // remaining outputs (now, q_chain, q_is_setm, ...) left unconnected
  );

  always #5 clock = ~clock;

  initial begin
    if (!$value$plusargs("rom=%s", romfile)) begin
      $display("tb_netlist: +rom=<file> required"); $finish;
    end
    if (!$value$plusargs("out=%s", outfile)) begin
      $display("tb_netlist: +out=<file> required"); $finish;
    end
    if (!$value$plusargs("len=%d", romlen)) romlen = 512;

    $readmemh(romfile, rom);
    fd = $fopen(outfile, "w");

    // synchronous clear: hold clear=1 across one posedge -> all regs (pc) = 0
    clear = 1;
    @(posedge clock); #1;
    clear = 0;

    // PC-feedback loop: each cycle, the instr at the current pc is presented
    // (combinationally); q_* are the appointment this instruction emits (valid
    // during the cycle, before the edge); the posedge advances pc.
    cyc = 0;
    forever begin
      @(negedge clock);                 // mid-cycle: pc, instr, q_* all settled
      if (pc >= romlen) begin           // ran off the end -> terminate
        $fclose(fd);
        $finish;
      end
      if (cyc >= 4000) begin            // step cap -> mark non-terminating
        $fwrite(fd, "OVERFLOW\n");
        $fclose(fd);
        $finish;
      end
      if (q_write === 1'b1)
        $fwrite(fd, "%0d %0d %0d\n", q_delta, q_pin, q_value);
      cyc = cyc + 1;
      @(posedge clock);                 // advance pc
    end
  end
endmodule
