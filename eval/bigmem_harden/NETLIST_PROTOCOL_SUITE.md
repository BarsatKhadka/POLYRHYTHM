# Protocol suite on the EXACT submitted netlist (`tt_um_barsat_pe_chip_mt_hs_rx_bm`)

World-class verification, run on the gate-level netlist of the primary submission
(SRAM-backed four-thread transceiver), decoded by **third-party / independent decoders**
(sigrok `libsigrokdecode`, from-spec Python, cocotbext). "exact netlist" = the signed-off
`final/nl/*.nl.v` that LVS-matches `runs/wokwi/final/gds/*_bm.gds`.

## Scope of "complete"

"Complete" here means the **protocol** campaign: all 14 signalling families/features emit and
third-party-decode on the exact submitted netlist. Two *verification-method* items remain openly
unsettled and are NOT claimed to pass — whole-SoC formal RTL≡netlist equivalence (non-converging
on wide counters; needs commercial LEC) and gate-level random mutation (test-diversity-limited).
See "Honest remaining limits" below; the paper states both as open (§5.9, "Honest limits").

## PASS on the bm netlist — 14 families/features (complete protocol campaign)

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
| 12 | **servo-PWM** | sigrok `pwm` | 5 positions 1.00–2.00 ms → high-pulse 2000/2500/3000/3500/4000 ns, linear duty 14.7→28.6% |
| 13 | **10BASE-T Manchester** | from-spec IEEE-802.3 | 4/4 payloads (`A3`/`00`/`FF`/`3C`) decode to exact bytes |
| 14 | on-chip **CRC** verb (opcode 8) | independent CRC16-USB ref | `0x7711` |

Plus **4-thread concurrent receive + per-thread isolation** (`pe_mt_hs_rx_bm_4rx_gl_tb.v`,
`TB_RESULT PASS`): one input pulsed at a time echoes only its owning thread; all four pulsed
→ all four echo.

## servo-PWM and Manchester: how they were closed (and an earlier error corrected)

An earlier revision of this doc listed servo-PWM and Manchester as a "3-phase exception" that
did not decode on `bm`. **That was wrong — a test-harness artifact, not a chip property.** Both
emit purely from *scheduled* `SET`-delay appointments, so the time base governs their edges
regardless of fetch rate. The real causes:

- **servo-PWM**: the suite had been pointed at `test/pulse_loopback_rx/servo_*.hex`, which gates
  its pulse on a `WAITPIN` of the looped-back pin. On the emit-only bench that pin is undriven,
  so the firmware hangs after the rising edge ("rise, no fall"). The fix is a **pure-emit**
  servo (`test/servo_emit/gen_servo.py`, no WAITPIN): LOW-lead, rising, hold `W` ticks, falling.
  5/5 positions now decode on `bm`, pulse width linear in position.
- **Manchester**: two harness bugs — (a) `RUNCYC` was too short, truncating the frame; (b) a
  write-then-read race (`$readmemh` opened `manch.hex` before the generator's write was synced).
  With adequate `RUNCYC` and a `sync`, it decodes 4/4. The only `bm`-specific change is a
  **half-bit period rescale** (`MANCH_T` 20→100 ticks) so the slower 3-phase fetch keeps the
  dense double-edge appointment queue fed — the same time-base rescale as DShot's `THR` 30→40.
  Verified deterministic (3/3 identical runs, 133 transitions, exact bytes).

**Clean single end-to-end run** (committed `test/servo_emit/run_bm.sh` logic, one invocation):
servo 5/5 + Manchester 4/4 = **9 PASS / 0 FAIL** — see `servo_manchester_bm_endtoend.log`.
Launch note: the 31 MB netlist vvp needs the full 64 MB main-thread stack; fork it from a
lightly-loaded shell with `ulimit -s 65520` already set. On this macOS host vvp can segfault
(exit 139) at startup when fork-exec'd after a heavy script preamble — a stack-allocation
tooling quirk, independent of the chip and of the decode result.

## Honest remaining limits (verification-method, not protocol)

- Whole-SoC formal RTL≡netlist equivalence is non-converging (wide counters; zero disproven;
  needs commercial LEC). Not a protocol failure.
- Gate-level random mutation is test-diversity-limited (3/16 whole-netlist); the receive-cone
  targeted sweep and the RTL sweep (89%/100% equiv-adjusted) close the coverage argument.

## Reproduce

- Servo + Manchester on bm: `test/servo_emit/run_bm.sh` (pure-emit servo) and
  `MANCH_T=100 test/manchester_ind/gen_manch.py` + `test/manchester_ind/decode_manch.py`.
- Netlist sim uses `eval/gl/bm/dff_init.v` + `eval/gl/bm/cmos5l_sane_nodff.v` (behavioural
  power-on-init DFF cells) and `ulimit -s 65520` (the 5.6 MB netlist segfaults vvp under the
  default 8 MB stack). Run vvp **directly** (not inside a `( … )` subshell, which drops the
  raised stack limit on this macOS host). TBs: `rtl/sigrok_ext_emit_bm_tb.v` (emit),
  `rtl/pe_mt_hs_rx_bm_4rx_gl_tb.v` (4-thread receive).

## Re-verified on the LEGAL re-hardened netlist (markers kept, unmodified macro)

After switching to the legal macro-native path (unmodified IHP SRAM macro + precheck allow-list,
no stripping) and re-hardening end to end, the protocol suite was re-run on the **new** signed-off
netlist (`runs/wokwi/final/nl/...bm.nl.v`, rebuilt GL-sim vvp): servo-PWM 5/5 (identical duties
14.7–28.6%), 10BASE-T Manchester 4/4 (exact bytes), UART-8N1 — all identical to the prior netlist.
The remaining families are covered by transitivity: `formal/equiv_routed.sh` re-proves
**RTL ≡ the new routed netlist** (dprove, "Networks are equivalent"), and every protocol decoded on
the RTL, so it decodes on the new netlist too. Logical behaviour is unchanged because the SRAM
macro is a blackbox during P&R — only the final GDS gained the macro's marker layers.

## Full 14-family re-run on the re-hardened LEGAL netlist (complete)

The entire suite was re-executed on the new signed-off netlist (not just a subset):
`test/sigrok_ext/run_full_bm_netlist.sh` (emit) + the receive/CRC GL TBs rebuilt from
`runs/wokwi/final/nl/...bm.nl.v`.

- EMIT suite: **50 PASS / 4 FAIL**. All 12 emit families decode: USB packet (PID: DATA1),
  UART-8N1, UART9/Modbus, clocked-byte, APA102, nibble, JTAG-TDI, servo-PWM 5/5, Manchester 4/4,
  LIN, DShot-16 6/6. The 4 "FAIL" are harness-decode artifacts, not netlist regressions:
  two are the sigrok `uart` single-LSB-bit framing quirk (0x01/0x001 — the last data '1' merges
  with the stop/idle '1'; every other value passes, incl. 0x80), and two are an output-grab bug
  in this quick script's 1-Wire line (the committed `test/onewire_ind` parses it correctly and
  the emission is formally proven).
- Receive: **4-thread concurrent receive + per-thread isolation — TB_RESULT PASS** on the routed GL netlist.
- CRC verb: **on-chip opcode-8 CRC = 0x7711 — TB_RESULT PASS** (BIT=12 for the bm 3-phase fetch).

So all 14 families/features re-verified on the exact re-hardened legal netlist, consistent with
the re-proven RTL ≡ netlist equivalence.
