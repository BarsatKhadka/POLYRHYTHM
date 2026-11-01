# Silicon bring-up plan (H6)

The exact first-power-on test sequence for fabricated PE-Chip parts. The design is
**simulation sign-off only** (IHP CMOS5L, no silicon back), so this plan exists for two
reasons: (1) if parts ever arrive, this is the step-by-step procedure; (2) every step is
written so it **runs today against the simulated chip**, which pre-validates the sequence
and makes each step a standing regression rather than a hope.

Two organizer facts shape the whole plan (ROADMAP "How to use this plan", Constraints):

- **Flops power up X, not 0.** Nothing may be assumed about initial state. `rst_n` is
  active-low and must drive the design to a known state from any initial flop values.
- **State is lost on deselect.** The design loses state when deselected, so **reset and
  reload are first-class** — every protocol run begins with reset + reload, never with an
  assumption of retained program memory.

Host interface (from `src/pe_soc.v`, how-to-test in `docs/info.md`):

| pin | name | role |
|---|---|---|
| `ui[0]` | `host_sck` | host SPI clock (loader samples MOSI on its rising edge, synchronized) |
| `ui[1]` | `host_mosi` | host SPI data, 32-bit words MSB-first |
| `ui[2]` | `host_cs_n` | host chip-select, active low (load only when low **and** `run=0`) |
| `ui[3]` | `run` | 0 = load mode, 1 = run mode |
| `uo[0..7]` | — | protocol output (`pins[7:0]`) |
| `uio[0..7]` | — | protocol output (`pins[15:8]`, `uio_oe = 8'hFF`, all driving) |
| `rst_n` | — | active-low reset; `clk` is the single TT clock (50 MHz target) |

Load protocol (info.md "How to test"): hold `rst_n` low a few clocks with `host_cs_n`
high; with `run=0` pull `host_cs_n` low and clock 32-bit words MSB-first on each
`host_sck` rising edge (each word auto-increments the program-memory write address);
raise `host_cs_n`; then raise `run` to execute.

## Status legend

- **PASSES IN SIM TODAY** — a named testbench exercises exactly this step now.
- **PARTIAL** — a weaker form runs today; the full step awaits a listed feature.
- **AWAITS FEATURE** — depends on a checklist item not yet built; stimulus/observation
  are specified so the step is ready the moment the feature lands.

---

## Step 0 — Power, clock, reset sanity

Because flops power up X and state is lost on deselect, the very first thing to establish
is that `rst_n` forces a known state from an arbitrary initial state, and that the clock
is live.

- **Stimulus:** Apply power. Drive `host_cs_n = 1`, `run = 0`, `host_sck = 0`. Hold
  `rst_n = 0` for ≥ a few `clk` cycles, then release `rst_n = 1`.
- **Expected observation:** After reset release and before any program is loaded, the time
  base is not started (`started = 0`), so no appointment fires; outputs sit at the
  post-reset value (`pins <= 0` under `seq_clear`, i.e. `uo = 0x00`, `uio = 0x00`,
  `uio_oe = 0xFF`). On a real part, confirm `clk` toggling and stable supply first.
- **Pass criterion:** From any initial state, after `rst_n` is pulsed low the outputs are
  the defined post-reset values and remain stable (no spurious firing) until a program is
  loaded and `run` is asserted.
- **Status:** **PARTIAL.** Reset-to-known-state is exercised by the chip testbenches
  (`rtl/pe_soc_tb.v`, `rtl/pe_soc_reprog_tb.v`, `test/` cocotb) which all begin with a
  reset and observe correct behaviour afterward. The *rigorous* form — a formal proof from
  **fully symbolic** initial flops plus an X-propagation sim — is checklist **A7/E3**
  (ROADMAP: "no symbolic-init reset proof" yet; flop memory powers up X until loaded).
  Until A7/E3 land, treat power-up-X as the dominant bring-up risk and reset generously.

## Step 1 — Host-port loader check (load → read back)

Confirm the SPI host loader writes program memory correctly, before trusting any run.

- **Stimulus:** With `run = 0`, pull `host_cs_n` low; clock a **known** program in as
  32-bit words MSB-first on `host_sck` rising edges (the built-in UART-`0x55` image is the
  reference program); raise `host_cs_n`.
