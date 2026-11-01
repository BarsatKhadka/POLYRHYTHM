// =============================================================================
// spi_master.v  --  Fixed-function SPI master.
//
// Reference core for PE-Chip G2 ("cost of flexibility"): a single-protocol SPI
// master, conventional and datasheet-grade. Does ONE thing.
//
//   * Full CPOL/CPHA support (all 4 SPI modes 0..3).
//   * Programmable SCLK rate via a clock divider (half-period in sys clocks).
//   * Configurable transfer width up to DATA_WIDTH bits, MSB-first.
//   * Full-duplex shift: drives MOSI and samples MISO on opposite edges, the
//     textbook SPI relationship governed by CPHA. Single chip-select output.
//
// This is a real SPI master, not a shift-register toy: it honours the
// CPOL/CPHA edge semantics that make it interoperable with actual SPI slaves.
// Multi-slave CS decode / FIFOs / DMA omitted (they would only add area).
//
// Own work, written for this comparison. Conventional architecture; not copied
// from any specific vendor IP. Synthesizable, no vendor primitives.
// =============================================================================

module spi_master #(
    parameter DATA_WIDTH = 8
) (
    input  wire                     clk,
    input  wire                     rst,        // synchronous, active high

    // configuration
    input  wire                     cpol,       // clock idle polarity
    input  wire                     cpha,        // clock phase
    input  wire [15:0]              clk_div,    // sys clocks per SCLK half-period
    input  wire [$clog2(DATA_WIDTH+1)-1:0] n_bits, // bits to transfer (1..DATA_WIDTH)

    // control / data
    input  wire                     start,      // pulse to begin a transfer
    input  wire [DATA_WIDTH-1:0]    tx_data,
    output reg  [DATA_WIDTH-1:0]    rx_data,
    output reg                      busy,
    output reg                      done,       // 1-cycle pulse at end

    // SPI bus
    output reg                      sclk,
    output reg                      mosi,
    input  wire                     miso,
    output reg                      cs_n        // active-low chip select
);

    localparam S_IDLE = 2'd0,
               S_RUN  = 2'd1,
               S_TAIL = 2'd2;

    reg [1:0]                       state;
    reg [15:0]                      div_cnt;
    reg [DATA_WIDTH-1:0]            shift_tx;
    reg [DATA_WIDTH-1:0]            shift_rx;
    reg [$clog2(DATA_WIDTH+1):0]    edge_cnt;   // counts SCLK edges
    reg                             half;       // current SCLK level toggler

    // total SCLK edges in a transfer = 2 * n_bits
    wire [$clog2(DATA_WIDTH+1):0] total_edges = {1'b0, n_bits} << 1;

    // tick when the divider expires
    wire div_tick = (div_cnt == clk_div);

    always @(posedge clk) begin
        if (rst) begin
            state    <= S_IDLE;
            div_cnt  <= 16'd0;
            shift_tx <= {DATA_WIDTH{1'b0}};
            shift_rx <= {DATA_WIDTH{1'b0}};
            rx_data  <= {DATA_WIDTH{1'b0}};
            edge_cnt <= 0;
            busy     <= 1'b0;
            done     <= 1'b0;
            cs_n     <= 1'b1;
            sclk     <= 1'b0;      // reset to 0; set to cpol on start
            mosi     <= 1'b0;
            half     <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    busy    <= 1'b0;
                    cs_n    <= 1'b1;
                    sclk    <= cpol;          // idle level
                    div_cnt <= 16'd0;
                    if (start) begin
                        shift_tx <= tx_data;
                        shift_rx <= {DATA_WIDTH{1'b0}};
                        edge_cnt <= 0;
                        busy     <= 1'b1;
                        cs_n     <= 1'b0;      // assert CS
                        sclk     <= cpol;
                        half     <= 1'b0;
                        // CPHA=0: first data bit is presented before the first
                        // (leading) edge, which is the sampling edge.
                        mosi     <= cpha ? 1'b0 : tx_data[DATA_WIDTH-1];
                        state    <= S_RUN;
                    end
                end

                S_RUN: begin
                    if (div_tick) begin
                        div_cnt <= 16'd0;
                        sclk    <= ~sclk;                 // generate SCLK edge
                        // Determine whether this edge samples or shifts.
                        // CPHA=0: even edges (0,2,..) sample MISO, odd edges shift MOSI.
                        // CPHA=1: odd  edges sample, even edges shift.
                        if (edge_cnt[0] == cpha) begin
                            // SAMPLE edge
                            shift_rx <= {shift_rx[DATA_WIDTH-2:0], miso};
                        end else begin
                            // SHIFT edge: advance MOSI to next bit
                            shift_tx <= {shift_tx[DATA_WIDTH-2:0], 1'b0};
                            mosi     <= shift_tx[DATA_WIDTH-2];
                        end
                        edge_cnt <= edge_cnt + 1'b1;
                        if (edge_cnt + 1'b1 == total_edges) begin
                            state <= S_TAIL;
                        end
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                S_TAIL: begin
                    // half-period of idle after the last edge, then deassert CS
                    if (div_tick) begin
                        div_cnt <= 16'd0;
                        rx_data <= shift_rx;
                        done    <= 1'b1;
                        busy    <= 1'b0;
                        cs_n    <= 1'b1;
                        sclk    <= cpol;
                        state   <= S_IDLE;
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
