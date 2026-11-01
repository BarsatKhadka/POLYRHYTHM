# PE-Chip host driver (H1)

A TinyTapeout-SDK-style **host driver** that selects, resets, loads firmware over
SPI, runs, reads back RX/telemetry, and reprograms after deselect — talking to
the chip **only through its pins** — plus a **pin-level bridge** so the *same*
host code runs against the Verilated DUT, reproducibly, from one command.

## Run

```sh
source local-flow/env.sh      # puts verilator 5.x on PATH
bash host/run_host.sh         # builds the bridge, runs the scenario, prints PASS/FAIL
```

Expected tail:

```
  [A] RX read-back = ['0xa500', '0x500', '0xa000'] (expected ['0xa500', '0x500', '0xa000'])
  [B] uo_out = 0x3c (expected 0x3c)
PASS: load -> run -> read (RX telemetry) -> reload-after-deselect -> run -> observe
HOST RESULT: PASS
```

## Pieces

| file | role |
|------|------|
| `pe_host.py` | host driver: `PinBridge` (abstract pin interface) + `PeHost` (`reset`, `select`/`deselect`, `load_firmware`, `run`, `read_rx`, `observe_output`, `reload`) |
| `vbridge.cpp` | pin-level bridge: a thin Verilator `--cc --exe` shim exposing the DUT pins over a stdio line protocol — **no host/protocol logic** |
| `scenario.py` | the end-to-end scenario + instruction encoders and assertions |
| `run_host.sh` | builds + runs everything from the repo root, prints PASS/FAIL |

### How the bridge works

`vbridge.cpp` instantiates the Verilated `tt_um_barsat_pe_chip` and runs a loop:
each line on stdin sets the input pins (`ui_in`, `uio_in`, `rst_n`, `ena`), pulses
**one** clock posedge, and prints the output pins (`uo_out`, `uio_out`, `uio_oe`).
That is the entire DUT-side contract: *set inputs → step clock → get outputs*.
All chip-specific host behaviour (SPI bit-banging, the RX read/advance handshake,
reprogramming) lives in `pe_host.py` and drives the chip purely through that pin
window — so swapping `PinBridge` for a real demo-board back-end leaves every
`PeHost` operation unchanged.

Built with `src/pe_soc.v` + `src/sequencer.v` + `src/pifo.v` +
`src/prog_mem_flop.v` (the Track-1 flop program memory), `+define+SIM`.

### What the scenario proves (load → run → read → reload)

1. **Firmware A — RX / telemetry read-back.** The program releases the `uio`
   input byte to HiZ (`SETM HIZ`, so the chip stops driving it and the host
   drives it like a real external line), then takes three `SAMPLE` appointments
   of the statically-held input byte `0xA5` through masks `0xFF00 / 0x0F00 /
   0xF000`. The host runs, then reads the RX FIFO back over the **A4 parallel
   port** (`ui_in[4]`=read-enable, `ui_in[5]`=advance) and asserts the three
   captured words `0xA500, 0x0500, 0xA000`. This exercises the real telemetry
   read path and the pop/advance handshake.
2. **Firmware B — reprogram after deselect.** The host deselects, drops to load
   mode (which clears the engine and, via a reset pulse, the load address),
   reselects, loads a *different* program (four `SET` appointments driving
   `uo_out` to `0x3C`), deselects, runs, and asserts the new output byte on the
   pins — a clearly different behaviour, proving load→run→read→reload end to end.

Instruction encodings match the committed RTL testbenches: the `SETM`-family
ops (`SAMPLE`/`SETM HIZ`) from `rtl/pe_soc_a3_tb.v` and the `SET`/`SETC`/`BRNZ`
ops from `rtl/pe_soc_wrap_tb.v`.

## Honest scope — program-checksum read-back gap

The current RTL has **no program-memory read-back port**: the host cannot read
the loaded instruction words back and checksum them. So load is verified **by
behaviour** — run the program and check the outputs / RX captures — not by
reading the program image back. Adding a read-only program-memory port (or a
loader-side rolling CRC exposed on the pins) so the host can verify the loaded
image by checksum is an RTL follow-on, not part of this host-side item. The
RX/telemetry read-back (`ui_in[4]`/`[5]`) **does** exist and is used here.
