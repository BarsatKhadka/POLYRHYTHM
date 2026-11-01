// pe_top.v -- integrated core: Hardcaml sequencer + PIFO + time base + pin driver.
// Used for (a) a combined synthesis/GDS area+timing number and (b) end-to-end
// functional simulation.
//
//   SET/SHIFT -> q_write with (q_delta, q_pin, q_value); the sequencer's schedule
//   time `now` IS the appointment's absolute fire-time, enqueued as the PIFO rank.
//   PRIMING: the free-running time base starts when the first appointment becomes
//   selectable (head_valid), which aligns t=0 with the earliest fire-time and
//   absorbs the one-cycle PIFO insert latency. The time base fires the earliest
//   appointment when tb == head_key.

module pe_top (
    input         clock,
    input         clear,
    input  [31:0] instr,
    output [8:0]  pc,
    output reg [15:0] pins
);
    wire        q_write, q_chain, stalled;
    wire [15:0] q_delta, seq_now;
    wire [3:0]  q_pin;
    wire [1:0]  q_value;
    wire [31:0] shifter;

    sequencer u_seq (
        .clock(clock), .clear(clear), .instr(instr),
        .pin_in(16'b0), .q_ready(1'b1), .q_empty(1'b1),
        .pc(pc), .now(seq_now), .q_write(q_write), .q_delta(q_delta),
        .q_pin(q_pin), .q_value(q_value), .q_chain(q_chain),
        .stalled(stalled), .shifter(shifter)
    );

    wire [15:0] ins_key = seq_now;         // fire-time = schedule time at emit

    wire        head_valid, any_valid, free_found;
    wire [15:0] head_key;
    wire [3:0]  head_pin;
    wire [1:0]  head_val;

    reg         started;
    reg [15:0]  tb;
    wire        fire = started & head_valid & (tb == head_key);

    pifo u_q (
        .clock(clock), .clear(clear),
        .insert(q_write), .ins_key(ins_key), .ins_pin(q_pin), .ins_val(q_value),
        .pop(fire),
        .head_valid(head_valid), .head_key(head_key), .head_pin(head_pin),
        .head_val(head_val), .any_valid(any_valid), .free_found(free_found)
    );

    always @(posedge clock) begin
        if (clear) begin
            started <= 1'b0; tb <= 16'b0; pins <= 16'b0;
        end else begin
            if (!started && head_valid) begin started <= 1'b1; tb <= 16'b0; end
            else if (started)              tb <= tb + 16'b1;
            if (fire) pins[head_pin] <= head_val[0];
        end
    end
endmodule
