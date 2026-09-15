module uart_tx (
    data,
    send,
    clear,
    clock,
    tx,
    busy
);

    input [7:0] data;
    input send;
    input clear;
    input clock;
    output tx;
    output busy;

    wire [1:0] _15;
    wire _16;
    wire _17;
    wire [7:0] _24;
    wire [7:0] _34;
    wire [6:0] _31;
    wire [7:0] _32;
    wire _29;
    wire [7:0] _33;
    wire _27;
    wire [7:0] _35;
    wire [7:0] _36;
    wire [7:0] _3;
    reg [7:0] _25;
    wire _74;
    wire gnd;
    wire [1:0] _70;
    wire [1:0] _71;
    wire [1:0] _68;
    wire [1:0] _65;
    wire [2:0] _43;
    wire [2:0] _49;
    wire [2:0] _45;
    wire [2:0] _46;
    wire [2:0] _47;
    wire _42;
    wire [2:0] _48;
    wire _41;
    wire [2:0] _50;
    wire [2:0] _51;
    wire [2:0] _5;
    reg [2:0] _39;
    wire _44;
    wire [1:0] _66;
    wire _62;
    wire [1:0] _64;
    wire _60;
    wire [1:0] _67;
    wire _59;
    wire [1:0] _69;
    wire _58;
    wire [1:0] _72;
    wire [8:0] _21;
    wire vdd;
    wire [8:0] _19;
    wire [8:0] _54;
    wire [8:0] _55;
    wire _53;
    wire [8:0] _57;
    wire [8:0] _8;
    reg [8:0] _20;
    wire _22;
    wire [1:0] _73;
    wire [1:0] _9;
    reg [1:0] _14;
    reg _75;
    assign _15 = 2'b00;
    assign _16 = _14 == _15;
    assign _17 = ~ _16;
    assign _24 = 8'b00000000;
    assign _34 = send ? data : _25;
    assign _31 = _25[7:1];
    assign _32 = { gnd,
                   _31 };
    assign _29 = _14 == _68;
    assign _33 = _29 ? _32 : _25;
    assign _27 = _14 == _15;
    assign _35 = _27 ? _34 : _33;
    assign _36 = _22 ? _35 : _25;
    assign _3 = _36;
    always @(posedge clock) begin
        if (clear)
            _25 <= _24;
        else
            _25 <= _3;
    end
    assign _74 = _25[0:0];
    assign gnd = 1'b0;
    assign _70 = 2'b01;
    assign _71 = send ? _70 : _14;
    assign _68 = 2'b10;
    assign _65 = 2'b11;
    assign _43 = 3'b000;
    assign _49 = 3'b111;
    assign _45 = 3'b001;
    assign _46 = _39 - _45;
    assign _47 = _44 ? _39 : _46;
    assign _42 = _14 == _68;
    assign _48 = _42 ? _47 : _39;
    assign _41 = _14 == _70;
    assign _50 = _41 ? _49 : _48;
    assign _51 = _22 ? _50 : _39;
    assign _5 = _51;
    always @(posedge clock) begin
        if (clear)
            _39 <= _43;
        else
            _39 <= _5;
    end
    assign _44 = _39 == _43;
    assign _66 = _44 ? _65 : _14;
    assign _62 = _14 == _65;
    assign _64 = _62 ? _15 : _14;
    assign _60 = _14 == _68;
    assign _67 = _60 ? _66 : _64;
    assign _59 = _14 == _70;
    assign _69 = _59 ? _68 : _67;
    assign _58 = _14 == _15;
    assign _72 = _58 ? _71 : _69;
    assign _21 = 9'b110110001;
    assign vdd = 1'b1;
    assign _19 = 9'b000000000;
    assign _54 = 9'b000000001;
    assign _55 = _20 + _54;
    assign _53 = _20 == _21;
    assign _57 = _53 ? _19 : _55;
    assign _8 = _57;
    always @(posedge clock) begin
        if (clear)
            _20 <= _19;
        else
            _20 <= _8;
    end
    assign _22 = _20 == _21;
    assign _73 = _22 ? _72 : _14;
    assign _9 = _73;
    always @(posedge clock) begin
        if (clear)
            _14 <= _15;
        else
            _14 <= _9;
    end
    always @* begin
        case (_14)
        0:
            _75 <= vdd;
        1:
            _75 <= gnd;
        2:
            _75 <= _74;
        default:
            _75 <= vdd;
        endcase
    end
    assign tx = _75;
    assign busy = _17;

endmodule
