# TEMPO Sealed Held-Out Protocol Set (sealed 2026-11-04)

Pre-committed held-out protocols, fixed by hash before implementation. None of
these is implemented in the repo as of the seal date (checked against
`test/breadth{,2,3,4}`, `test/loopback_rtl`). They are deliberately spread across
signalling families the existing 41 do not cover, to stress the frozen ISA
(no RTL changes expected at open time). Each entry gives enough datasheet-level
detail for an implementer with the public toolchain and NO RTL access to build
the firmware and an independent pass/fail oracle.

Clock assumption: 50 MHz time base (20 ns tick) unless a protocol needs finer;
note any tick-resolution shortfall explicitly at open time.

---

## 1. SSI (Synchronous Serial Interface) — absolute encoder, clocked, unidirectional
- **Electrical:** 2 wires, controller-driven CLK, device-driven DATA (push-pull or RS-422; model single-ended). Idle CLK high, DATA high.
- **Timing:** CLK period 1–2 µs (use 1 µs = 50 ticks). On the first falling CLK edge the device latches position; data is shifted out MSB-first, one bit per CLK period, sampled by the controller on the rising edge. After N data bits the controller stops clocking; DATA returns high after a monoflop timeout (≥ 20 µs).
- **Payload:** 13-bit Gray-coded absolute position (single-turn). Controller must convert Gray→binary.
- **Oracle:** drive a known 13-bit position as Gray on DATA synchronous to CLK; recovered binary position == the driven value for 8 test positions incl. 0x0000, 0x1FFF, and 5 random.

## 2. BiSS-C — encoder, clocked, bidirectional, CRC-protected
- **Electrical:** 2 wires MA (controller CLK) / SLO (device DATA), single-ended model.
- **Timing:** MA period 0.5–1 µs. Frame: Ack (1) + Start (1) + CDS (1) + N data bits (MSB-first) + nE (error) + nW (warn) + 6-bit CRC. Device holds SLO until first MA edge (timeout = fresh).
- **Payload:** 26-bit position + error/warn bits + CRC6 (poly 0x43, "inverted", computed over data+err+warn, start value 0).
- **Oracle:** independent BiSS-C decoder recovers the 26-bit position and VALIDATES the CRC6; a corrupted data bit must make the CRC fail. 6 payloads incl. CRC-error injection.

## 3. I3C SDR (single-data-rate), private write — dual-drive bus
- **Electrical:** 2 wires SCL/SDA. Open-drain for address/ACK phase (like I2C), **push-pull** for SDR payload (the distinguishing feature). Model both drive modes on the uio bank.
- **Timing:** push-pull SDR up to 12.5 MHz; use a safe 2 MHz (500 ns bit). START (SDA↓ while SCL high), 7-bit dynamic address + RnW, ACK, then data bytes each followed by a **T-bit** (parity/transition bit, not an ACK) in push-pull, STOP.
- **Payload:** a 7-bit target address 0x08–0x3F + 2 data bytes, each with correct odd-parity T-bit.
- **Oracle:** independent I3C-SDR decoder confirms address match, both data bytes, and each T-bit parity; a flipped T-bit is flagged. Open-drain START/STOP and push-pull data-phase both exercised.

## 4. HUB75 — RGB LED matrix panel, parallel, row-scanned
- **Electrical:** parallel bus R1,G1,B1,R2,G2,B2 (6 colour lines) + CLK + LAT + OE + row-address A,B,C,D. (Map to the 8 out + needed uio.)
- **Timing:** per pixel: set 6 colour bits, pulse CLK (≥ 60 ns high). After one row of pixels (use 8 columns for the test), set row address A–D, pulse LAT, pulse OE low for the display window. BCM/PWM greyscale is out of scope; test 1-bit-per-colour.
- **Payload:** an 8-pixel row for row-address r, each pixel a 6-bit RGB1/RGB2 value.
- **Oracle:** sample the 6 colour lines on each CLK rising edge, reconstruct the 8×6-bit row, confirm LAT latched after the 8th clock and the row address == r. 4 rows, incl. all-on / all-off / checker.

## 5. PSI5 — automotive sensor bus, Manchester, sync-pulse framed
- **Electrical:** single current-loop line (model as a single-ended level). Manchester-II coded (IEEE: 1 = high→low mid-bit).
- **Timing:** 125 kbit/s (8 µs/bit → mid-bit at 4 µs). Frame = 2 start bits + 10 data bits (LSB-first) + 1 parity, triggered by a controller sync pulse; the device responds within a fixed slot.
- **Payload:** 10-bit sensor word + even parity, recovered from Manchester edges (NOT from a presupplied clock — recover bit clock from mid-bit transitions).
- **Oracle:** independent PSI5 decoder recovers the 10-bit word and parity purely from Manchester edge timing after a sync pulse; rejects a frame with a missing mid-bit transition. 6 words incl. 0x000, 0x3FF, parity-error.

