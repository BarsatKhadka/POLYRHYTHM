// Matched per-thread-timer baseline scheduler (the "obvious alternative" to the
// shared appointment PIFO): N independent timer/compare/output units sharing one
// free-running time base. Each context arms ONE pending future event (fire_time,
// pin, value); when the time base reaches it, the unit drives the pin and disarms.
// This is the PIO-/ARTIQ-timer-lane style: no shared queue, no cross-pin reorder,
// one in-flight event per context. Functionally fair to pe_soc_mt's scheduling job
// (emit a timed pin change per owned context), minus the shared-queue capability.
`default_nettype none
module timer_bank #(parameter N = 4) (
    input  wire        clk,
    input  wire        reset,
    input  wire [31:0] tb,            // shared free-running time base ("now")
    // per-context arm port: arm context `arm_ctx` with (arm_time, arm_pin, arm_val)
    input  wire        arm_we,
    input  wire [1:0]  arm_ctx,
    input  wire [31:0] arm_time,
    input  wire [3:0]  arm_pin,
    input  wire        arm_val,
    output reg  [15:0] pins,          // driven pin state (one bit per pin)
    output reg         any_late       // sticky: an armed event's time already passed at arm
);
  reg [31:0] t_time [0:N-1];
  reg [3:0]  t_pin  [0:N-1];
  reg        t_val  [0:N-1];
  reg        t_armed[0:N-1];
  integer i;
  always @(posedge clk) begin
    if (reset) begin
      pins <= 16'b0; any_late <= 1'b0;
      for (i=0;i<N;i=i+1) begin t_armed[i]<=1'b0; t_time[i]<=32'b0; t_pin[i]<=4'b0; t_val[i]<=1'b0; end
    end else begin
      // arm a context's single pending event
      if (arm_we) begin
        t_time[arm_ctx]  <= arm_time;
        t_pin [arm_ctx]  <= arm_pin;
        t_val [arm_ctx]  <= arm_val;
        t_armed[arm_ctx] <= 1'b1;
        if (arm_time <= tb) any_late <= 1'b1;   // deadline already past == underflow
      end
      // each unit independently fires when due (wrap-safe serial-number compare)
      for (i=0;i<N;i=i+1) begin
        if (t_armed[i] & ~((tb - t_time[i]) >> 31)) begin   // tb >= t_time[i]
          pins[t_pin[i]] <= t_val[i];
          t_armed[i] <= 1'b0;
        end
      end
    end
  end
endmodule
`default_nettype wire
