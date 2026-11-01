# Outside review — package & self-red-team (checklist I6)

Status: **review package ready + an adversarial self-red-team done; the actual
outside review needs external people (the one step a solo entry cannot self-perform).**

## What to send, and to whom
- **Repo + entry points:** `README.md`, `paper/pe_chip.pdf`, `ROADMAP.md`,
  `docs/verification_dashboard.md`, `docs/STANDARD.md` (the honesty bar).
- **Audiences:** the Tiny Tapeout community (sign-off / flow correctness), the ARTIQ
  RTIO people (appointment-queue / underflow semantics), and the RP2040 PIO community
  (per-pin-timer vs shared-queue trade-off, G4).
- **The questions we actually want attacked** (not "does it look nice"):
  1. Is the non-interference proof's model (`formal/noninterference_z3.py`) faithful to
     `pe_soc_mt.v`, or does it abstract away something that matters?
  2. Is the certifier's A2 timing model (`test/schedcert`, `test/certsound`) sound vs.
     the real two-phase fetch + backpressure, or can you build a certified-but-late
     firmware?
  3. Can you find a protocol in the breadth set whose independent oracle is secretly
     self-consistent with the generator (a shared bug)?
  4. Is the "cell-delay SDF, slow corner −1.2 ns" (E21) a real sign-off risk the
     LibreLane STA is hiding?

## Self-red-team (adversarial pass by the author — a weaker proxy for #I6)
Findings logged honestly; each has a status and the check that governs it:

| # | Attack | Finding | Status |
|---|--------|---------|--------|
| R1 | "The whole-chip UART decode only ever tests 0x55 — cherry-picked?" | Investigated after the cocotbext agent flagged per-byte mangling. `test/uartgen` runs the exact `uart_prog` over **all 256 bytes** through the golden model + a correct LSB-first receiver: **0 mangled.** The cocotbext sink's apparent failures were its own baud config. | **closed** (false alarm, now regression-guarded) |
| R2 | "RXLD reopened the frozen ISA — did regression actually re-run?" | Yes: fuzz 3000 / execsim / v2equiv (2.8M) / isaref drift / A1–A13 TBs all re-run green; logged in `isa_freeze.md` v2.1 clause. | closed |
| R3 | "Multi-thread SoC claims isolation but sits at 73% density — does it even route?" | Honestly **not hardened at 4×4**; stated as the concurrency-track variant for 6×4/8×4. The *single-thread* submission is the green 4×4 one. | known-limit, documented |
| R4 | "Slow-corner STA violates (E21 −1.2 ns) — is the 50 MHz claim false?" | Cell-delay-only OpenSTA is pessimistic (no CTS/false-paths); the LibreLane multi-corner sign-off (authoritative) passes. Flagged as the top question for a real reviewer (#4 above). | open-for-outside-review |
| R5 | "Bridge/USB/Ethernet are emulator-only — overclaimed?" | Each says sim-only + names the hardware/OS step it lacks (H3/H4/H5); full-speed USB + faster Ethernet asserted out-of-reach (G8). | documented |

## Honest scope
A self-red-team is not an *outside* review — the author shares the blind spots. This
package makes the ask concrete so the human step (sending it, collecting findings into
a public bug log tied to E20) is all that remains.