## 6. DALI — lighting control, Manchester, bidirectional forward/backward
- **Electrical:** single bidirectional bus, idle high. Manchester (DALI: 1 = low→high mid-bit).
- **Timing:** 1200 bit/s (833 µs/bit — slow; fine at 20 ns tick). Forward frame = start bit + 16 data bits (address byte + command/data byte), MSB-first. Backward frame (device reply) = start bit + 8 data bits, after a settling delay (min 5.5 ms, max 10.5 ms).
- **Payload:** a forward 16-bit frame (e.g. address 0x01, command 0x05 = RECALL MAX) and an 8-bit backward reply.
- **Oracle:** decode the forward 16-bit frame from Manchester edges; emit a backward 8-bit reply in the correct timing window; independent decoder confirms both halves and the inter-frame settling time. 5 command/reply pairs.

## 7. CPPM (Combined PPM) — RC pulse-position, 8 channels
- **Electrical:** single line, idle low (or high), active pulses.
- **Timing:** frame = 22.5 ms. Each of 8 channels encoded as the GAP between successive rising edges: 1000–2000 µs per channel (channel value), separated by ~400 µs sync-low pulses; a long (> 3 ms) gap marks end-of-frame.
- **Payload:** 8 channel values in [1000, 2000] µs.
- **Oracle:** measure inter-pulse gaps (TSTAMP edge timestamps), reconstruct the 8 channel widths within ±1 tick; confirm the end-of-frame long gap. 4 frames incl. all-min, all-max, mid, random.

## 8. HD44780 4-bit parallel LCD — parallel with strobe + busy handshake
- **Electrical:** 4 data lines D4–D7, RS (register select), RW, E (enable strobe). Model on uio.
- **Timing:** each byte sent as two nibbles (high then low). Per nibble: set RS/RW, set D4–D7, pulse E high ≥ 230 ns then low; commands need ≥ 37 µs (or poll the busy flag by reading D7 with RW=1, RS=0). Reactive: on a busy-flag read, wait until D7 goes low before the next write.
- **Payload:** a command byte (e.g. 0x28 Function Set) + a data byte (an ASCII char), each as two nibbles, with one busy-flag poll between them.
- **Oracle:** reconstruct each byte from the two E-strobed nibbles with correct RS; confirm the busy-flag poll actually waited for D7 low. 6 byte pairs.

## 9. SBus (FrSky) — inverted UART, packed-channel frame
- **Electrical:** single line, **inverted** UART logic (idle low; start = high).
- **Timing:** 100 000 baud, 8E2 (8 data, even parity, 2 stop), inverted. Frame = 25 bytes: header 0x0F, 22 payload bytes packing 16 channels × 11 bits (LSB-first across bytes), 1 flags byte, footer 0x00.
- **Payload:** 16 × 11-bit channels; test with a known channel vector.
- **Oracle:** an independent SBus decoder (inverted UART 8E2 → unpack 16×11) recovers all 16 channels and validates header/footer/parity; a parity error or wrong header is rejected. 4 channel vectors incl. all-zero, all-max (0x7FF), ramp.

## 10. MIPI DBI Type-C / ST7789 SPI display — clocked with command/data select
- **Electrical:** SCK, SDA (MOSI), CS, **D/C** (data-command select line — the distinguishing feature vs plain SPI). Mode-0, MSB-first, up to ~15 MHz; use 2 MHz.
- **Timing:** CS low frames a transaction; each byte is 8 SCK pulses, sampled on rising edge MSB-first; **D/C low = command, D/C high = data**. A command byte may be followed by N data (parameter) bytes.
- **Payload:** a command 0x2A (CASET) + 4 data bytes (column range), then command 0x29 (DISPON, no params).
- **Oracle:** independent decoder reconstructs each byte and classifies it command vs data from the D/C line sampled at the byte boundary; confirms the 0x2A+4-param then 0x29 sequence. 5 command/param sequences.

---

**Diversity check (families stressed, none in the existing 41):** clocked absolute
encoders with Gray + CRC (1,2); dual-drive open-drain↔push-pull bus (3);
row-scanned parallel RGB (4); Manchester current-loop with recovered clock (5);
slow bidirectional Manchester with timed reply (6); pulse-position gap coding (7);
parallel nibble with strobe + reactive busy-flag handshake (8); inverted packed
async (9); clocked transfer with an out-of-band command/data select (10).
