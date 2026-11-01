# RTL coverage closure (E17, GL/RTL complement)

Line + toggle (+ branch + expression) **RTL coverage** on the generated,
committed netlists (`src/sequencer.v`, `src/pifo.v`, `src/pe_soc.v`,
`src/prog_mem_flop.v`), measured with **Verilator 5.044 `--coverage`**.

This is the RTL-side half of E17. The functional half (reference-model bins,
33/33) lives in `test/coverage/`. Together they close E17.

## Reproduce (from the repo root)

```bash
source local-flow/env.sh          # puts verilator 5.044 (nix) on PATH
bash test/rtlcov/run_cov.sh        # verilate --coverage --binary, run, annotate, summarise
```

Builds `test/rtlcov/cov_tb.v` + the four `src/*.v` into a `--binary --timing`
coverage simulator, runs it (~0.5 s, one pass, one `coverage.dat`), then
`verilator_coverage` merges, annotates (`annotated/`), and emits lcov
(`coverage.info`). The per-module table and the uncovered-point list are printed
by `summarize.py` and also written to `uncovered.txt`.

`run_cov.sh` builds with `-Wno-fatal -Wno-lint` and does **not** `set -e` around
the Verilator/sim steps, so the many WIDTH/UNUSED lint warnings Yosys-generated
netlists provoke never abort the coverage build.

## What the testbench exercises

`cov_tb.v` is self-contained (no cross-module hierarchical references, so it
compiles under `--binary`). It loads a sequence of small programs over the SPI
host port — same protocol as `rtl/pe_soc_setm_tb.v` / `rtl/pe_soc_wrap_tb.v` —
resetting between them, so one run accumulates coverage across the whole mix:

| prog | what it covers |
|------|----------------|
| 1  | LOAD · SET cfg0 (shift dir) · SET cfg1 (width) · SHIFT MSB- and LSB-first · SET HiZ |
| 2  | SETC c0+c1 · BRNZ c0+c1 (taken repeatedly + fall-through) · counter decrement |
| 3  | BRPIN level match (taken) + mismatch (fall-through), queue-empty sync path |
| 4  | WAITPIN stall (`now++` while waiting) then release on pin flip |
| 5  | SETM DRIVE + SETM HiZ + later-wins overlap (A2 atomic masked write) |
| 6  | fill the 16-slot PIFO past full → `free_found=0` stall + drain/recover |
| 7  | 20 appointments at keys 0,65535,… → wrap-safe `due` compare, late/overdue fire, time base past 2^20 |
| 8  | undefined opcodes (0x8, 0xF) → decoder default branch + `instr[31]` toggle |
| 9/10 | MSB-first SHIFT swept across frame widths 1..32 → every bit-select arm of the shift mux |
| 11 | SETM full 0xFFFF mask, chain bit, reserved drive modes 01/11, HiZ-then-DRIVE on every uio_oe bit |
| 12 | BRPIN to target ≥256 → `pc[8]` top-bit toggle |
| burst | wiggle every `ui_in`/`uio_in` input net + `ena` so observe-only input bits toggle |

## Results (real numbers, `run_cov.sh` output)

```
module             line%        toggle%        branch%       expr%
------------------------------------------------------------------
sequencer    100.0 (59/59)   93.3 (319/342)  100.0 (322/322)    -
pifo         100.0 (131/131) 84.0 (237/282)  100.0 (502/502)    -
pe_soc       100.0 (3/3)     91.4 (978/1070) 100.0 (30/30)   100.0 (7/7)
prog_mem     100.0 (3/3)    100.0 (164/164)  100.0 (4/4)        -
------------------------------------------------------------------
TOTAL(RTL)   100.0 (196/196) 91.4 (1698/1858) 100.0 (858/858) 100.0 (7/7)
```

- **Line: 100 %** (196/196) on all four modules.
- **Branch: 100 %** (858/858), **Expression: 100 %** (7/7).
- **Toggle: 91.4 %** (1698/1858). The 160 uncovered toggle transitions are
  **all** accounted for below — none is "missing stimulus we gave up on"; each
  is structurally unreachable in a bounded directed simulation, and is waived in
  writing per STANDARD.md §6 (honest verification). We do **not** claim 100 %
  toggle; the real figure is 91.4 % and the gap is itemised.

## Toggle waivers (160 points — every uncovered transition)

**W1 — time-base upper bits (146 points).**
`now[31:22]`, `seq_now[31:22]`, `ins_key[31:22]` (×sequencer/pe_soc/pifo),
`tb[31:21]`, `head_key[31:21]` (×pe_soc/pifo). The schedule time, the PIFO keys
and the hardware time base are 32-bit counters; prog7 drives them past 2^20
(≈1.31 M ticks, so bits 0..20/21 toggle), but bits [31:21] require 2 M – 2 G
ticks **within a single run** to assert — impractical in directed simulation.
The wrap-safe signed "due" comparator that consumes these bits (`due = ~tb_diff[31]`)
is instead **exhaustively proven over the full 2^31 horizon** in
`formal/wrap_safe_time_z3.py` (see `docs/wrap_safe_time.md`), which is a stronger
guarantee than any finite toggle run.

**W2 — `load_addr[8:6]` (6 points).**
The program memory is 64 words (`prog_mem_flop.v`, `AW=6`); the SPI loader's
9-bit `load_addr` only uses its low 6 bits, and `addr[8:6]` is reduced into
`prog_mem`'s `_unused` net. The upper three counter bits never affect any
read/write and are only reachable by loading >64 words into a 64-word memory —
dead for the frozen Track-1 memory.

**W3 — `cnt[5]` (2 points).**
The SPI shift-in bit counter (`pe_soc.v`) counts 0..31 and wraps at 32
(`cnt==31 → cnt<=0`); bit 5 (value 32) is never asserted by construction.

**W4 — constant tie nets `gnd`/`vdd` (6 points).**
`sequencer.v:466/467` and `pifo.v:731/732` are the Yosys-emitted tie-0 / tie-1
nets. They are constants and cannot toggle by construction.

146 + 6 + 2 + 6 = **160 waived = exactly the uncovered toggle count** (1858 − 1698).

## Artifacts

- `work/coverage.dat` — raw Verilator coverage (regenerated each run).
- `annotated/` — per-file source annotated with per-line/point hit counts.
- `coverage.info` — lcov-format info (for external coverage viewers).
- `uncovered.txt` — per-module table + the full uncovered line/toggle list.
- `summarize.py` — parses `coverage.dat` into the per-module %/uncovered list.
