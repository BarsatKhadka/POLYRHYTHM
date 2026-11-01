// vbridge.cpp -- pin-level bridge between the Python host driver and the
// Verilated PE-Chip DUT (tt_um_barsat_pe_chip).
//
// This file is DUT-side plumbing ONLY. It contains no protocol/host logic:
// it just exposes the chip's pins over a tiny line protocol on stdin/stdout so
// the host (host/pe_host.py) can bit-bang them exactly as it would on a real
// TinyTapeout demo board. One command == set all inputs, pulse ONE clock
// posedge, print all outputs. Everything else (SPI load, run, RX read-back,
// reload) lives in the host, over these pins.
//
// Line protocol:
//   stdin : "<ui_in> <uio_in> <rst_n> <ena>\n"   (decimal; ena optional, dflt 1)
//           "q\n"  -> quit
//   stdout: "<uo_out> <uio_out> <uio_oe>\n"       (decimal, after the edge)
//
// SPDX-License-Identifier: Apache-2.0
#include "Vtt_um_barsat_pe_chip.h"
#include "verilated.h"
#include <cstdio>

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vtt_um_barsat_pe_chip* dut = new Vtt_um_barsat_pe_chip;

    // power-on: inputs low, chip in reset, clock low
    dut->ui_in  = 0;
    dut->uio_in = 0;
    dut->rst_n  = 0;
    dut->ena    = 1;
    dut->clk    = 0;
    dut->eval();

    char line[256];
    while (fgets(line, sizeof(line), stdin)) {
        if (line[0] == 'q' || line[0] == 'Q') break;
        unsigned ui = 0, uio = 0, rstn = 0, ena = 1;
        int n = sscanf(line, "%u %u %u %u", &ui, &uio, &rstn, &ena);
        if (n < 3) continue;                 // ignore malformed lines

        dut->ui_in  = (unsigned char)(ui  & 0xFF);
        dut->uio_in = (unsigned char)(uio & 0xFF);
        dut->rst_n  = (unsigned char)(rstn & 1);
        dut->ena    = (unsigned char)(ena  & 1);

        // one full clock cycle: settle combinational, rising edge, settle again
        dut->clk = 0; dut->eval();
        dut->clk = 1; dut->eval();
        dut->clk = 0; dut->eval();

        printf("%u %u %u\n",
               (unsigned)dut->uo_out,
               (unsigned)dut->uio_out,
               (unsigned)dut->uio_oe);
        fflush(stdout);
    }

    dut->final();
    delete dut;
    return 0;
}
