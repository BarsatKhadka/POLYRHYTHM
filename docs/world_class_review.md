# Engineering review — 1 November 2026

The strongest entry will make its appointment-queue architecture convincing through
the submitted chip, demanding peers and reproducible physical evidence. The existing
ISA/emulator/Hardcaml stack is substantial. The next improvements should deepen that
evidence rather than increase the protocol count.

This review used `challenge-instructions.md`, `ROADMAP.md`, `docs/STANDARD.md`,
`docs/isa_freeze.md`, the CI workflows and the implementation/tests at `86b8ee6`.
Claude was concurrently developing the timing pipeline and integration fixes;
this review does not assess those subsequent uncommitted changes as finished work.

## Priority order

| Priority | Improvement | Acceptance evidence |
|---|---|---|
| 1 | Close physical timing and make failure mandatory | The exact submitted revision passes extracted routed setup and hold at every configured PVT corner, at the advertised clock; preserve raw metrics and constraints. The timing gate on this branch supplies the check, not timing closure. |
| 2 | Make one complete-chip demonstration exceptional | Through the documented host loader: load, interact with an independent UART/SPI/I²C peer, receive meaningful data, inject an error, observe status, reset/reload another protocol. Scoreboard pins, output enables, RX and errors; forbid hierarchical memory initialization. |
| 3 | Establish concurrency on the implementation being advertised | Identify the submitted single-thread variant separately from `pe_soc_mt.v`. Route the concurrency variant within 6×4 before advertising it as the physical submission. Demonstrate that a delayed or saturated peer cannot change another stream's deadlines under the stated workload assumptions. |
| 4 | Tie proofs and certificates to the current RTL | After the registered-head queue change, rerun generated-RTL proofs, queue conservation/order checks, certificate soundness and boundary tests. Spatial ownership and round-robin fairness alone do not establish temporal isolation through a shared queue. |
| 5 | Reproduce the result outside the development environment | Clean environment, required dependencies installed without suppressed failures, meaningful required tests, pinned flow/PDK, and a report tied to the revision. Finish with an outsider following the commands. |

## Concrete evidence gaps

- The main Tiny Tapeout cocotb test (`test/test.py`) loads and decodes one UART
  byte, `0x55`. This is a useful smoke test; it does not establish long randomized
  streams or demanding SPI/I²C peer behavior through the submitted chip.
- The cocotbext harness documents UART coverage and explicitly says SPI/I²C
  third-party peers are not wired there. Other in-repo tests may cover those
  mechanisms at different levels; their results must retain those evidence levels.
- The role matrix, standard and verification-plan prose contain older snapshots
  that disagree with newer checklist marks. A generated matrix derived from
  checklist checkmarks reproduces those marks; it does not independently verify
  their acceptance criteria.
- Model-level generic CRC/coding examples and address matching are useful
  demonstrations. They become chip capabilities only after the compiler, real
  memory, sequencer, queue and pins implement and exercise the same path.
- Linux USB enumeration, a Linux Ethernet peer, independent protocol selection
  and outside review remain valuable external acceptance steps. Self-selection or
  a model round-trip cannot supply that external evidence.

## Boundaries that shape the work

The committed area budget is 6×4; 8×4 is unconfirmed upside. Preserve generic
hardware and the single ISA definition. ISA changes follow the frozen-ISA change
policy. Every bug needs a regression before merge; agent work stays on branches
and merges through CI. Pad timing is uncharacterized, so register timing cannot
be advertised as measured electrical pad timing. No new protocol-specific blocks
or inflated protocol counts are needed to meet this standard.

## Work supplied on this branch

`docs/timing_gate.md` describes the required routed-timing job and regression
controls. The metrics and area generators no longer regenerate the superseded
all-corner timing claim. This change leaves the hardware timing work with Claude
and does not change the ISA, RTL or the active submission worktree.
