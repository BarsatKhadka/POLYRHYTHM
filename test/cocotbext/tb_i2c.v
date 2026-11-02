`default_nettype none
`timescale 1ns / 1ps

/* E11 cocotbext I2C harness wrapper.
 *
 * Models the two-wire OPEN-DRAIN I2C bus on the chip's bidirectional pins
 * uio[0] (SCL) and uio[1] (SDA) so that a THIRD-PARTY device model
 * (cocotbext-i2c's I2cMemory, by Alex Forencich) can sit on the bus as an
 * independent target and decode the transaction the chip drives as controller.
 *
 * Open-drain discipline (architecture.md / docs/i2c-test.md): a node either
 * pulls the line LOW or RELEASES it (HiZ); the pull-up then returns the bus to
 * HIGH only when every node has released. The chip expresses this with its uio
 * output-enable: uio_oe[i]=1 & uio_out[i]=0 => drive low; uio_oe[i]=0 => release.
 * The chip NEVER drives these lines high (the I2C firmware only uses SET Low /
 * SET HiZ). The external device drives model_*_o LOW to pull, HIGH to release.
 * The resolved bus is the wired-AND of the two nodes, and is fed back into the
 * chip's input pins (uio_in) so WAITPIN/BRPIN and the A3 sampler see the real
 * bus -- closing the controller<->target loop.
 *
 * The DUT (tt_um_barsat_pe_chip) is INSTANTIATED UNMODIFIED; every net added
 * here is a passive bus model, not logic inside the device. scl_bus/sda_bus and
 * model_scl_o/model_sda_o are scalar nets so Icarus can place the device
 * model's edge callbacks on them.
 */
module tb_i2c ();
  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;        // host SPI loader port + run (driven by the test)
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // ---- external I2C device's open-drain drivers (1 = release, 0 = pull low) ----
  // cocotbext-i2c's I2cDevice drives these via its sda_o/scl_o handles.
  reg model_scl_o;
  reg model_sda_o;
  initial begin model_scl_o = 1'b1; model_sda_o = 1'b1; end

  // ---- the chip's contribution: drive LOW iff it owns the pin and sends 0 ----
  wire chip_scl_low = uio_oe[0] & (uio_out[0] == 1'b0);   // SCL = uio[0]
  wire chip_sda_low = uio_oe[1] & (uio_out[1] == 1'b0);   // SDA = uio[1]

  // ---- wired-AND resolved bus (pull-up high when all nodes release) ----
  wire scl_bus = (chip_scl_low | (model_scl_o == 1'b0)) ? 1'b0 : 1'b1;
  wire sda_bus = (chip_sda_low | (model_sda_o == 1'b0)) ? 1'b0 : 1'b1;

  // ---- feed the resolved bus back to the chip's input pins ----
  //   pin_s2[8] = uio_in[0] = SCL,  pin_s2[9] = uio_in[1] = SDA
  wire [7:0] uio_in = {6'b0, sda_bus, scl_bus};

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
endmodule
