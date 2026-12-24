# Multi-apply (zero-jitter) fire port — soundness + fire-path cost

Investigates upgrading the four-thread engine's **single** fire port (one pop/cycle →
bounded ≤QF=13-cycle cross-thread jitter) to a **multi-apply** port that applies, in one
cycle, the union of all due appointments whose owner-pin masks are disjoint across threads
→ **exactly zero** cross-thread jitter.

## 1. Soundness — PROVEN (z3)
`formal/zero_jitter_multiapply_z3.py` (run: `python3 formal/zero_jitter_multiapply_z3.py`):
- **[V] value isolation** PROVEN — with disjoint ownership masks, each thread's owned pins
  are a function of that thread's appointment only, for *any* other-thread due set.
- **[T] timing isolation** PROVEN — a thread's owned pins equal "that thread firing alone
  this cycle"; other threads being due the same cycle add **zero** delay. Jitter = 0.
- **[N] negative control** `sat` (non-vacuous) — drop disjointness (shared pin) and a
  foreign thread *can* change the pin: disjointness is load-bearing.

So zero-jitter concurrency is architecturally sound and **strictly stronger** than the
shipped single-port bounded-blocking (QF=13) guarantee.

## 2. Fire-path cost — measured (not estimated)
`fire_apply_ma.v` is the exact new combinational block the single-apply
`(pins&~m)|(v&m)` is replaced by: a priority-override union over the 16 sorted cells'
due-OUTPUT masks/values (higher cell index = later fire-time wins; due computed a cycle
ahead, so NOT on this path). Synthesized + STA'd standalone at the **slow** corner
(sg13cmos5l_slow_1p08V_125C):

| metric | single-apply | multi-apply block |
|---|---|---|
| worst comb. delay (slow, isolated) | ~0.15 ns (1 AOI) | **1.663 ns** (~12 levels, abc-balanced) |
| cell area | handful of gates | **6,260 µm²** |

Reproduce: `bash` the `synth_ma.ys` / `sta2.tcl` in this dir with the slow liberty.

## 3. Honest feasibility read (what still needs doing)
The multi-apply **logic** adds ~1.5 ns to the fire path. Against the measured baselines
(single-thread slow closed with +3.57 ns of a 20 ns period; the 4-thread *missed* 50 MHz by
−3.52 ns), that adder makes:
- **40 MHz (25 ns):** very likely to close — the baseline 4-thread has ~5 ns more headroom at
  25 ns than at 20 ns, comfortably absorbing ~1.5 ns.
- **50 MHz (20 ns):** unlikely on the 4-thread without further work — it already missed by 3.52 ns.

NOT yet done (the remaining confirmation, deliberately not rushed into unverified RTL):
(a) the full PIFO variant with a variable **prefix-pop** (multi-shift) + **per-cell precomputed
due** (16 key-compares registered off the fire path, mirroring the existing single `due`
trick); (b) integrating it into a `pe_soc_mt` variant; (c) a multi-corner PnR harden at 40/50
MHz. The prefix-pop shifter is additional next-state logic not in the 1.663 ns apply-path
number above. The soundness (§1) and the apply-path cost (§2) are the two things that can be
established rigorously without that integration, and they say: **zero-jitter is sound and the
fire-path adder is modest (~1.5 ns) — 40 MHz is the credible target, 50 MHz a stretch.**

## 4. REALIZED variant — functionally verified, but does NOT fit 6×4 (honest)
Built the full multi-apply as new files (frozen single-thread untouched — `git diff` empty on
src/pe_soc.v, src/pifo.v, src/pe_soc_mt.v):
- `rtl/pifo_ma.ml` → `src/pifo_ma.v`: sorted PIFO with per-cell **registered** `due` (16
  key-vs-`tb_next` compares off the fire path), variable **prefix-pop** (shift-by-k), and the
  union priority-override apply exposed as `fire_mask/fire_values/fire_oe_*`.
- `src/pe_soc_mt_ma.v`: the 4-thread SoC wired to pifo_ma (`fire = started & any_due`, union
  apply, plain free-slot backpressure).

**Functional: PASS.** `eval/multiapply/pifo_ma_unit_tb.v` — 4 disjoint appointments at key=5
ALL fire the SAME cycle (`any_due=1, fire_mask=000f`, all popped → `any_valid=0` next cycle):
exact zero jitter at the RTL level. `rtl/pe_soc_mt_ma_tb.v` — QUOTA, C9x4, C9b_ma all PASS
(no MT regression; UART 0x55 decoded). [C9b's `late` is issue-rate pressure via the
round-robin issue port, orthogonal to fire-port jitter.]

**Physical: does NOT fit 6×4.** Synth area **576,317 µm²** (~63% of the 916k die; baseline
4-thread is 445k/49%). LibreLane harden at CLOCK_PERIOD=25 (40 MHz) fails **detailed
placement (DPL-0036, routing congestion)** at BOTH PL_TARGET_DENSITY_PCT=60 and =78 — the
variable prefix-shifter + wide union fanout (1635 fanout + 233 slew violations needing
buffers) over-fill the tile. So routed timing closure could not be reached; this is an
area/congestion wall, not a timing-slack miss.

**Honest conclusion.** Zero-jitter concurrency is architecturally sound (z3) and
RTL-functionally real (unit test), but the full-16 multi-apply as implemented exceeds the
6×4 congestion budget. The **bounded-jitter single-port 4-thread** (routes clean, ≈42 MHz,
DRC/LVS-clean GDS) remains the fab-fitting concurrency design. Realizing zero-jitter in
silicon at 6×4 would need a cheaper multi-pop (an O(n log n) parallel-prefix compaction
network instead of the current O(n²) per-cell 17:1 shift mux), or an 8×4 tile — a clean,
scoped follow-on, not a rushed change to the proven design.
