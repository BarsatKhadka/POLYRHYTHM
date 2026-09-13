module counter (
    clear,
    clock,
    count
);

    input clear;
    input clock;
    output [7:0] count;

    wire vdd;
    wire [7:0] _6;
    wire [7:0] _9;
    wire [7:0] _10;
    wire [7:0] _3;
    reg [7:0] _8;
    assign vdd = 1'b1;
    assign _6 = 8'b00000000;
    assign _9 = 8'b00000001;
    assign _10 = _8 + _9;
    assign _3 = _10;
    always @(posedge clock) begin
        if (clear)
            _8 <= _6;
        else
            _8 <= _3;
    end
    assign count = _8;

endmodule
