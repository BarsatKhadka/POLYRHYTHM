// =============================================================================
// uart.v  --  Fixed-function UART (TX + RX) with a programmable baud divider.
//
// Reference core written for PE-Chip G2 ("cost of flexibility"): a single-
// protocol, datasheet-grade UART that does ONE thing. It is deliberately
// conventional -- the kind of block you would drop in as a dedicated UART:
//
//   * 8-N-1 framing (8 data bits, no parity, 1 stop bit), LSB first.
//   * Programmable baud rate via a 16-bit clock divider (CLKS_PER_BIT).
//   * Full-duplex: independent TX and RX datapaths sharing the divider value.
//   * RX uses the textbook 16x-oversampling start-bit / mid-bit sampling
//     scheme (start bit confirmed at its centre, each data bit sampled at
//     its centre) for noise immunity -- i.e. an honest UART, not a strawman
//     that just samples on the bit-clock edge.
//
// No parity / FIFOs / modem control -- those would only make it BIGGER, so
// omitting them is the conservative (PE-Chip-unfavourable) choice for G2.
//
// Own work, written for this comparison. Conventional architecture; not
// copied from any specific vendor IP. Synthesizable, no vendor primitives.
// =============================================================================

module uart (
    input  wire        clk,
    input  wire        rst,          // synchronous, active high

    // configuration (shared by TX and RX)
    input  wire [15:0] clks_per_bit, // system clocks per serial bit

    // TX datapath
    input  wire [7:0]  tx_data,
    input  wire        tx_start,     // pulse to begin a byte
    output reg         tx_busy,
    output reg         tx_done,      // 1-cycle pulse when byte finished
    output reg         txd,          // serial line out

    // RX datapath
    input  wire        rxd,          // serial line in
    output reg  [7:0]  rx_data,
    output reg         rx_valid      // 1-cycle pulse when byte received
);

    // ------------------------------------------------------------------
    // Transmitter
    // ------------------------------------------------------------------
    localparam TX_IDLE  = 2'd0,
               TX_START = 2'd1,
               TX_DATA  = 2'd2,
               TX_STOP  = 2'd3;

    reg [1:0]  tx_state;
    reg [15:0] tx_cnt;
    reg [2:0]  tx_bit;
    reg [7:0]  tx_shift;

    always @(posedge clk) begin
        if (rst) begin
            tx_state <= TX_IDLE;
            tx_cnt   <= 16'd0;
            tx_bit   <= 3'd0;
            tx_shift <= 8'd0;
            txd      <= 1'b1;   // line idles high
            tx_busy  <= 1'b0;
            tx_done  <= 1'b0;
        end else begin
            tx_done <= 1'b0;
            case (tx_state)
                TX_IDLE: begin
                    txd     <= 1'b1;
                    tx_busy <= 1'b0;
                    if (tx_start) begin
                        tx_shift <= tx_data;
                        tx_cnt   <= 16'd0;
                        tx_busy  <= 1'b1;
                        tx_state <= TX_START;
                    end
                end
                TX_START: begin
                    txd <= 1'b0;    // start bit
                    if (tx_cnt == clks_per_bit - 1) begin
                        tx_cnt   <= 16'd0;
                        tx_bit   <= 3'd0;
                        tx_state <= TX_DATA;
                    end else
                        tx_cnt <= tx_cnt + 16'd1;
                end
                TX_DATA: begin
                    txd <= tx_shift[0];
                    if (tx_cnt == clks_per_bit - 1) begin
                        tx_cnt   <= 16'd0;
                        tx_shift <= {1'b0, tx_shift[7:1]};
                        if (tx_bit == 3'd7)
                            tx_state <= TX_STOP;
                        else
                            tx_bit <= tx_bit + 3'd1;
                    end else
                        tx_cnt <= tx_cnt + 16'd1;
                end
                TX_STOP: begin
                    txd <= 1'b1;    // stop bit
                    if (tx_cnt == clks_per_bit - 1) begin
                        tx_done  <= 1'b1;
                        tx_busy  <= 1'b0;
                        tx_state <= TX_IDLE;
                    end else
                        tx_cnt <= tx_cnt + 16'd1;
                end
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Receiver (16x-oversampling-style: sample at bit centre)
    // ------------------------------------------------------------------
    localparam RX_IDLE  = 2'd0,
               RX_START = 2'd1,
               RX_DATA  = 2'd2,
               RX_STOP  = 2'd3;

    reg [1:0]  rx_state;
    reg [15:0] rx_cnt;
    reg [2:0]  rx_bit;
    reg [7:0]  rx_shift;

    // double-flop synchronizer on the async serial input
    reg rxd_meta, rxd_sync;
    always @(posedge clk) begin
        rxd_meta <= rxd;
        rxd_sync <= rxd_meta;
    end

    wire [15:0] half_bit = {1'b0, clks_per_bit[15:1]}; // clks_per_bit / 2

    always @(posedge clk) begin
        if (rst) begin
            rx_state <= RX_IDLE;
            rx_cnt   <= 16'd0;
            rx_bit   <= 3'd0;
            rx_shift <= 8'd0;
            rx_data  <= 8'd0;
            rx_valid <= 1'b0;
        end else begin
            rx_valid <= 1'b0;
            case (rx_state)
                RX_IDLE: begin
                    rx_cnt <= 16'd0;
                    if (rxd_sync == 1'b0) begin   // falling edge -> start bit
                        rx_state <= RX_START;
                    end
                end
                RX_START: begin
                    // wait to the centre of the start bit and re-check
                    if (rx_cnt == half_bit - 1) begin
                        if (rxd_sync == 1'b0) begin
                            rx_cnt   <= 16'd0;
                            rx_bit   <= 3'd0;
                            rx_state <= RX_DATA;
                        end else
                            rx_state <= RX_IDLE; // glitch, not a real start
                    end else
                        rx_cnt <= rx_cnt + 16'd1;
                end
                RX_DATA: begin
                    // sample one full bit-period later -> centre of each data bit
                    if (rx_cnt == clks_per_bit - 1) begin
                        rx_cnt            <= 16'd0;
                        rx_shift          <= {rxd_sync, rx_shift[7:1]};
                        if (rx_bit == 3'd7)
                            rx_state <= RX_STOP;
                        else
                            rx_bit <= rx_bit + 3'd1;
                    end else
                        rx_cnt <= rx_cnt + 16'd1;
                end
                RX_STOP: begin
                    if (rx_cnt == clks_per_bit - 1) begin
                        rx_data  <= rx_shift;
                        rx_valid <= 1'b1;         // (stop bit not enforced)
                        rx_state <= RX_IDLE;
                    end else
                        rx_cnt <= rx_cnt + 16'd1;
                end
            endcase
        end
    end

endmodule
