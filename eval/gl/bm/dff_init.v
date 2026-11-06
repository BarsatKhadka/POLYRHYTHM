`timescale 1ns/1ps
module sg13cmos5l_dfrbpq_1 (Q, D, RESET_B, CLK);
  output reg Q; input D, RESET_B, CLK;
  initial Q = 1'b0;
  always @(posedge CLK or negedge RESET_B) if (!RESET_B) Q <= 1'b0; else Q <= D;
endmodule
module sg13cmos5l_dfrbp_1 (Q, Q_N, D, RESET_B, CLK);
  output reg Q; output Q_N; input D, RESET_B, CLK;
  initial Q = 1'b0; assign Q_N = ~Q;
  always @(posedge CLK or negedge RESET_B) if (!RESET_B) Q <= 1'b0; else Q <= D;
endmodule
