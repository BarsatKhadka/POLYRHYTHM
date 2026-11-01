// =============================================================================
// i2c_master.v  --  Fixed-function I2C master (single-byte transactions).
//
// Reference core for PE-Chip G2 ("cost of flexibility"): a single-protocol I2C
// master, conventional and datasheet-grade. Does ONE thing.
//
//   * Generates START / repeated-START / STOP conditions.
//   * 7-bit addressing, one data byte per command (read or write), with the
//     R/W bit, master ACK/NACK on reads and ACK capture on writes.
//   * Programmable SCL rate via a quarter-period divider, so SDA transitions
//     are placed in the middle of the SCL-low phase (the correct, glitch-free
//     I2C timing) rather than naively toggled.
//   * Open-drain modelling: SCL/SDA are driven as value + output-enable pairs
//     (scl_oe / sda_oe); '1' means release the line (external pull-up), the
//     real electrical contract of an I2C bus.
//   * Clock stretching: SCL-high phase waits until the sampled SCL actually
//     goes high (slave may hold it low), the standard I2C master behaviour.
//
// Multi-master arbitration and >1-byte bursts omitted (they only add area).
//
// Own work, written for this comparison. Conventional architecture; not copied
// from any specific vendor IP. Synthesizable, no vendor primitives.
// =============================================================================