- **Expected observation:** Each 32-bit word lands at the next auto-incrementing
  `load_addr` (see `src/pe_soc.v`: `cnt==31 → wr`, `load_addr <= load_addr + 1`).
  Verification by **observed output** (preferred today): proceed to Step 2/3 and confirm
  the loaded program produces its known waveform — a correct waveform proves the bytes
  landed. Verification by **checksum readback** (preferred for silicon): read back a
  loader/program checksum over the host port and compare to the host-computed value.
- **Pass criterion:** The loaded image reproduces its known waveform (today), and/or the
  readback checksum equals the expected value (future).
- **Status:** **PARTIAL.** Load-then-run is proven in sim today — `test/` cocotb and
  `rtl/pe_soc_tb.v` load the program over the SPI host port and the chip then emits the
  correct waveform (evidence.md "Tiny Tapeout submission", "COMPLETE CHIP — GDS"). What is
  **AWAITS FEATURE** is direct **checksum readback**: there is no host-readable receive
  path yet (checklist **A4** RX FIFO / **H1** "verify by checksum readback"). Until A4/H1,
  loader correctness is confirmed indirectly via the waveform (Steps 2–3).

## Step 2 — Minimal known-waveform ("blink") firmware

The smallest possible functional run: one program, one output pin, a waveform a scope can
read at a glance. This is the hardware analogue of "blink an LED."

- **Stimulus:** Reset (Step 0). Load the UART-`0x55` reference image (Step 1). Raise
  `run = 1`.
- **Expected observation:** `uo[0]` (TX) transmits the byte `0x55` at the programmed bit
  period — a clean, regularly spaced square-ish pattern (alternating `0x55`) that is
  trivially recognizable on a scope or logic analyzer, with the time base firing each
  appointment at its deadline.
- **Pass criterion:** `uo[0]` shows the `0x55` bit pattern at the expected bit period; the
  sticky `late` flag is not set (no overdue firing).
- **Status:** **PASSES IN SIM TODAY.** `make -C test` (cocotb/icarus) loads the program
  over SPI, runs, and an **independent** UART receiver decodes `0x55`; the behavioural
  end-to-end sim `iverilog … src/pe_soc.v rtl/sram_behav_sim.v rtl/pe_soc_tb.v` also emits
  UART `0x55` (`TB_RESULT PASS`). See evidence.md.

## Step 3 — BIST: loopback emit → recognize (checklist B6)

Self-test with no external instrument: one context emits a protocol, another recognizes it
over looped-back pins, and the chip reports pass/fail — ideally over the host port.

- **Stimulus:** Reset. Load a BIST image that emits a known payload on an output pin and
  recognizes it on a looped-back input. On a real board, physically loop the emit pin to a
  read pin; in sim, the testbench wires them. Raise `run`.
- **Expected observation:** The recognizer recovers the emitted payload; a pass/fail result
  is reported (over the host port once A4 exists, otherwise on a status pin).
- **Pass criterion:** Recovered payload == emitted payload for ≥5 protocols, and an
  **injected fault is caught** (BIST is discriminating, not vacuous).
- **Status:** **PARTIAL.** The pieces are proven in sim: the provably-inverse emit/recognize
  pair is checked exhaustively over 69,136 payloads (`test/bidir`), the chip's own datapath
  **recognizes** an externally-clocked SPI byte through the real sequencer
  (`test/recognize`, `test/execsim`), and oracle fault-injection kills 17/17 corrupting
  faults (`test/mutation`). What **AWAITS FEATURE** is the single on-chip emit→loopback→
  recognize→report flow with a host-readable verdict — checklist **B6**, which needs
  hardware threads (**A8**) and the host RX path (**A4**). Until then, BIST is demonstrated
  as separate emulator/RTL steps rather than one on-chip self-test.

## Step 4 — Core protocols against a logic analyzer / peer (UART, SPI, I2C)

Drive each core protocol out of the bidirectional protocol port and confirm against an
independent instrument or a real peer device.

For each protocol: Reset → load that protocol's image → `run` → capture.

- **UART.** *Stimulus:* load a UART TX image at a standard baud. *Observation:* a logic
  analyzer / UART receiver decodes the transmitted byte(s) at the programmed baud.
  *Pass:* decoded bytes match, no framing errors.
