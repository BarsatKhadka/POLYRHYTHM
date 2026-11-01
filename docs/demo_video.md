# Demo video — script & storyboard (checklist H8)

Status: **script/storyboard ready; recording needs a screen + narrator (human step).**
Target: under 5 minutes. Everything referenced below already exists and runs, so the
recording is a capture of real commands, not a mock-up.

## Shot list (≈4:40)

| # | Time | On screen | Narration (1–2 lines) | Source artifact |
|---|------|-----------|-----------------------|-----------------|
| 1 | 0:00–0:25 | Title + the one idea: "timing is data" diagram | "A protocol is just a schedule of pin edges. PE-Chip computes *appointments* and a time-ordered queue fires them — so a new protocol is new firmware, not new silicon." | `paper/pe_chip.pdf` §1 |
| 2 | 0:25–1:10 | Terminal: `dune exec ./test/breadth/…`, `breadth2/3/4` scrolling PASS | "41 protocols across six signalling families, each generated from one 8-verb ISA and checked by an independent oracle." | `test/breadth*` |
| 3 | 1:10–1:55 | `dune exec ./test/a8emu` then `iverilog … pe_soc_mt_tb` — UART+SPI+I²C decode together | "Hardware threads share one queue; here three protocols run at once, each decoded on its own pins." | `rtl/pe_soc_mt_tb.v`, `test/a8emu` |
| 4 | 1:55–2:35 | `python3 formal/noninterference_z3.py` printing PROVEN | "And it's provable: a z3 self-composition shows one thread's pins can't be changed by any program another thread runs." | `formal/noninterference_z3.py` |
| 5 | 2:35–3:15 | `dune exec ./test/a3emu` + `pe_soc_a3_tb` recovering a UART byte | "Input appointments make the chip *listen* too — a UART receiver is just SAMPLE/TSTAMP appointments, no protocol logic." | `test/a3emu`, `rtl/pe_soc_a3_tb.v` |
| 6 | 3:15–3:45 | `open web/index.html` — type a program, see waveform + certificate | "The browser playground runs the real emulator compiled to JS: write firmware, see the waveform and the schedulability certificate." | `web/` (D7) |
| 7 | 3:45–4:20 | The verification dashboard + the green TT CI run (gds/precheck/gl_test) | "Every claim is backed by a command: proofs, differential fuzzing, mutation, and a clean Tiny Tapeout GDS sign-off on IHP 130 nm." | `docs/verification_dashboard.md`, CI |
| 8 | 4:20–4:40 | Honest-limits slide | "Simulation sign-off, not fab; USB/Ethernet are sim + Pmod-drafted; the line-rate ceiling is documented." | `paper` §Honest limits |

## Recording notes
- Pre-run shots 2–5 so the terminal output is ready (no live waiting on the dashboard/CI).
- A `tools/record/demo.sh` that runs shots 2–5 back-to-back in one terminal would make
  the capture one take (not yet written; trivial follow-on).
- Export ≤1080p, hard-cut between shots; narration from this table.

## Honest scope
This is the **script**; the ≤5-minute video itself is not recorded here (no screen/
narrator in this environment). Blind-trial (D3) and Linux enumeration/ping (H3/H4)
footage is intentionally omitted — those depend on items not finished (a separate
team / a Linux host); shot 5 shows on-chip *receive* in sim instead, which is done.
