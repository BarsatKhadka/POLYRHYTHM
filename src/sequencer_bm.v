module sequencer (
    rx_data,
    q_ready,
    pin_in,
    q_empty,
    instr,
    clear,
    clock,
    pc,
    now,
    q_write,
    q_delta,
    q_pin,
    q_value,
    q_chain,
    q_is_setm,
    q_mask,
    q_mode,
    q_kind,
    q_arm,
    q_watch,
    q_edge,
    rx_pop_req,
    stalled,
    shifter
);

    input [15:0] rx_data;
    input q_ready;
    input [15:0] pin_in;
    input q_empty;
    input [31:0] instr;
    input clear;
    input clock;
    output [8:0] pc;
    output [31:0] now;
    output q_write;
    output [15:0] q_delta;
    output [3:0] q_pin;
    output [1:0] q_value;
    output q_chain;
    output q_is_setm;
    output [15:0] q_mask;
    output [1:0] q_mode;
    output [1:0] q_kind;
    output q_arm;
    output [15:0] q_watch;
    output q_edge;
    output rx_pop_req;
    output stalled;
    output [31:0] shifter;

    wire _121;
    wire _115;
    wire _116;
    wire _112;
    wire _108;
    wire _104;
    wire _105;
    wire _106;
    wire _96;
    wire _97;
    wire _98;
    wire _107;
    wire _109;
    wire _110;
    wire _111;
    wire _113;
    wire _117;
    wire _118;
    wire _119;
    wire _2;
    reg _122;
    wire _123;
    wire _124;
    wire _125;
    wire _126;
    wire _127;
    wire _128;
    wire _129;
    wire _130;
    wire _131;
    wire _132;
    wire _4;
    wire _133;
    wire _134;
    wire _135;
    wire _136;
    wire _137;
    wire _138;
    wire _139;
    wire _140;
    wire _141;
    wire _6;
    wire [15:0] _144;
    wire [15:0] _145;
    wire [15:0] _146;
    wire [15:0] _147;
    wire [15:0] _148;
    wire [15:0] _149;
    wire [15:0] _150;
    wire [15:0] _151;
    wire [15:0] _142;
    wire [15:0] _152;
    wire [15:0] _8;
    wire _153;
    wire _154;
    wire _155;
    wire _156;
    wire _157;
    wire _158;
    wire _159;
    wire _160;
    wire _161;
    wire _10;
    wire [1:0] _163;
    wire [1:0] _164;
    wire [1:0] _165;
    wire [1:0] _166;
    wire [1:0] _167;
    wire [1:0] _168;
    wire [1:0] _169;
    wire [1:0] _170;
    wire [1:0] _171;
    wire [1:0] _172;
    wire [1:0] _162;
    wire [1:0] _173;
    wire [1:0] _12;
    wire [1:0] _176;
    wire [1:0] _177;
    wire [1:0] _178;
    wire [1:0] _179;
    wire [1:0] _180;
    wire [1:0] _181;
    wire [1:0] _182;
    wire [1:0] _183;
    wire [1:0] _184;
    wire [1:0] _185;
    wire [1:0] _186;
    wire [1:0] _14;
    wire [15:0] _188;
    wire [15:0] _189;
    wire [15:0] _190;
    wire [15:0] _191;
    wire [15:0] _192;
    wire [15:0] _193;
    wire [15:0] _194;
    wire [15:0] _195;
    wire [15:0] _196;
    wire [15:0] _197;
    wire [15:0] _198;
    wire [15:0] _16;
    wire _199;
    wire _200;
    wire _201;
    wire _202;
    wire _203;
    wire _204;
    wire _205;
    wire _206;
    wire _207;
    wire _208;
    wire _209;
    wire _18;
    wire _213;
    wire _214;
    wire _210;
    wire _211;
    wire _212;
    wire _215;
    wire _216;
    wire _217;
    wire _20;
    wire [1:0] _270;
    wire [1:0] _271;
    wire _264;
    wire _263;
    wire _262;
    wire _261;
    wire _260;
    wire _259;
    wire _258;
    wire _257;
    wire _256;
    wire _255;
    wire _254;
    wire _253;
    wire _252;
    wire _251;
    wire _250;
    wire _249;
    wire _248;
    wire _247;
    wire _246;
    wire _245;
    wire _244;
    wire _243;
    wire _242;
    wire _241;
    wire _240;
    wire _239;
    wire _238;
    wire _237;
    wire _236;
    wire _235;
    wire _234;
    wire _233;
    wire [5:0] _230;
    wire [5:0] _231;
    wire [4:0] _232;
    reg _265;
    wire _222;
    wire _266;
    wire [1:0] _267;
    wire [1:0] _268;
    wire [1:0] _269;
    wire [1:0] _272;
    wire [1:0] _273;
    wire [1:0] _274;
    wire [1:0] _22;
    wire [3:0] _278;
    wire [3:0] _279;
    wire [3:0] _276;
    wire [3:0] _277;
    wire [3:0] _280;
    wire [3:0] _281;
    wire [3:0] _275;
    wire [3:0] _282;
    wire [3:0] _24;
    wire [15:0] _286;
    wire [15:0] _287;
    wire [15:0] _284;
    wire [15:0] _285;
    wire [15:0] _288;
    wire [15:0] _289;
    wire [15:0] _290;
    wire [15:0] _26;
    wire _300;
    wire _301;
    wire _298;
    wire _291;
    wire _292;
    wire _293;
    wire _294;
    wire _295;
    wire _296;
    wire _297;
    wire _299;
    wire _302;
    wire _303;
    wire _304;
    wire _28;
    wire [31:0] _501;
    wire [31:0] _528;
    wire [31:0] _529;
    wire [31:0] _530;
    wire [31:0] _531;
    wire [31:0] _523;
    wire [31:0] _524;
    wire [31:0] _525;
    wire [31:0] _497;
    wire [5:0] _488;
    wire _489;
    wire _487;
    wire [5:0] _484;
    wire _485;
    wire [5:0] _482;
    wire _483;
    wire [5:0] _480;
    wire _481;
    wire [5:0] _478;
    wire _479;
    wire [5:0] _476;
    wire _477;
    wire [5:0] _474;
    wire _475;
    wire [5:0] _472;
    wire _473;
    wire [5:0] _470;
    wire _471;
    wire [5:0] _468;
    wire _469;
    wire [5:0] _466;
    wire _467;
    wire [5:0] _464;
    wire _465;
    wire [5:0] _462;
    wire _463;
    wire [5:0] _460;
    wire _461;
    wire [5:0] _458;
    wire _459;
    wire [5:0] _456;
    wire _457;
    wire [5:0] _454;
    wire _455;
    wire [5:0] _452;
    wire _453;
    wire [5:0] _450;
    wire _451;
    wire [5:0] _448;
    wire _449;
    wire [5:0] _446;
    wire _447;
    wire [5:0] _444;
    wire _445;
    wire [5:0] _442;
    wire _443;
    wire [5:0] _440;
    wire _441;
    wire [5:0] _438;
    wire _439;
    wire [5:0] _436;
    wire _437;
    wire [5:0] _434;
    wire _435;
    wire [5:0] _432;
    wire _433;
    wire [5:0] _430;
    wire _431;
    wire [5:0] _428;
    wire _429;
    wire [5:0] _307;
    wire [3:0] _305;
    wire _306;
    wire [5:0] _308;
    wire [5:0] _309;
    wire [5:0] _310;
    wire [5:0] _311;
    wire [5:0] _312;
    wire [5:0] _30;
    reg [5:0] _225;
    wire _227;
    wire [5:0] _229;
    wire [5:0] _426;
    wire _427;
    wire [31:0] _490;
    wire [30:0] _424;
    wire [31:0] _425;
    wire [31:0] _491;
    wire [30:0] _422;
    wire [31:0] _423;
    wire _316;
    wire _317;
    wire _314;
    wire _318;
    wire _319;
    wire _320;
    wire _321;
    wire _322;
    wire _31;
    reg _221;
    wire [31:0] _492;
    wire [31:0] _493;
    wire [31:0] _415;
    wire [31:0] _416;
    wire [31:0] _417;
    wire [15:0] _407;
    wire [14:0] _389;
    wire [15:0] _390;
    wire [15:0] _391;
    wire [14:0] _387;
    wire [15:0] _388;
    wire [14:0] _382;
    wire [15:0] _383;
    wire [15:0] _384;
    wire [14:0] _380;
    wire [15:0] _381;
    wire [14:0] _375;
    wire [15:0] _376;
    wire [15:0] _377;
    wire [14:0] _373;
    wire [15:0] _374;
    wire [14:0] _368;
    wire [15:0] _369;
    wire [15:0] _370;
    wire [14:0] _366;
    wire [15:0] _367;
    wire [14:0] _361;
    wire [15:0] _362;
    wire [15:0] _363;
    wire [14:0] _359;
    wire [15:0] _360;
    wire [14:0] _354;
    wire [15:0] _355;
    wire [15:0] _356;
    wire [14:0] _352;
    wire [15:0] _353;
    wire [14:0] _347;
    wire [15:0] _348;
    wire [15:0] _349;
    wire [14:0] _345;
    wire [15:0] _346;
    wire [15:0] _341;
    wire [14:0] _339;
    wire [15:0] _340;
    wire [15:0] _342;
    wire [14:0] _337;
    wire gnd;
    wire [15:0] _338;
    wire [7:0] _333;
    wire [7:0] _332;
    wire [15:0] _334;
    wire [15:0] _335;
    wire _336;
    wire [15:0] _343;
    wire _344;
    wire [15:0] _350;
    wire _351;
    wire [15:0] _357;
    wire _358;
    wire [15:0] _364;
    wire _365;
    wire [15:0] _371;
    wire _372;
    wire [15:0] _378;
    wire _379;
    wire [15:0] _385;
    wire _386;
    wire [15:0] _392;
    wire [15:0] _393;
    wire [15:0] _395;
    wire [15:0] _396;
    wire [15:0] _397;
    wire [15:0] _398;
    wire [15:0] _399;
    wire [15:0] _400;
    wire [15:0] _401;
    wire [15:0] _402;
    wire [15:0] _403;
    wire [15:0] _404;
    wire [15:0] _405;
    wire [15:0] _33;
    reg [15:0] _325;
    wire [15:0] _408;
    wire [31:0] _409;
    wire [1:0] _330;
    wire _331;
    wire [31:0] _410;
    wire [1:0] _175;
    wire _329;
    wire [31:0] _411;
    wire [31:0] _412;
    wire [31:0] _413;
    wire [31:0] _418;
    wire [31:0] _419;
    wire [31:0] _420;
    wire [31:0] _421;
    wire [31:0] _494;
    wire [31:0] _495;
    wire [31:0] _498;
    wire [31:0] _499;
    wire [31:0] _34;
    reg [31:0] _51;
    wire [15:0] _511;
    wire [31:0] _512;
    wire [31:0] _513;
    wire _509;
    wire [31:0] _514;
    wire [31:0] _515;
    wire [31:0] _516;
    wire [31:0] _517;
    wire [31:0] _503;
    wire [31:0] _504;
    wire [31:0] _505;
    wire [31:0] _506;
    wire [31:0] _507;
    wire [31:0] _518;
    wire [31:0] _519;
    wire [31:0] _520;
    wire [31:0] _521;
    wire [31:0] _526;
    wire [31:0] _532;
    wire [31:0] _533;
    wire [31:0] _534;
    wire [31:0] _35;
    reg [31:0] _502;
    wire [8:0] _576;
    wire [8:0] _624;
    wire [8:0] _625;
    wire [8:0] _621;
    wire [8:0] _618;
    wire [8:0] _619;
    wire _114;
    wire [8:0] _622;
    wire [8:0] _614;
    wire [8:0] _615;
    wire [8:0] _611;
    wire [8:0] _607;
    wire [8:0] _605;
    wire [7:0] _550;
    wire [7:0] _551;
    wire [7:0] _545;
    wire [7:0] _546;
    wire [7:0] _547;
    wire [7:0] _548;
    wire [7:0] _549;
    wire [7:0] _552;
    wire [7:0] _553;
    wire [7:0] _554;
    wire [7:0] _555;
    wire [7:0] _556;
    wire [7:0] _37;
    reg [7:0] _537;
    wire [7:0] _562;
    wire [7:0] _563;
    wire [7:0] _558;
    wire [7:0] _559;
    wire [7:0] _560;
    wire [7:0] _561;
    wire [7:0] _564;
    wire [7:0] _565;
    wire [7:0] _566;
    wire [7:0] _567;
    wire [7:0] _568;
    wire [7:0] _38;
    reg [7:0] _541;
    wire _538;
    wire [7:0] _542;
    wire _544;
    wire [8:0] _608;
    wire [15:0] _143;
    wire [8:0] _601;
    wire [8:0] _600;
    wire _598;
    wire [8:0] _602;
    wire [8:0] _603;
    wire [8:0] _595;
    wire [8:0] _592;
    wire [8:0] _589;
    wire [8:0] _590;
    wire [1:0] _102;
    wire _103;
    wire [8:0] _593;
    wire [1:0] _100;
    wire [1:0] _99;
    wire _101;
    wire [8:0] _596;
    wire [8:0] _584;
    wire [7:0] _93;
    wire _94;
    wire _91;
    wire _90;
    wire _89;
    wire _88;
    wire _87;
    wire _86;
    wire _85;
    wire _84;
    wire _83;
    wire _82;
    wire _81;
    wire _80;
    wire _79;
    wire _78;
    wire _77;
    wire _76;
    wire [3:0] _75;
    reg _92;
    wire _95;
    wire [8:0] _585;
    wire [8:0] _586;
    wire [8:0] _581;
    wire [8:0] _579;
    wire [3:0] _326;
    wire _327;
    wire [8:0] _582;
    wire [3:0] _73;
    wire _74;
    wire [8:0] _587;
    wire [3:0] _71;
    wire _72;
    wire [8:0] _597;
    wire [3:0] _69;
    wire _70;
    wire [8:0] _604;
    wire [3:0] _67;
    wire _68;
    wire [8:0] _609;
    wire [3:0] _65;
    wire _66;
    wire [8:0] _612;
    wire [3:0] _63;
    wire _64;
    wire [8:0] _616;
    wire _62;
    wire [8:0] _623;
    wire [3:0] _58;
    wire _60;
    wire [8:0] _626;
    wire vdd;
    wire [1:0] _572;
    wire _570;
    wire [1:0] _574;
    wire [1:0] _45;
    reg [1:0] _54;
    wire _56;
    wire [8:0] _627;
    wire [8:0] _46;
    reg [8:0] _577;
    assign _121 = 1'b0;
    assign _115 = q_ready ? gnd : vdd;
    assign _116 = _114 ? gnd : _115;
    assign _112 = q_ready ? gnd : vdd;
    assign _108 = q_empty ? gnd : vdd;
    assign _104 = q_ready ? gnd : vdd;
    assign _105 = _103 ? gnd : _104;
    assign _106 = _101 ? gnd : _105;
    assign _96 = _95 ? gnd : vdd;
    assign _97 = q_empty ? _96 : vdd;
    assign _98 = _74 ? _97 : gnd;
    assign _107 = _72 ? _106 : _98;
    assign _109 = _70 ? _108 : _107;
    assign _110 = _68 ? gnd : _109;
    assign _111 = _66 ? gnd : _110;
    assign _113 = _64 ? _112 : _111;
    assign _117 = _62 ? _116 : _113;
    assign _118 = _60 ? gnd : _117;
    assign _119 = _56 ? _118 : gnd;
    assign _2 = _119;
    always @(posedge clock) begin
        if (clear)
            _122 <= _121;
        else
            _122 <= _2;
    end
    assign _123 = _103 ? vdd : gnd;
    assign _124 = _101 ? gnd : _123;
    assign _125 = _72 ? _124 : gnd;
    assign _126 = _70 ? gnd : _125;
    assign _127 = _68 ? gnd : _126;
    assign _128 = _66 ? gnd : _127;
    assign _129 = _64 ? gnd : _128;
    assign _130 = _62 ? gnd : _129;
    assign _131 = _60 ? gnd : _130;
    assign _132 = _56 ? _131 : gnd;
    assign _4 = _132;
    assign _133 = _101 ? _94 : gnd;
    assign _134 = _72 ? _133 : gnd;
    assign _135 = _70 ? gnd : _134;
    assign _136 = _68 ? gnd : _135;
    assign _137 = _66 ? gnd : _136;
    assign _138 = _64 ? gnd : _137;
    assign _139 = _62 ? gnd : _138;
    assign _140 = _60 ? gnd : _139;
    assign _141 = _56 ? _140 : gnd;
    assign _6 = _141;
    assign _144 = _101 ? _143 : _142;
    assign _145 = _72 ? _144 : _142;
    assign _146 = _70 ? _142 : _145;
    assign _147 = _68 ? _142 : _146;
    assign _148 = _66 ? _142 : _147;
    assign _149 = _64 ? _142 : _148;
    assign _150 = _62 ? _142 : _149;
    assign _151 = _60 ? _142 : _150;
    assign _142 = 16'b0000000000000000;
    assign _152 = _56 ? _151 : _142;
    assign _8 = _152;
    assign _153 = _101 ? vdd : gnd;
    assign _154 = _72 ? _153 : gnd;
    assign _155 = _70 ? gnd : _154;
    assign _156 = _68 ? gnd : _155;
    assign _157 = _66 ? gnd : _156;
    assign _158 = _64 ? gnd : _157;
    assign _159 = _62 ? gnd : _158;
    assign _160 = _60 ? gnd : _159;
    assign _161 = _56 ? _160 : gnd;
    assign _10 = _161;
    assign _163 = q_ready ? _99 : _162;
    assign _164 = _103 ? _162 : _163;
    assign _165 = _101 ? _162 : _164;
    assign _166 = _72 ? _165 : _162;
    assign _167 = _70 ? _162 : _166;
    assign _168 = _68 ? _162 : _167;
    assign _169 = _66 ? _162 : _168;
    assign _170 = _64 ? _162 : _169;
    assign _171 = _62 ? _162 : _170;
    assign _172 = _60 ? _162 : _171;
    assign _162 = 2'b00;
    assign _173 = _56 ? _172 : _162;
    assign _12 = _173;
    assign _176 = q_ready ? _175 : _162;
    assign _177 = _103 ? _162 : _176;
    assign _178 = _101 ? _162 : _177;
    assign _179 = _72 ? _178 : _162;
    assign _180 = _70 ? _162 : _179;
    assign _181 = _68 ? _162 : _180;
    assign _182 = _66 ? _162 : _181;
    assign _183 = _64 ? _162 : _182;
    assign _184 = _62 ? _162 : _183;
    assign _185 = _60 ? _162 : _184;
    assign _186 = _56 ? _185 : _162;
    assign _14 = _186;
    assign _188 = q_ready ? _143 : _142;
    assign _189 = _103 ? _142 : _188;
    assign _190 = _101 ? _142 : _189;
    assign _191 = _72 ? _190 : _142;
    assign _192 = _70 ? _142 : _191;
    assign _193 = _68 ? _142 : _192;
    assign _194 = _66 ? _142 : _193;
    assign _195 = _64 ? _142 : _194;
    assign _196 = _62 ? _142 : _195;
    assign _197 = _60 ? _142 : _196;
    assign _198 = _56 ? _197 : _142;
    assign _16 = _198;
    assign _199 = q_ready ? vdd : gnd;
    assign _200 = _103 ? gnd : _199;
    assign _201 = _101 ? gnd : _200;
    assign _202 = _72 ? _201 : gnd;
    assign _203 = _70 ? gnd : _202;
    assign _204 = _68 ? gnd : _203;
    assign _205 = _66 ? gnd : _204;
    assign _206 = _64 ? gnd : _205;
    assign _207 = _62 ? gnd : _206;
    assign _208 = _60 ? gnd : _207;
    assign _209 = _56 ? _208 : gnd;
    assign _18 = _209;
    assign _213 = q_ready ? _210 : gnd;
    assign _214 = _114 ? gnd : _213;
    assign _210 = _93[3:3];
    assign _211 = q_ready ? _210 : gnd;
    assign _212 = _64 ? _211 : gnd;
    assign _215 = _62 ? _214 : _212;
    assign _216 = _60 ? gnd : _215;
    assign _217 = _56 ? _216 : gnd;
    assign _20 = _217;
    assign _270 = q_ready ? _175 : _162;
    assign _271 = _114 ? _162 : _270;
    assign _264 = _51[31:31];
    assign _263 = _51[30:30];
    assign _262 = _51[29:29];
    assign _261 = _51[28:28];
    assign _260 = _51[27:27];
    assign _259 = _51[26:26];
    assign _258 = _51[25:25];
    assign _257 = _51[24:24];
    assign _256 = _51[23:23];
    assign _255 = _51[22:22];
    assign _254 = _51[21:21];
    assign _253 = _51[20:20];
    assign _252 = _51[19:19];
    assign _251 = _51[18:18];
    assign _250 = _51[17:17];
    assign _249 = _51[16:16];
    assign _248 = _51[15:15];
    assign _247 = _51[14:14];
    assign _246 = _51[13:13];
    assign _245 = _51[12:12];
    assign _244 = _51[11:11];
    assign _243 = _51[10:10];
    assign _242 = _51[9:9];
    assign _241 = _51[8:8];
    assign _240 = _51[7:7];
    assign _239 = _51[6:6];
    assign _238 = _51[5:5];
    assign _237 = _51[4:4];
    assign _236 = _51[3:3];
    assign _235 = _51[2:2];
    assign _234 = _51[1:1];
    assign _233 = _51[0:0];
    assign _230 = 6'b000001;
    assign _231 = _229 - _230;
    assign _232 = _231[4:0];
    always @* begin
        case (_232)
        0:
            _265 <= _233;
        1:
            _265 <= _234;
        2:
            _265 <= _235;
        3:
            _265 <= _236;
        4:
            _265 <= _237;
        5:
            _265 <= _238;
        6:
            _265 <= _239;
        7:
            _265 <= _240;
        8:
            _265 <= _241;
        9:
            _265 <= _242;
        10:
            _265 <= _243;
        11:
            _265 <= _244;
        12:
            _265 <= _245;
        13:
            _265 <= _246;
        14:
            _265 <= _247;
        15:
            _265 <= _248;
        16:
            _265 <= _249;
        17:
            _265 <= _250;
        18:
            _265 <= _251;
        19:
            _265 <= _252;
        20:
            _265 <= _253;
        21:
            _265 <= _254;
        22:
            _265 <= _255;
        23:
            _265 <= _256;
        24:
            _265 <= _257;
        25:
            _265 <= _258;
        26:
            _265 <= _259;
        27:
            _265 <= _260;
        28:
            _265 <= _261;
        29:
            _265 <= _262;
        30:
            _265 <= _263;
        default:
            _265 <= _264;
        endcase
    end
    assign _222 = _51[0:0];
    assign _266 = _221 ? _265 : _222;
    assign _267 = { gnd,
                    _266 };
    assign _268 = q_ready ? _267 : _162;
    assign _269 = _64 ? _268 : _162;
    assign _272 = _62 ? _271 : _269;
    assign _273 = _60 ? _162 : _272;
    assign _274 = _56 ? _273 : _162;
    assign _22 = _274;
    assign _278 = q_ready ? _75 : _275;
    assign _279 = _114 ? _275 : _278;
    assign _276 = q_ready ? _75 : _275;
    assign _277 = _64 ? _276 : _275;
    assign _280 = _62 ? _279 : _277;
    assign _281 = _60 ? _275 : _280;
    assign _275 = 4'b0000;
    assign _282 = _56 ? _281 : _275;
    assign _24 = _282;
    assign _286 = q_ready ? _143 : _142;
    assign _287 = _114 ? _142 : _286;
    assign _284 = q_ready ? _143 : _142;
    assign _285 = _64 ? _284 : _142;
    assign _288 = _62 ? _287 : _285;
    assign _289 = _60 ? _142 : _288;
    assign _290 = _56 ? _289 : _142;
    assign _26 = _290;
    assign _300 = q_ready ? vdd : gnd;
    assign _301 = _114 ? gnd : _300;
    assign _298 = q_ready ? vdd : gnd;
    assign _291 = q_ready ? vdd : gnd;
    assign _292 = _103 ? gnd : _291;
    assign _293 = _101 ? gnd : _292;
    assign _294 = _72 ? _293 : gnd;
    assign _295 = _70 ? gnd : _294;
    assign _296 = _68 ? gnd : _295;
    assign _297 = _66 ? gnd : _296;
    assign _299 = _64 ? _298 : _297;
    assign _302 = _62 ? _301 : _299;
    assign _303 = _60 ? gnd : _302;
    assign _304 = _56 ? _303 : gnd;
    assign _28 = _304;
    assign _501 = 32'b00000000000000000000000000000000;
    assign _528 = { _142,
                    _143 };
    assign _529 = _502 + _528;
    assign _530 = q_ready ? _529 : _502;
    assign _531 = _114 ? _502 : _530;
    assign _523 = { _142,
                    _143 };
    assign _524 = _502 + _523;
    assign _525 = q_ready ? _524 : _502;
    assign _497 = { _142,
                    _143 };
    assign _488 = 6'b000000;
    assign _489 = _488 < _229;
    assign _487 = _230 < _229;
    assign _484 = 6'b000010;
    assign _485 = _484 < _229;
    assign _482 = 6'b000011;
    assign _483 = _482 < _229;
    assign _480 = 6'b000100;
    assign _481 = _480 < _229;
    assign _478 = 6'b000101;
    assign _479 = _478 < _229;
    assign _476 = 6'b000110;
    assign _477 = _476 < _229;
    assign _474 = 6'b000111;
    assign _475 = _474 < _229;
    assign _472 = 6'b001000;
    assign _473 = _472 < _229;
    assign _470 = 6'b001001;
    assign _471 = _470 < _229;
    assign _468 = 6'b001010;
    assign _469 = _468 < _229;
    assign _466 = 6'b001011;
    assign _467 = _466 < _229;
    assign _464 = 6'b001100;
    assign _465 = _464 < _229;
    assign _462 = 6'b001101;
    assign _463 = _462 < _229;
    assign _460 = 6'b001110;
    assign _461 = _460 < _229;
    assign _458 = 6'b001111;
    assign _459 = _458 < _229;
    assign _456 = 6'b010000;
    assign _457 = _456 < _229;
    assign _454 = 6'b010001;
    assign _455 = _454 < _229;
    assign _452 = 6'b010010;
    assign _453 = _452 < _229;
    assign _450 = 6'b010011;
    assign _451 = _450 < _229;
    assign _448 = 6'b010100;
    assign _449 = _448 < _229;
    assign _446 = 6'b010101;
    assign _447 = _446 < _229;
    assign _444 = 6'b010110;
    assign _445 = _444 < _229;
    assign _442 = 6'b010111;
    assign _443 = _442 < _229;
    assign _440 = 6'b011000;
    assign _441 = _440 < _229;
    assign _438 = 6'b011001;
    assign _439 = _438 < _229;
    assign _436 = 6'b011010;
    assign _437 = _436 < _229;
    assign _434 = 6'b011011;
    assign _435 = _434 < _229;
    assign _432 = 6'b011100;
    assign _433 = _432 < _229;
    assign _430 = 6'b011101;
    assign _431 = _430 < _229;
    assign _428 = 6'b011110;
    assign _429 = _428 < _229;
    assign _307 = _143[5:0];
    assign _305 = 4'b0001;
    assign _306 = _75 == _305;
    assign _308 = _306 ? _307 : _225;
    assign _309 = _114 ? _308 : _225;
    assign _310 = _62 ? _309 : _225;
    assign _311 = _60 ? _225 : _310;
    assign _312 = _56 ? _311 : _225;
    assign _30 = _312;
    always @(posedge clock) begin
        if (clear)
            _225 <= _488;
        else
            _225 <= _30;
    end
    assign _227 = _225 == _488;
    assign _229 = _227 ? _472 : _225;
    assign _426 = 6'b011111;
    assign _427 = _426 < _229;
    assign _490 = { _427,
                    _429,
                    _431,
                    _433,
                    _435,
                    _437,
                    _439,
                    _441,
                    _443,
                    _445,
                    _447,
                    _449,
                    _451,
                    _453,
                    _455,
                    _457,
                    _459,
                    _461,
                    _463,
                    _465,
                    _467,
                    _469,
                    _471,
                    _473,
                    _475,
                    _477,
                    _479,
                    _481,
                    _483,
                    _485,
                    _487,
                    _489 };
    assign _424 = _51[30:0];
    assign _425 = { _424,
                    gnd };
    assign _491 = _425 & _490;
    assign _422 = _51[31:1];
    assign _423 = { gnd,
                    _422 };
    assign _316 = _143 == _142;
    assign _317 = ~ _316;
    assign _314 = _75 == _275;
    assign _318 = _314 ? _317 : _221;
    assign _319 = _114 ? _318 : _221;
    assign _320 = _62 ? _319 : _221;
    assign _321 = _60 ? _221 : _320;
    assign _322 = _56 ? _321 : _221;
    assign _31 = _322;
    always @(posedge clock) begin
        if (clear)
            _221 <= _121;
        else
            _221 <= _31;
    end
    assign _492 = _221 ? _491 : _423;
    assign _493 = q_ready ? _492 : _51;
    assign _415 = { _142,
                    rx_data };
    assign _416 = _103 ? _415 : _51;
    assign _417 = _101 ? _51 : _416;
    assign _407 = 16'b1111111111111111;
    assign _389 = _385[15:1];
    assign _390 = { gnd,
                    _389 };
    assign _391 = _390 ^ _341;
    assign _387 = _385[15:1];
    assign _388 = { gnd,
                    _387 };
    assign _382 = _378[15:1];
    assign _383 = { gnd,
                    _382 };
    assign _384 = _383 ^ _341;
    assign _380 = _378[15:1];
    assign _381 = { gnd,
                    _380 };
    assign _375 = _371[15:1];
    assign _376 = { gnd,
                    _375 };
    assign _377 = _376 ^ _341;
    assign _373 = _371[15:1];
    assign _374 = { gnd,
                    _373 };
    assign _368 = _364[15:1];
    assign _369 = { gnd,
                    _368 };
    assign _370 = _369 ^ _341;
    assign _366 = _364[15:1];
    assign _367 = { gnd,
                    _366 };
    assign _361 = _357[15:1];
    assign _362 = { gnd,
                    _361 };
    assign _363 = _362 ^ _341;
    assign _359 = _357[15:1];
    assign _360 = { gnd,
                    _359 };
    assign _354 = _350[15:1];
    assign _355 = { gnd,
                    _354 };
    assign _356 = _355 ^ _341;
    assign _352 = _350[15:1];
    assign _353 = { gnd,
                    _352 };
    assign _347 = _343[15:1];
    assign _348 = { gnd,
                    _347 };
    assign _349 = _348 ^ _341;
    assign _345 = _343[15:1];
    assign _346 = { gnd,
                    _345 };
    assign _341 = 16'b1010000000000001;
    assign _339 = _335[15:1];
    assign _340 = { gnd,
                    _339 };
    assign _342 = _340 ^ _341;
    assign _337 = _335[15:1];
    assign gnd = 1'b0;
    assign _338 = { gnd,
                    _337 };
    assign _333 = _51[7:0];
    assign _332 = 8'b00000000;
    assign _334 = { _332,
                    _333 };
    assign _335 = _325 ^ _334;
    assign _336 = _335[0:0];
    assign _343 = _336 ? _342 : _338;
    assign _344 = _343[0:0];
    assign _350 = _344 ? _349 : _346;
    assign _351 = _350[0:0];
    assign _357 = _351 ? _356 : _353;
    assign _358 = _357[0:0];
    assign _364 = _358 ? _363 : _360;
    assign _365 = _364[0:0];
    assign _371 = _365 ? _370 : _367;
    assign _372 = _371[0:0];
    assign _378 = _372 ? _377 : _374;
    assign _379 = _378[0:0];
    assign _385 = _379 ? _384 : _381;
    assign _386 = _385[0:0];
    assign _392 = _386 ? _391 : _388;
    assign _393 = _331 ? _392 : _325;
    assign _395 = _329 ? _407 : _393;
    assign _396 = _327 ? _395 : _325;
    assign _397 = _74 ? _325 : _396;
    assign _398 = _72 ? _325 : _397;
    assign _399 = _70 ? _325 : _398;
    assign _400 = _68 ? _325 : _399;
    assign _401 = _66 ? _325 : _400;
    assign _402 = _64 ? _325 : _401;
    assign _403 = _62 ? _325 : _402;
    assign _404 = _60 ? _325 : _403;
    assign _405 = _56 ? _404 : _325;
    assign _33 = _405;
    always @(posedge clock) begin
        if (clear)
            _325 <= _142;
        else
            _325 <= _33;
    end
    assign _408 = _325 ^ _407;
    assign _409 = { _142,
                    _408 };
    assign _330 = 2'b01;
    assign _331 = _175 == _330;
    assign _410 = _331 ? _51 : _409;
    assign _175 = _93[1:0];
    assign _329 = _175 == _162;
    assign _411 = _329 ? _51 : _410;
    assign _412 = _327 ? _411 : _51;
    assign _413 = _74 ? _51 : _412;
    assign _418 = _72 ? _417 : _413;
    assign _419 = _70 ? _51 : _418;
    assign _420 = _68 ? _51 : _419;
    assign _421 = _66 ? _51 : _420;
    assign _494 = _64 ? _493 : _421;
    assign _495 = _62 ? _51 : _494;
    assign _498 = _60 ? _497 : _495;
    assign _499 = _56 ? _498 : _51;
    assign _34 = _499;
    always @(posedge clock) begin
        if (clear)
            _51 <= _501;
        else
            _51 <= _34;
    end
    assign _511 = _51[15:0];
    assign _512 = { _142,
                    _511 };
    assign _513 = _502 + _512;
    assign _509 = _99 == _330;
    assign _514 = _509 ? _513 : _502;
    assign _515 = q_ready ? _514 : _502;
    assign _516 = _103 ? _502 : _515;
    assign _517 = _101 ? _502 : _516;
    assign _503 = 32'b00000000000000000000000000000001;
    assign _504 = _502 + _503;
    assign _505 = _95 ? _502 : _504;
    assign _506 = q_empty ? _505 : _502;
    assign _507 = _74 ? _506 : _502;
    assign _518 = _72 ? _517 : _507;
    assign _519 = _70 ? _502 : _518;
    assign _520 = _68 ? _502 : _519;
    assign _521 = _66 ? _502 : _520;
    assign _526 = _64 ? _525 : _521;
    assign _532 = _62 ? _531 : _526;
    assign _533 = _60 ? _502 : _532;
    assign _534 = _56 ? _533 : _502;
    assign _35 = _534;
    always @(posedge clock) begin
        if (clear)
            _502 <= _501;
        else
            _502 <= _35;
    end
    assign _576 = 9'b000000000;
    assign _624 = 9'b000000001;
    assign _625 = _577 + _624;
    assign _621 = _577 + _624;
    assign _618 = _577 + _624;
    assign _619 = q_ready ? _618 : _577;
    assign _114 = _93[7:7];
    assign _622 = _114 ? _621 : _619;
    assign _614 = _577 + _624;
    assign _615 = q_ready ? _614 : _577;
    assign _611 = _577 + _624;
    assign _607 = _577 + _624;
    assign _605 = _143[8:0];
    assign _550 = _143[7:0];
    assign _551 = _538 ? _550 : _537;
    assign _545 = 8'b00000001;
    assign _546 = _537 - _545;
    assign _547 = _538 ? _546 : _537;
    assign _548 = _544 ? _537 : _547;
    assign _549 = _68 ? _548 : _537;
    assign _552 = _66 ? _551 : _549;
    assign _553 = _64 ? _537 : _552;
    assign _554 = _62 ? _537 : _553;
    assign _555 = _60 ? _537 : _554;
    assign _556 = _56 ? _555 : _537;
    assign _37 = _556;
    always @(posedge clock) begin
        if (clear)
            _537 <= _332;
        else
            _537 <= _37;
    end
    assign _562 = _143[7:0];
    assign _563 = _538 ? _541 : _562;
    assign _558 = _541 - _545;
    assign _559 = _538 ? _541 : _558;
    assign _560 = _544 ? _541 : _559;
    assign _561 = _68 ? _560 : _541;
    assign _564 = _66 ? _563 : _561;
    assign _565 = _64 ? _541 : _564;
    assign _566 = _62 ? _541 : _565;
    assign _567 = _60 ? _541 : _566;
    assign _568 = _56 ? _567 : _541;
    assign _38 = _568;
    always @(posedge clock) begin
        if (clear)
            _541 <= _332;
        else
            _541 <= _38;
    end
    assign _538 = _93[2:2];
    assign _542 = _538 ? _537 : _541;
    assign _544 = _542 == _332;
    assign _608 = _544 ? _607 : _605;
    assign _143 = instr[15:0];
    assign _601 = _143[8:0];
    assign _600 = _577 + _624;
    assign _598 = _92 == _94;
    assign _602 = _598 ? _601 : _600;
    assign _603 = q_empty ? _602 : _577;
    assign _595 = _577 + _624;
    assign _592 = _577 + _624;
    assign _589 = _577 + _624;
    assign _590 = q_ready ? _589 : _577;
    assign _102 = 2'b11;
    assign _103 = _99 == _102;
    assign _593 = _103 ? _592 : _590;
    assign _100 = 2'b10;
    assign _99 = _93[5:4];
    assign _101 = _99 == _100;
    assign _596 = _101 ? _595 : _593;
    assign _584 = _577 + _624;
    assign _93 = instr[23:16];
    assign _94 = _93[0:0];
    assign _91 = pin_in[15:15];
    assign _90 = pin_in[14:14];
    assign _89 = pin_in[13:13];
    assign _88 = pin_in[12:12];
    assign _87 = pin_in[11:11];
    assign _86 = pin_in[10:10];
    assign _85 = pin_in[9:9];
    assign _84 = pin_in[8:8];
    assign _83 = pin_in[7:7];
    assign _82 = pin_in[6:6];
    assign _81 = pin_in[5:5];
    assign _80 = pin_in[4:4];
    assign _79 = pin_in[3:3];
    assign _78 = pin_in[2:2];
    assign _77 = pin_in[1:1];
    assign _76 = pin_in[0:0];
    assign _75 = instr[27:24];
    always @* begin
        case (_75)
        0:
            _92 <= _76;
        1:
            _92 <= _77;
        2:
            _92 <= _78;
        3:
            _92 <= _79;
        4:
            _92 <= _80;
        5:
            _92 <= _81;
        6:
            _92 <= _82;
        7:
            _92 <= _83;
        8:
            _92 <= _84;
        9:
            _92 <= _85;
        10:
            _92 <= _86;
        11:
            _92 <= _87;
        12:
            _92 <= _88;
        13:
            _92 <= _89;
        14:
            _92 <= _90;
        default:
            _92 <= _91;
        endcase
    end
    assign _95 = _92 == _94;
    assign _585 = _95 ? _584 : _577;
    assign _586 = q_empty ? _585 : _577;
    assign _581 = _577 + _624;
    assign _579 = _577 + _624;
    assign _326 = 4'b1000;
    assign _327 = _58 == _326;
    assign _582 = _327 ? _581 : _579;
    assign _73 = 4'b0110;
    assign _74 = _58 == _73;
    assign _587 = _74 ? _586 : _582;
    assign _71 = 4'b0111;
    assign _72 = _58 == _71;
    assign _597 = _72 ? _596 : _587;
    assign _69 = 4'b0101;
    assign _70 = _58 == _69;
    assign _604 = _70 ? _603 : _597;
    assign _67 = 4'b0100;
    assign _68 = _58 == _67;
    assign _609 = _68 ? _608 : _604;
    assign _65 = 4'b0011;
    assign _66 = _58 == _65;
    assign _612 = _66 ? _611 : _609;
    assign _63 = 4'b0010;
    assign _64 = _58 == _63;
    assign _616 = _64 ? _615 : _612;
    assign _62 = _58 == _305;
    assign _623 = _62 ? _622 : _616;
    assign _58 = instr[31:28];
    assign _60 = _58 == _275;
    assign _626 = _60 ? _625 : _623;
    assign vdd = 1'b1;
    assign _572 = _54 + _330;
    assign _570 = _54 == _100;
    assign _574 = _570 ? _162 : _572;
    assign _45 = _574;
    always @(posedge clock) begin
        if (clear)
            _54 <= _162;
        else
            _54 <= _45;
    end
    assign _56 = _54 == _100;
    assign _627 = _56 ? _626 : _577;
    assign _46 = _627;
    always @(posedge clock) begin
        if (clear)
            _577 <= _576;
        else
            _577 <= _46;
    end
    assign pc = _577;
    assign now = _502;
    assign q_write = _28;
    assign q_delta = _26;
    assign q_pin = _24;
    assign q_value = _22;
    assign q_chain = _20;
    assign q_is_setm = _18;
    assign q_mask = _16;
    assign q_mode = _14;
    assign q_kind = _12;
    assign q_arm = _10;
    assign q_watch = _8;
    assign q_edge = _6;
    assign rx_pop_req = _4;
    assign stalled = _122;
    assign shifter = _51;

endmodule
