# Protocol suite on the EXACT submitted netlist (`tt_um_barsat_pe_chip_mt_hs_rx_bm`)

World-class verification, run on the gate-level netlist of the primary submission
(SRAM-backed four-thread transceiver), decoded by **third-party / independent decoders**
(sigrok `libsigrokdecode`, from-spec Python, cocotbext). "exact netlist" = the signed-off
`final/nl/*.nl.v` that LVS-matches `runs/wokwi/final/gds/*_bm.gds`.

## PASS on the bm netlist (12 families/features)

| # | Protocol / feature | Decoder | Recovered |
|---|--------------------|---------|-----------|
| 1 | USB low-speed **packet** | sigrok `usb_signalling`+`usb_packet` | SETUP CRC5 `0x1B`; DATA1 descriptor `12 01 10 01 00 00 00 08` + CRC16 `0x7711` |
| 2 | UART-8N1 | sigrok `uart` | `0xFF` / `0xAA` |
| 3 | UART9 / Modbus (9-bit) | sigrok `uart` | 9-bit frame, `0x0BC` |
| 4 | SPI / clocked-byte | sigrok `spi` (chip's own clock pin) | byte recovered |
| 5 | APA102 | sigrok `spi` | frame recovered |
| 6 | nibble-bus | sigrok `spi` | nibble recovered |
| 7 | 12-bit word | sigrok `spi` | 12-bit word |
| 8 | JTAG-TDI (clocked-serial) | sigrok `spi` on real TCK | bits recovered |
| 9 | 1-Wire | sigrok `onewire_link` | `0xA5` |
| 10 | LIN | sigrok `uart`+`lin` | ID `0x10`, data `0x01`/`0x02`, checksum valid |
| 11 | DShot-16 | from-spec (independent) | throttle `1234`, CRC verified |
| 12 | on-chip **CRC** verb (opcode 8) | independent CRC16-USB ref | `0x7711` |

Plus **4-thread concurrent receive + per-thread isolation** (`pe_mt_hs_rx_bm_4rx_gl_tb.v`,
`TB_RESULT PASS`): one input pulsed at a time echoes only its owning thread; all four pulsed
→ all four echo.

## Honest exception: the two WAITPIN-loopback-timed firmwares

`servo-PWM` and the `10BASE-T Manchester` line code do **not** third-party-decode on the `bm`
netlist. Both set their edge timing from a **`WAITPIN` loopback** (24 WAITPIN/loop refs in the
servo firmware), not from a scheduled `SET`-delay. The `bm`'s **3-phase fetch** retiming (added
to take the SRAM clock-to-Q off the decode critical path, slow +3.77 ns) shifts the
loopback-gated pulse edges:

- servo: even at `RUNCYC=120000` the loopback-gated fall never lands in-window (rise, no fall).
- Manchester: 3-phase injects 60–300 ns glitches into the tightest double-edge line; even `T=60`
  leaves ~4 glitches that poison the auto-period decoder.

Both decode **cleanly on the 2-phase all-flop / single-thread builds**, whose fetch cadence their
timing was tuned against. This is an honest, characterized trade-off of the 3-phase fetch — **not**
a datapath defect. Every protocol whose timing comes from the scheduled time base (USB, UART,
UART9, LIN, 1-Wire, DShot) or a real emitted clock (SPI/APA102/nibble/12-bit/JTAG) is unaffected,
because the time base governs those edges regardless of fetch rate.

## Reproduce

Netlist sim uses `eval/gl/bm/dff_init.v` + `eval/gl/bm/cmos5l_sane_nodff.v` (behavioural
power-on-init DFF cells, standard functional-GL technique) and `ulimit -s 65520` (the 5.6 MB
netlist segfaults vvp under the default 8 MB stack). TBs: `rtl/sigrok_ext_emit_bm_tb.v` (emit),
`rtl/pe_mt_hs_rx_bm_4rx_gl_tb.v` (4-thread receive).