module i2c_master (
    input  wire        clk,
    input  wire        rst,          // synchronous, active high

    // configuration
    input  wire [15:0] clk_div,      // sys clocks per SCL quarter-period

    // command interface
    input  wire        start,        // pulse to launch a transaction
    input  wire [6:0]  addr,         // 7-bit slave address
    input  wire        rw,           // 0 = write, 1 = read
    input  wire [7:0]  wr_data,      // byte to write (rw=0)
    input  wire        ack_out,      // master ACK(0)/NACK(1) to send on read
    output reg  [7:0]  rd_data,      // byte read (rw=1)
    output reg         ack_in,       // slave ACK(0)/NACK(1) captured on write/addr
    output reg         busy,
    output reg         done,         // 1-cycle pulse at end

    // open-drain I2C bus (value + output-enable)
    output reg         scl_o,        // 0 = pull low
    output reg         scl_oe,       // 1 = drive scl_o, 0 = release (float high)
    input  wire        scl_i,        // sampled SCL (for clock stretching)
    output reg         sda_o,
    output reg         sda_oe,
    input  wire        sda_i         // sampled SDA
);

    // Phase machine: every bit is 4 quarter-phases (q = 0,1,2,3).
    //   q0: SCL low,  set SDA
    //   q1: SCL high rising edge (release SCL), honour stretch
    //   q2: SCL high, data valid / sample
    //   q3: SCL falling edge back to low
    localparam
        S_IDLE   = 4'd0,
        S_START  = 4'd1,   // generate START
        S_ADDR   = 4'd2,   // shift out addr + rw
        S_ADDRACK= 4'd3,   // sample ack for address
        S_WR     = 4'd4,   // shift out data byte
        S_WRACK  = 4'd5,   // sample ack for data
        S_RD     = 4'd6,   // shift in data byte
        S_RDACK  = 4'd7,   // drive ack/nack
        S_STOP   = 4'd8;   // generate STOP

    reg [3:0]  state;
    reg [1:0]  q;          // quarter-phase
    reg [15:0] div_cnt;
    reg [2:0]  bit_cnt;
    reg [7:0]  shift;
    reg        rw_lat;

    wire tick = (div_cnt == clk_div);

    // helper: advance the quarter-phase counter each tick
    task step_q;
        begin
            div_cnt <= 16'd0;
            q       <= q + 2'd1;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            state   <= S_IDLE;
            q       <= 2'd0;
            div_cnt <= 16'd0;
            bit_cnt <= 3'd0;
            shift   <= 8'd0;
            rw_lat  <= 1'b0;
            rd_data <= 8'd0;
            ack_in  <= 1'b1;
            busy    <= 1'b0;
            done    <= 1'b0;
            scl_o   <= 1'b0;  scl_oe <= 1'b0;  // released (idle high)
            sda_o   <= 1'b0;  sda_oe <= 1'b0;
        end else begin
            done <= 1'b0;

            case (state)
                // ----------------------------------------------------
                S_IDLE: begin
                    busy   <= 1'b0;
                    scl_oe <= 1'b0;   // bus idle: both released (pulled high)
                    sda_oe <= 1'b0;
                    q      <= 2'd0;
                    div_cnt<= 16'd0;
                    if (start) begin
                        shift   <= {addr, rw};
                        rw_lat  <= rw;
                        bit_cnt <= 3'd7;
                        busy    <= 1'b1;
                        state   <= S_START;
                    end
                end

                // ---- START: SDA falls while SCL high -----------------
                S_START: begin
                    if (tick) begin
                        step_q;
                        case (q)
                            2'd0: begin sda_oe <= 1'b0; scl_oe <= 1'b0; end // both high
                            2'd1: begin sda_oe <= 1'b1; sda_o <= 1'b0; end  // SDA low (START)
                            2'd2: ;
                            2'd3: begin scl_oe <= 1'b1; scl_o <= 1'b0;      // SCL low
                                        state <= S_ADDR; end
                        endcase
                    end else div_cnt <= div_cnt + 16'd1;
                end

                // ---- transmit one address bit per 4 phases -----------
                S_ADDR:    tx_bit(S_ADDRACK);
                S_WR:      tx_bit(S_WRACK);

                // ---- sample slave ACK --------------------------------
                S_ADDRACK: rx_ack(rw_lat ? S_RD : S_WR_ENTRY);
                S_WRACK:   rx_ack(S_STOP);

                // ---- receive one data byte ---------------------------
                S_RD:      rx_bit();

                // ---- master drives ACK/NACK --------------------------
                S_RDACK: begin
                    if (tick) begin
                        step_q;
                        case (q)
                            2'd0: begin scl_oe<=1'b1; scl_o<=1'b0;
                                        sda_oe<=1'b1; sda_o<=ack_out; end
                            2'd1: begin scl_oe<=1'b0; end            // release SCL
                            2'd2: if (!scl_i) q <= q;                // stretch
                            2'd3: begin scl_oe<=1'b1; scl_o<=1'b0;
                                        state <= S_STOP; end
                        endcase
                    end else div_cnt <= div_cnt + 16'd1;
                end

                // ---- STOP: SDA rises while SCL high -------------------
                S_STOP: begin
                    if (tick) begin
                        step_q;
                        case (q)
                            2'd0: begin scl_oe<=1'b1; scl_o<=1'b0;
                                        sda_oe<=1'b1; sda_o<=1'b0; end // SDA low
                            2'd1: begin scl_oe<=1'b0; end             // SCL high
                            2'd2: if (!scl_i) q <= q;                 // stretch
                            2'd3: begin sda_oe<=1'b0;                 // SDA high = STOP
                                        done <= 1'b1;
                                        busy <= 1'b0;
                                        state<= S_IDLE; end
                        endcase
                    end else div_cnt <= div_cnt + 16'd1;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // extra encoding for the write-after-addr entry (keeps state width at 4)
    localparam S_WR_ENTRY = S_WR;

    // ------------------------------------------------------------------
    // Shared bit-transmit task: drive shift[7] for a full SCL period,
    // honour clock stretching, advance to NEXT state after 8 bits.
    // ------------------------------------------------------------------
    task tx_bit(input [3:0] next_state);
        begin
            if (tick) begin
                step_q;
                case (q)
                    2'd0: begin scl_oe<=1'b1; scl_o<=1'b0;        // SCL low
                                sda_oe<=1'b1; sda_o<=shift[7]; end // set data
                    2'd1: begin scl_oe<=1'b0; end                 // release SCL (rise)
                    2'd2: if (!scl_i) q <= q;                     // clock stretch
                    2'd3: begin scl_oe<=1'b1; scl_o<=1'b0;        // SCL low again
                                shift   <= {shift[6:0], 1'b0};
                                if (bit_cnt == 3'd0) begin
                                    state <= next_state;
                                end else
                                    bit_cnt <= bit_cnt - 3'd1;
                           end
                endcase
            end else div_cnt <= div_cnt + 16'd1;
        end
    endtask

    // ------------------------------------------------------------------
    // Receive one bit per SCL period into shift; after 8 -> S_RDACK.
    // ------------------------------------------------------------------
    task rx_bit;
        begin
            if (tick) begin
                step_q;
                case (q)
                    2'd0: begin scl_oe<=1'b1; scl_o<=1'b0;
                                sda_oe<=1'b0; end                 // release SDA (slave drives)
                    2'd1: begin scl_oe<=1'b0; end                 // release SCL
                    2'd2: begin
                              if (!scl_i) q <= q;                 // stretch
                              else shift <= {shift[6:0], sda_i};  // sample
                          end
                    2'd3: begin scl_oe<=1'b1; scl_o<=1'b0;
                                if (bit_cnt == 3'd0) begin
                                    rd_data <= {shift[6:0], sda_i};
                                    state   <= S_RDACK;
                                end else
                                    bit_cnt <= bit_cnt - 3'd1;
                           end
                endcase
            end else div_cnt <= div_cnt + 16'd1;
        end
    endtask

    // ------------------------------------------------------------------
    // Sample the ACK bit the slave returns, then go to next_state.
    // On a write path we also reload the shift reg with wr_data.
    // ------------------------------------------------------------------
    task rx_ack(input [3:0] next_state);
        begin
            if (tick) begin
                step_q;
                case (q)
                    2'd0: begin scl_oe<=1'b1; scl_o<=1'b0;
                                sda_oe<=1'b0; end                 // release SDA for ack
                    2'd1: begin scl_oe<=1'b0; end
                    2'd2: begin
                              if (!scl_i) q <= q;                 // stretch
                              else ack_in <= sda_i;               // 0 = ACK
                          end
                    2'd3: begin scl_oe<=1'b1; scl_o<=1'b0;
                                // prime for the next phase
                                shift   <= wr_data;
                                bit_cnt <= 3'd7;
                                state   <= next_state;
                           end
                endcase
            end else div_cnt <= div_cnt + 16'd1;
        end
    endtask

endmodule
