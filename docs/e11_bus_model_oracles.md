# E11 — Third-party bus-model oracles (cocotbext UART / SPI / I2C)

**Goal (checklist E11).** Every protocol the chip emits should be confirmed by
≥2 independent decoders, at least one written *outside* the team. We attach
public `cocotbext-*` packages to the **real RTL** (`src/pe_soc.v`, instantiated
unmodified) under cocotb + Icarus, so each decoder knows nothing about our
clock, program or encoding and agrees only on the wire.

All three harnesses live in `test/cocotbext/` and mirror one structure: reset →
bit-bang a program into on-chip program memory over the SPI host loader
(`ui_in[0]=sck, [1]=mosi, [2]=cs_n, [3]=run`) → run → an external model
drives/decodes the chip's protocol pins. The DUT is never edited; thin `tb*.v`
wrappers only add passive taps (and, for I2C, a bus model).

## Status

| Protocol | 1st oracle (in-repo)   | 2nd oracle (outside the team)        | State |
|----------|------------------------|--------------------------------------|-------|
| UART     | `test/test.py` receiver| `cocotbext-uart` `UartSink`          | ✅ PASS |
| SPI      | `test/spi_stress`      | `cocotbext-spi` `SpiSlaveBase`       | ✅ PASS |
| I2C      | `test/i2c_stress`      | `cocotbext-i2c` `I2cMemory`          | ✅ PASS |
| Ethernet / USB | — | `cocotbext-eth` / `-usb` not yet wired | ⬜ GAP |

So E11 is closed for the three core buses (UART+SPI+I2C each have two independent
decoders, one external); Ethernet/USB remain open.

## How to run (from repo root, after `source local-flow/env.sh`)

```
export PATH=$PWD/_opam/bin:$PATH
make -C test/cocotbext                      # UART  (test_oracles.py + tb.v)
make -C test/cocotbext -f Makefile.spi      # SPI   (test_spi_oracle.py + tb_spi.v)
make -C test/cocotbext -f Makefile.i2c      # I2C   (test_i2c_oracle.py + tb_i2c.v)
```

Each builds into its own `sim_build*/` so the runs don't clobber one another.
Override the data byte with `E11_SPI_BYTE=0x3C` / `E11_I2C_BYTE=0xC3`.

## SPI — `cocotbext-spi` `SpiSlaveBase` on the emitted controller frame

- **Chip role:** SPI controller (role_matrix.md). Firmware (`spi_ctrl_prog`)
  drives one mode-0 (CPOL=0, CPHA=0), MSB-first byte on `uo_out[0]=CS`,
  `uo_out[1]=SCLK`, `uo_out[2]=MOSI`, then a `SETC`/`BRNZ` spin parks the PC so
  exactly one frame is emitted.
- **Oracle:** a tiny `SpiSlaveBase` subclass (`SpiSink`) attached with
  `SpiBus(dut)` (nets named `sclk/mosi/miso/cs` in `tb_spi.v`); it samples MOSI
  on each SCLK rising edge, framed by CS, and recovers the byte. `MISO` is a
  dummy reg the model drives (a one-byte write exercises MOSI only).
- **Compat (honest):** `cocotbext-spi` 0.5.0 targets cocotb 1.x. Under cocotb
  2.1.0 it needs two small in-test shims applied to *cocotb* (never to the
  package on disk): alias the removed `cocotb.clock.BaseClock`, and add back
  `cocotb.types.Logic.integer` (scalar reads). Every other 1.x API it uses still
  works via cocotb 2.1.0's deprecation shims. We use `SpiSlaveBase`, which never
  instantiates the package's internal clock.
- **Result:** `cocotbext-spi SpiSlaveBase decoded 0xA5 (firmware transmitted
  0xA5)` → PASS (also 0x3C). `TESTS=1 PASS=1`.

## I2C — `cocotbext-i2c` `I2cMemory` as a reactive target

- **Chip role:** I2C controller (role_matrix.md: +clock-stretch / ACK branch).
  Firmware (`i2c_write_prog`) drives a full **open-drain** START / address
  (0xA0 = 0x50<<1|W) / data / STOP write on `uio[0]=SCL`, `uio[1]=SDA`, using
  only SET Low (drive) / SET HiZ (release); the chip never drives these high.
- **Bus model:** `tb_i2c.v` resolves the wired-AND of the chip's open-drain
  drivers (`uio_oe & ~uio_out`) and the model's drivers (`model_scl_o/sda_o`,
  1=release) with a pull-up, and feeds the resolved bus back into the chip's
  input pins — closing the controller↔target loop.
- **Oracle:** `I2cMemory(addr=0x50, size=1)` sits on the bus, follows the edges,
  ACKs its address and stores the byte. `size=1` ⇒ no memory-pointer byte, so a
  2-byte (addr+data) write lands the data at offset 0 (fits the 64-word program
  memory). The device's own log shows it is decoding independently: "Got start
  bit → Address matched (write) → Write ptr 0x0000 data 0x55 → Got stop bit".
- **Result:** `I2cMemory @0x50 stored 0x55 (firmware wrote 0x55)` → PASS (also
  0xC3). `TESTS=1 PASS=1`.

## Notes / caveats

- Program memory is 64×32 (`src/prog_mem_flop.v`, `AW=6`), so each firmware is
  ≤64 instructions; the PC wraps and re-emits (harmless — the SPI frame is parked
  by a spin; the I2C write just repeats the same byte).
- These are **functional/logic-level** open-drain models (combinational
  wired-AND). The pull-up *rise-time* electrical model lives separately in
  `test/electrical_chip`. Full C2/C3 closure (all modes/speeds, both roles,
  10-bit, arbitration) is tracked under C2/C3; E11 here is the independent-oracle
  cross-check on the real RTL.
