//======================================================================
//  w25q128_rdid.v
//
//  *** DATASHEET-SPEC MODEL -- NOT VENDOR-SUPPLIED ***
//
//  This is a SPEC-FIRST behavioural model of the JEDEC "Read ID" (RDID,
//  opcode 0x9Fh) command of a Winbond W25Q128JV SPI NOR flash. It was
//  written by the PE-Chip authors strictly from the PUBLIC datasheet:
//
//      Winbond W25Q128JV 3V 128M-bit Serial Flash, section "9.2.26
//      Read JEDEC ID (9Fh)" -- which specifies that after the 0x9Fh
//      opcode the device shifts out, MSB-first on the single IO1/DO
//      line, three bytes: Manufacturer ID (0xEF, Winbond), Memory Type
//      (0x40), Capacity (0x18 for the 128M-bit part) -> JEDEC 0xEF4018.
//
//  HONESTY NOTE (read this): unlike the two models alongside it
//  (picosoc spiflash.v and the OpenCores i2c_slave_model.v, which are
//  genuine INDEPENDENT third-party code), THIS file is our own
//  reimplementation from the datasheet. A true vendor RDID model with a
//  redistributable permissive licence was not found: the only RDID-
//  capable Verilog models located were either unlicensed (default
//  all-rights-reserved) or vendor-confidential (Micron N25Q "Micron
//  Confidential"), so neither can be vendored into this repo. Treat the
//  JEDEC-ID result as "our firmware reads the datasheet-mandated ID out
//  of a datasheet-spec model" -- a WEAKER claim than the genuine
//  third-party page-read / EEPROM results.
//
//  Single-SPI, Mode 0. Port names/polarity match picosoc spiflash.v so
//  the same OCaml co-sim harness can drive either model:
//      csb active-low chip select, clk = SCK, io0 = MOSI (master->dev),
//      io1 = MISO (dev->master). io2/io3 unused (RDID is single-lane).
//======================================================================
`timescale 1ns / 1ps

module w25q128_rdid (
    input  csb,
    input  clk,
    inout  io0,   // MOSI (command in)
    inout  io1,   // MISO (ID out)
    inout  io2,   // unused
    inout  io3    // unused
);
    localparam [23:0] JEDEC_ID = 24'hEF4018; // Winbond / 0x40 / 128Mbit

    reg [7:0]  cmd;
    integer    rxbits;
    reg [23:0] idsr;      // ID shift register
    reg        active;    // RDID (0x9F) recognised
    reg        miso;
    reg        miso_oe;

    // DO is actively driven only while shifting the ID out, else Hi-Z.
    assign io1 = miso_oe ? miso : 1'bz;

    // Chip-select edges frame the command.
    always @(negedge csb) begin
        rxbits  = 0;
        cmd     = 8'h00;
        idsr    = JEDEC_ID;
        active  = 1'b0;
        miso_oe = 1'b0;
    end
    always @(posedge csb) begin
        active  = 1'b0;
        miso_oe = 1'b0;
    end

    // Master drives the opcode MSB-first; sample it on the SCK rising edge.
    always @(posedge clk) if (!csb) begin
        if (rxbits < 8) begin
            cmd    = {cmd[6:0], (io0 === 1'b1) ? 1'b1 : 1'b0};
            rxbits = rxbits + 1;
            if (rxbits == 8 && cmd == 8'h9F) begin
                active = 1'b1;
                idsr   = JEDEC_ID;
            end
        end
    end

    // After the opcode, present each ID bit on the SCK falling edge so it
    // is stable for the master to sample on the following rising edge.
    always @(negedge clk) if (!csb && active) begin
        miso_oe = 1'b1;
        miso    = idsr[23];
        idsr    = {idsr[22:0], 1'b0};
    end
endmodule
