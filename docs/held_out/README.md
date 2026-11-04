# Held-out protocol set — pre-commitment (sealed 2026-11-04)

## What this is

A **timestamped pre-commitment** to 10 protocols that are **not** implemented in
TEMPO as of the seal date, chosen to stress the frozen ISA across signalling
families the existing 41 do not cover. The full specifications live in
`SEALED_SPEC.md`; its SHA-256 is recorded in `SEALED.sha256` and committed to the
repository **now**, so the git history (and the hash itself) establish that these
protocols were fixed **before** any were implemented.

The protocols: SSI, BiSS-C, I3C-SDR, HUB75, PSI5, DALI, CPPM, HD44780 (4-bit),
SBus, ST7789/MIPI-DBI Type-C.

## The procedure

1. **Now (sealed):** `SEALED_SPEC.md` written, `SEALED.sha256` committed. No
   firmware for any of these exists yet.
2. **December 2026 (open):** implement each as **firmware only** — from the sealed
   datasheet-level spec plus the public toolchain — with the expectation of **zero
   RTL changes**. Record, per protocol: time-to-first-working, firmware LOC,
   attempts, any ISA limitation hit, and whether it needed an RTL change (it
   should not).
3. **Verify:** each against the independent pass/fail oracle defined in its spec
   entry. Publish successes *and* failures.

The hypothesis under test is the flexibility claim: that a frozen datapath can be
reprogrammed for protocols it was not designed for, without new silicon.

## Honest limitations (read this)

This is **not** a completed third-party blind trial, and we do not claim it is.

- **The author is not fully independent.** In a solo-plus-agents setup, the person
  who sealed the set is close to the person who will implement it. A true blind
  trial has a *separate team* pick and implement the protocols. This is weaker than
  that.
- **What the hash *does* establish** is the defensible part: the 10 protocols and
  their oracles were fixed and committed before implementation, so the later
  "built with zero RTL changes" result cannot have been obtained by quietly
  shaping the protocol choice to fit the hardware. The pre-commitment removes the
  retrofit degree of freedom; it does not remove author familiarity with the ISA.
- **Resolution caveats** are noted per entry; if any protocol needs a finer tick
  than 50 MHz provides, that will be stated at open time, not hidden.

So: treat this as a *pre-registered flexibility experiment*, timestamped by hash —
stronger than ad-hoc "we added more protocols later," weaker than an outside team.
The honest framing is exactly that.
