`default_nettype none
`timescale 1ns / 1ps

/* E11 cocotbext SPI harness wrapper.
 *
 * Mirrors tb.v (the UART wrapper) for SPI: the chip is the SPI CONTROLLER
 * (role_matrix.md) and emits a framed mode-0 transfer on three output pins,
 * which a THIRD-PARTY decoder -- cocotbext-spi's SpiSlaveBase (Spencer Chang) --
 * reads back as an independent oracle. The DUT (tt_um_barsat_pe_chip) is
 * instantiated UNMODIFIED; the nets below are passive scalar taps of its output
 * pins (Icarus cannot place edge callbacks on a vector bit-select, which the
 * decoder's Edge()/RisingEdge() framing needs).
 *
 *   cs   = uo_out[0]   (chip select, active low)
 *   sclk = uo_out[1]   (clock, CPOL=0 idle low)
 *   mosi = uo_out[2]   (master-out data, MSB first)
 *   miso = a dummy reg the slave model drives; NOT connected to the chip (a
 *          one-byte write transfer exercises MOSI only, so MISO is unused).
 *
 * Signal names (sclk/mosi/miso/cs) match cocotbext-spi's SpiBus defaults so it
 * attaches with SpiBus(dut).
 */
module tb_spi ();
  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;        // host SPI loader port + run (driven by the test)
  reg [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  tt_um_barsat_pe_chip user_project (
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

  // Scalar taps the third-party SPI decoder attaches to (passive).
  wire cs   = uo_out[0];
  wire sclk = uo_out[1];
  wire mosi = uo_out[2];
  reg  miso;                       // driven by the slave model; chip does not read it
  initial miso = 1'b1;
endmodule
