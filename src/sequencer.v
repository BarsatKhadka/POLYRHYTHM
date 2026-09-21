module sequencer (
    q_ready,
    clear,
    clock,
    pin_in,
    q_empty,
    instr,
    pc,
    q_write,
    q_delta,
    q_pin,
    q_value,
    q_chain,
    stalled,
    shifter
);

    input q_ready;
    input clear;
    input clock;
    input [15:0] pin_in;
    input q_empty;
    input [31:0] instr;
    output [8:0] pc;
    output q_write;
    output [15:0] q_delta;
    output [3:0] q_pin;
    output [1:0] q_value;
    output q_chain;
    output stalled;
    output [31:0] shifter;

    wire _81;
    wire _76;
    wire _77;
    wire _73;
    wire _69;
    wire _67;
    wire _68;
    wire _70;
    wire _71;
    wire _72;
    wire _74;
    wire _78;
    wire _79;
    wire _2;
    reg _82;
    wire _86;
    wire _87;
    wire _83;
    wire _84;
    wire _85;
    wire _88;
    wire _89;
    wire _4;
    wire [1:0] _104;
    wire [1:0] _105;
    wire [1:0] _106;
    wire [31:0] _26;
    wire [15:0] _95;
    wire [31:0] _97;
    wire [30:0] _90;
    wire [31:0] _91;
    wire [31:0] _92;
    wire [31:0] _93;
    wire [31:0] _94;
    wire [31:0] _98;
    wire [31:0] _6;
    reg [31:0] _28;
    wire _100;
    wire [1:0] _101;
    wire [1:0] _102;
    wire [1:0] _99;
    wire [1:0] _103;
    wire [1:0] _107;
    wire [1:0] _108;
    wire [1:0] _7;
    wire [3:0] _112;
    wire [3:0] _113;
    wire [3:0] _110;
    wire [3:0] _109;
    wire [3:0] _111;
    wire [3:0] _114;
    wire [3:0] _115;
    wire [3:0] _9;
    wire [15:0] _119;
    wire [15:0] _120;
    wire [15:0] _117;
    wire [15:0] _118;
    wire [15:0] _121;
    wire [15:0] _122;
    wire [15:0] _11;
    wire _125;
    wire _126;
    wire _123;
    wire gnd;
    wire _124;
    wire _127;
    wire _128;
    wire _13;
    wire [8:0] _162;
    wire [8:0] _196;
    wire [8:0] _197;
    wire [8:0] _193;
    wire [8:0] _190;
    wire [8:0] _191;
    wire _75;
    wire [8:0] _194;
    wire [8:0] _186;
    wire [8:0] _187;
    wire [8:0] _183;
    wire [8:0] _179;
    wire [8:0] _177;
    wire [7:0] _137;
    wire [7:0] _144;
    wire [7:0] _145;
    wire [7:0] _139;
    wire [7:0] _140;
    wire [7:0] _141;
    wire [7:0] _142;
    wire [7:0] _143;
    wire [7:0] _146;
    wire [7:0] _147;
    wire [7:0] _148;
    wire [7:0] _149;
    wire [7:0] _16;
    reg [7:0] _131;
    wire vdd;
    wire [7:0] _155;
    wire [7:0] _156;
    wire [7:0] _151;
    wire [7:0] _152;
    wire [7:0] _153;
    wire [7:0] _154;
    wire [7:0] _157;
    wire [7:0] _158;
    wire [7:0] _159;
    wire [7:0] _160;
    wire [7:0] _19;
    reg [7:0] _135;
    wire _132;
    wire [7:0] _136;
    wire _138;
    wire [8:0] _180;
    wire [15:0] _96;
    wire [8:0] _173;
    wire [8:0] _172;
    wire _170;
    wire [8:0] _174;
    wire [8:0] _175;
    wire [8:0] _167;
    wire [7:0] _63;
    wire _64;
    wire _61;
    wire _60;
    wire _59;
    wire _58;
    wire _57;
    wire _56;
    wire _55;
    wire _54;
    wire _53;
    wire _52;
    wire _51;
    wire _50;
    wire _49;
    wire _48;
    wire _47;
    wire _46;
    wire [3:0] _45;
    reg _62;
    wire _65;
    wire _66;
    wire [8:0] _168;
    wire [8:0] _165;
    wire [3:0] _42;
    wire _43;
    wire [8:0] _169;
    wire [3:0] _40;
    wire _41;
    wire [8:0] _176;
    wire [3:0] _38;
    wire _39;
    wire [8:0] _181;
    wire [3:0] _36;
    wire _37;
    wire [8:0] _184;
    wire [3:0] _34;
    wire _35;
    wire [8:0] _188;
    wire [3:0] _32;
    wire _33;
    wire [8:0] _195;
    wire [3:0] _29;
    wire _31;
    wire [8:0] _198;
    wire [8:0] _23;
    reg [8:0] _163;
    assign _81 = 1'b0;
    assign _76 = q_ready ? gnd : vdd;
    assign _77 = _75 ? gnd : _76;
    assign _73 = q_ready ? gnd : vdd;
    assign _69 = q_empty ? gnd : vdd;
    assign _67 = _66 ? gnd : vdd;
    assign _68 = _43 ? _67 : gnd;
    assign _70 = _41 ? _69 : _68;
    assign _71 = _39 ? gnd : _70;
    assign _72 = _37 ? gnd : _71;
    assign _74 = _35 ? _73 : _72;
    assign _78 = _33 ? _77 : _74;
    assign _79 = _31 ? gnd : _78;
    assign _2 = _79;
    always @(posedge clock) begin
        if (clear)
            _82 <= _81;
        else
            _82 <= _2;
    end
    assign _86 = q_ready ? _83 : gnd;
    assign _87 = _75 ? gnd : _86;
    assign _83 = _63[3:3];
    assign _84 = q_ready ? _83 : gnd;
    assign _85 = _35 ? _84 : gnd;
    assign _88 = _33 ? _87 : _85;
    assign _89 = _31 ? gnd : _88;
    assign _4 = _89;
    assign _104 = _63[1:0];
    assign _105 = q_ready ? _104 : _99;
    assign _106 = _75 ? _99 : _105;
    assign _26 = 32'b00000000000000000000000000000000;
    assign _95 = 16'b0000000000000000;
    assign _97 = { _95,
                   _96 };
    assign _90 = _28[31:1];
    assign _91 = { gnd,
                   _90 };
    assign _92 = q_ready ? _91 : _28;
    assign _93 = _35 ? _92 : _28;
    assign _94 = _33 ? _28 : _93;
    assign _98 = _31 ? _97 : _94;
    assign _6 = _98;
    always @(posedge clock) begin
        if (clear)
            _28 <= _26;
        else
            _28 <= _6;
    end
    assign _100 = _28[0:0];
    assign _101 = { gnd,
                    _100 };
    assign _102 = q_ready ? _101 : _99;
    assign _99 = 2'b00;
    assign _103 = _35 ? _102 : _99;
    assign _107 = _33 ? _106 : _103;
    assign _108 = _31 ? _99 : _107;
    assign _7 = _108;
    assign _112 = q_ready ? _45 : _109;
    assign _113 = _75 ? _109 : _112;
    assign _110 = q_ready ? _45 : _109;
    assign _109 = 4'b0000;
    assign _111 = _35 ? _110 : _109;
    assign _114 = _33 ? _113 : _111;
    assign _115 = _31 ? _109 : _114;
    assign _9 = _115;
    assign _119 = q_ready ? _96 : _95;
    assign _120 = _75 ? _95 : _119;
    assign _117 = q_ready ? _96 : _95;
    assign _118 = _35 ? _117 : _95;
    assign _121 = _33 ? _120 : _118;
    assign _122 = _31 ? _95 : _121;
    assign _11 = _122;
    assign _125 = q_ready ? vdd : gnd;
    assign _126 = _75 ? gnd : _125;
    assign _123 = q_ready ? vdd : gnd;
    assign gnd = 1'b0;
    assign _124 = _35 ? _123 : gnd;
    assign _127 = _33 ? _126 : _124;
    assign _128 = _31 ? gnd : _127;
    assign _13 = _128;
    assign _162 = 9'b000000000;
    assign _196 = 9'b000000001;
    assign _197 = _163 + _196;
    assign _193 = _163 + _196;
    assign _190 = _163 + _196;
    assign _191 = q_ready ? _190 : _163;
    assign _75 = _63[7:7];
    assign _194 = _75 ? _193 : _191;
    assign _186 = _163 + _196;
    assign _187 = q_ready ? _186 : _163;
    assign _183 = _163 + _196;
    assign _179 = _163 + _196;
    assign _177 = _96[8:0];
    assign _137 = 8'b00000000;
    assign _144 = _96[7:0];
    assign _145 = _132 ? _144 : _131;
    assign _139 = 8'b00000001;
    assign _140 = _131 - _139;
    assign _141 = _132 ? _140 : _131;
    assign _142 = _138 ? _131 : _141;
    assign _143 = _39 ? _142 : _131;
    assign _146 = _37 ? _145 : _143;
    assign _147 = _35 ? _131 : _146;
    assign _148 = _33 ? _131 : _147;
    assign _149 = _31 ? _131 : _148;
    assign _16 = _149;
    always @(posedge clock) begin
        if (clear)
            _131 <= _137;
        else
            _131 <= _16;
    end
    assign vdd = 1'b1;
    assign _155 = _96[7:0];
    assign _156 = _132 ? _135 : _155;
    assign _151 = _135 - _139;
    assign _152 = _132 ? _135 : _151;
    assign _153 = _138 ? _135 : _152;
    assign _154 = _39 ? _153 : _135;
    assign _157 = _37 ? _156 : _154;
    assign _158 = _35 ? _135 : _157;
    assign _159 = _33 ? _135 : _158;
    assign _160 = _31 ? _135 : _159;
    assign _19 = _160;
    always @(posedge clock) begin
        if (clear)
            _135 <= _137;
        else
            _135 <= _19;
    end
    assign _132 = _63[2:2];
    assign _136 = _132 ? _131 : _135;
    assign _138 = _136 == _137;
    assign _180 = _138 ? _179 : _177;
    assign _96 = instr[15:0];
    assign _173 = _96[8:0];
    assign _172 = _163 + _196;
    assign _170 = _62 == _64;
    assign _174 = _170 ? _173 : _172;
    assign _175 = q_empty ? _174 : _163;
    assign _167 = _163 + _196;
    assign _63 = instr[23:16];
    assign _64 = _63[0:0];
    assign _61 = pin_in[15:15];
    assign _60 = pin_in[14:14];
    assign _59 = pin_in[13:13];
    assign _58 = pin_in[12:12];
    assign _57 = pin_in[11:11];
    assign _56 = pin_in[10:10];
    assign _55 = pin_in[9:9];
    assign _54 = pin_in[8:8];
    assign _53 = pin_in[7:7];
    assign _52 = pin_in[6:6];
    assign _51 = pin_in[5:5];
    assign _50 = pin_in[4:4];
    assign _49 = pin_in[3:3];
    assign _48 = pin_in[2:2];
    assign _47 = pin_in[1:1];
    assign _46 = pin_in[0:0];
    assign _45 = instr[27:24];
    always @* begin
        case (_45)
        0:
            _62 <= _46;
        1:
            _62 <= _47;
        2:
            _62 <= _48;
        3:
            _62 <= _49;
        4:
            _62 <= _50;
        5:
            _62 <= _51;
        6:
            _62 <= _52;
        7:
            _62 <= _53;
        8:
            _62 <= _54;
        9:
            _62 <= _55;
        10:
            _62 <= _56;
        11:
            _62 <= _57;
        12:
            _62 <= _58;
        13:
            _62 <= _59;
        14:
            _62 <= _60;
        default:
            _62 <= _61;
        endcase
    end
    assign _65 = _62 == _64;
    assign _66 = q_empty & _65;
    assign _168 = _66 ? _167 : _163;
    assign _165 = _163 + _196;
    assign _42 = 4'b0110;
    assign _43 = _29 == _42;
    assign _169 = _43 ? _168 : _165;
    assign _40 = 4'b0101;
    assign _41 = _29 == _40;
    assign _176 = _41 ? _175 : _169;
    assign _38 = 4'b0100;
    assign _39 = _29 == _38;
    assign _181 = _39 ? _180 : _176;
    assign _36 = 4'b0011;
    assign _37 = _29 == _36;
    assign _184 = _37 ? _183 : _181;
    assign _34 = 4'b0010;
    assign _35 = _29 == _34;
    assign _188 = _35 ? _187 : _184;
    assign _32 = 4'b0001;
    assign _33 = _29 == _32;
    assign _195 = _33 ? _194 : _188;
    assign _29 = instr[31:28];
    assign _31 = _29 == _109;
    assign _198 = _31 ? _197 : _195;
    assign _23 = _198;
    always @(posedge clock) begin
        if (clear)
            _163 <= _162;
        else
            _163 <= _23;
    end
    assign pc = _163;
    assign q_write = _13;
    assign q_delta = _11;
    assign q_pin = _9;
    assign q_value = _7;
    assign q_chain = _4;
    assign stalled = _82;
    assign shifter = _28;

endmodule
