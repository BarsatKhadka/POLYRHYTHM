# PE-Chip — lint / CDC / X-propagation closure (A6, F4, A7, E3)

Closes four verification clauses on the **generated** RTL of
`tt_um_barsat_pe_chip` without touching `src/` or `lib/`. Everything here is
observation + external checking only.

| Clause | What it asserts                                                        | Status |
|--------|------------------------------------------------------------------------|--------|
| **A6** | No unsynchronized input clock-domain crossing                          | PASS   |
| **F4** | Lint-clean: 0 real violations                                          | PASS   |
| **A7** | Reset from any (X) state reaches the defined idle state                | PASS   |
| **E3** | No X on the outputs once firmware is loaded and running                | PASS   |

RTL under test (unmodified):
`src/pe_soc.v` (behavioral top), `src/sequencer.v`, `src/pifo.v`
(both Yosys-emitted netlists), `src/prog_mem_flop.v` (behavioral, no-reset
register-array program memory). Top module `tt_um_barsat_pe_chip`.

```sh
source /Users/barsat/PE-Chip/local-flow/env.sh   # yosys + verilator + iverilog
cd /Users/barsat/PE-Chip/formal/lint_xprop
./cdc_lint.sh      # A6 + F4
./xprop.sh         # A7 + E3
```

Both scripts exit 0 on success and print a `RESULT:` line.

---

## A6 + F4 — CDC + lint (`cdc_lint.sh`)

Two independent engines, both must pass.

### Engine 1 — Verilator `--lint-only -Wall`

```
verilator --lint-only -Wall --top-module tt_um_barsat_pe_chip \
    src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
```

Full `-Wall` census on this design:

| Class          | Count | Verdict | Reason (benign, generated-RTL artifact)                                                                                                   |
|----------------|-------|---------|-------------------------------------------------------------------------------------------------------------------------------------------|
| `UNUSEDSIGNAL` | 294   | waived  | Yosys leaves many dangling named intermediate nets in the flattened `sequencer`/`pifo` netlists. No function. Real top-level spares already have explicit `_unused = &{...}` sinks in `pe_soc.v`. |
| `WIDTHTRUNC`   | 13    | waived  | Yosys codegen idiom `assign x = ! vec` — logical-NOT of a vector (== reduce-nor). `x = (vec==0)` is exactly intended; 1-bit LHS is correct. |
| `CASEOVERLAP`  | 5     | waived  | Yosys one-hot **priority** mux emitted as `casez(...) // parallel_case`, written in priority order (first match wins). Overlap is the intended priority encoding (see `sequencer.v:662`, `pifo.v:1263`), not a real ambiguity. |
| `DECLFILENAME` | 2     | waived  | File name ≠ module name (`pe_soc.v`→`tt_um_barsat_pe_chip`, `prog_mem_flop.v`→`prog_mem`). Cosmetic.                                        |

**Benign-waiver list:** `-Wno-UNUSEDSIGNAL -Wno-WIDTHTRUNC -Wno-CASEOVERLAP
-Wno-DECLFILENAME`.

With those four waived, lint output is **empty — 0 real violations**. Crucially,
*no real-bug warning class appears at all*: no `UNOPTFLAT` (combinational loop),
`LATCH`/implicit latch, `MULTIDRIVEN`, `BLKSEQ` (blocking-in-seq), `IMPLICIT`,
`PINMISSING`, or `SELRANGE`. The script fails if any non-waived warning or error
is emitted, so the waiver set cannot hide a future real violation.

### Engine 2 — Yosys single-clock check

```
read_verilog <4 files>; hierarchy -top tt_um_barsat_pe_chip -check;
proc; flatten; opt -purge; check -assert; write_verilog _flat.v
```

- `check -assert` passes → no structural problems, **no inferred latches**.
- Cell census after `proc`: flops are `$dffe`/`$sdff`/`$sdffe` only — **all
  synchronous**, **no async set/reset** (`$adff`), **no `$dlatch`**. Two
  clocked memories (`prog_mem`, `rx_mem`).
- In the flattened netlist: **exactly one** `posedge` net — `clk` — drives all
  **132** flop processes; **zero** `negedge` flops; `clk` is a **primary input
  port**, so there is **no gated, generated, or derived clock**.

(Yosys prints one harmless `parallel_case` legacy-comment warning, saved to
`_yosys.err`; it is informational and does not affect the result.)

### CDC argument — no unsynchronized input crossing (A6)