- **SPI.** *Stimulus:* load an SPI controller image (mode, bit order, word size as
  programmed), wire SCLK/MOSI/CS to an analyzer or peer. *Observation:* analyzer decodes
  the transmitted word. *Pass:* decoded word matches at the programmed mode.
- **I2C.** *Stimulus:* load an I2C controller image; use the bidirectional pins open-drain
  (hold `uio_out=0`, toggle `uio_oe`) with a pull-up on the board. *Observation:* analyzer
  decodes START, address, ACK/NACK, data. *Pass:* a peer/analyzer decodes the transaction;
  ACK/NACK branch behaves per the live bus.
- **Pass criterion (all):** an **independent** decoder (logic analyzer or peer device, not
  the generator) recovers the transaction; `late` not set.
- **Status:** **PARTIAL.** Emission of UART, SPI and I2C is proven in the emulator and
  decoded by independent oracles today (`test/emu/emu_demo`: UART `0x55`, SPI `0xB4`,
  I2C addr `0x48` START+addr), and reactive I2C (clock-stretch +60 cycles, ACK/NACK branch)
  is covered in `test/execsim`. The **full standard matrices + target roles** against
  third-party bus models are checklist **C1/C2/C3** and **E11/E12** (cocotb bus models,
  sigrok decode), not yet in CI. On real silicon, the open-drain rise-time / pad-delay
  behaviour (uncharacterized pads, checklist **E14/E22**) is the dominant unknown — sweep
  it per Step-4 captures.

## Step 5 — Reload-a-different-protocol check

The flexibility claim on silicon: the **same chip, no RTL change**, runs one protocol, is
stopped and reloaded, and runs a different one.

- **Stimulus:** Reset → load firmware A → `run` (capture) → drop `run` (and/or deselect) →
  reset/reload firmware B → `run` (capture). This exercises the first-class
  load → run → stop → reload → run cycle.
- **Expected observation:** The emitted output follows the loaded program each time — e.g.
  UART `0x55` then UART `0xA5` — with no change to the hardware between runs.
- **Pass criterion:** Each run produces the waveform of its loaded program; the second run
  is unaffected by the first (state was cleared on reload).
- **Status:** **PASSES IN SIM TODAY.** `rtl/pe_soc_reprog_tb.v` does exactly this:
  `iverilog -DSIM rtl/pe_soc_reprog_tb.v src/pe_soc.v src/sequencer.v src/pifo.v
  src/prog_mem_flop.v; vvp` loads one firmware, runs, stops, reloads a different firmware,
  and runs again — output follows the program each time (**`0x55` then `0xA5`**,
  `TB_RESULT PASS`). See evidence.md "Reprogrammable at the chip level".

---

## Summary: what is pre-validated vs. what awaits features

| Step | Pre-validated in sim today | Testbench / evidence | Awaits |
|---|---|---|---|
| 0 Power/clock/reset | Reset-to-known-state after `rst_n` | `rtl/pe_soc_tb.v`, `test/` cocotb | Symbolic-init reset proof + X-prop sim (A7/E3) |
| 1 Loader check | Load→run proves bytes landed (indirect) | `test/` cocotb, `rtl/pe_soc_tb.v` | Direct checksum readback (A4/H1) |
| 2 Known waveform | UART `0x55` end-to-end over SPI load | `make -C test`, `rtl/pe_soc_tb.v` | — |
| 3 BIST loopback | Inverse pair + on-datapath recognizer + fault kill (as parts) | `test/bidir`, `test/recognize`, `test/execsim`, `test/mutation` | One on-chip emit→recognize→report (B6, needs A4/A8) |
| 4 Core protocols | Emit + independent-oracle decode; reactive I2C | `test/emu/emu_demo`, `test/execsim` | Full matrices, target roles, third-party models (C1–C3, E11/E12, E14/E22) |
| 5 Reload different protocol | Same chip, `0x55`→`0xA5` | `rtl/pe_soc_reprog_tb.v` | — |

Bring-up discipline, restated: **reset generously and reload every time** (power-up X and
deselect both destroy state), and **trust only an independent observer** (logic analyzer,
peer device, or an oracle written apart from the generator) for every pass/fail call —
nothing is "working" because the design emitted it.