The design is single-clock (`clk`). Asynchronous primary inputs enter only
through two-flop synchronizers before any decision flop:

- **Protocol pins** `{uio_in[7:0], ui_in[7:0]}` → `pin_s1` → `pin_s2`
  (`pe_soc.v:75-79`). `uio_in` has **exactly one** fan-out in the whole source —
  the `pin_s1` synchronizer feed (`cdc_lint.sh` greps and prints this). Every
  consumer that acts on a pin value — the sequencer's `WAITPIN`/`BRPIN`
  (`.pin_in(pin_s2)`), the A3 sample/edge-capture (`cur_lvl`, `rx_s`), the A11
  read-while-drive comparator (`uio_mismatch`), and the A4 read-back controls
  (`rx_rden`, `rdadv_sync`, `status_sel`) — reads `pin_s2`, never the raw pin.
  The 2-cycle latency is the documented input constant.
- **SPI host port** `ui_in[2:0]` (`sck`, `mosi`, `cs_n`) is a separate
  source-synchronous interface: its async clock `host_sck` is 2-FF synchronized
  via `sck_sync` (`pe_soc.v:24,33`), and `mosi`/`cs_n` are sampled **only** on
  the synchronized rising edge `sck_rise` (`pe_soc.v:29,35`) — textbook SPI
  slave, stable around the synchronized edge.
- **`run`** (`ui_in[3]`) is a quasi-static mode select (load vs run) held by the
  host across the mode switch, not a per-cycle data crossing.

So no path from an asynchronous input reaches a decision flop without passing a
two-flop synchronizer. **A6 PASS.**

---

## A7 + E3 — X-propagation / reset-from-any-state (`xprop.sh`, `xprop_tb.v`)

Compiled with Icarus Verilog **without `-DSIM`**, so every flop powers up at X
(iverilog default) — the chip starts in a completely unknown state — and the
no-reset flop program memory (`prog_mem_flop.v`) is X until the host writes it
(by design). The self-checking `xprop_tb.v` then runs three checks:

- **A7a — reset from X.** Before the first clock edge the probes confirm the
  poison is really present (`started=x`, `tb=xxxx…`, `pins=xxxx`,
  `any_valid=x`, program memory word0 = X). After `rst_n` is asserted for 10
  cycles, the control/datapath reaches the **defined idle state**:
  `started=0, tb=0, pins=0`, appointment queue empty (`any_valid=0`,
  `head_valid=0`), and `uo_out` defined. **PASS.**
- **E3 — no X after load.** Firmware (the proven UART-0x55 program from
  `test/test.py`, 64 words) is loaded over SPI in `run=0` (the **load-before-run
  discipline**), then `run=1`. A monitor samples `uo_out` on **every** run cycle
  and asserts no bit is x/z. Across the entire ~430 k-cycle run, **no X/Z ever
  appears on `uo_out`.** **PASS.**
- **A7b — correct output from an X start.** An independent UART receiver written
  from the spec (self-syncs to the start bit, samples 8 bits at the bit centres,
  `BIT=434`) decodes `uo_out[0]` and gets **0x55** — correct functional output
  despite the X power-up. **PASS.**

Verdict line: `XPROP RESULT: A7 + E3 PASS (errors=0)`.

### Honest scope

- `sequencer.v`/`pifo.v` are checked as the **generated netlists actually
  shipped** in `src/`, not the Hardcaml source — this is the RTL that hardens.
- The X-prop result shows the **documented load-before-run discipline**: the
  program memory is intentionally reset-less, so a fetch *before* loading is X
  by design (the TB confirms word0 is X pre-load). The guarantee is "outputs are
  fully defined once firmware is loaded and the chip is running," which is what
  E3 asserts — not "defined with an unloaded/garbage memory."
- A7a inspects representative control/datapath state (`started`, `tb`, `pins`,
  queue valid/empty) plus `uo_out`; it is a simulation reset-from-X
  demonstration, complementary to the SMT reset proof in
  `formal/reset_proof.sh` / `formal/*_z3.py`, not a full formal reachability
  proof of every flop.
- CDC is a structural/single-clock argument (one clock, 2-FF synchronizers on
  every async input), not a timing-driven STA metastability-MTBF analysis.

### Generated artifacts (safe to delete; regenerated by the scripts)

`_flat.v` (flattened netlist), `_yosys.err`, `_xprop.vvp`, `_xprop.log`,
`xprop_tb.fst`.
