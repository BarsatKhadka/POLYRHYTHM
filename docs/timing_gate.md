# Required routed timing check

The `gds / timing_signoff` job checks the same run's `GDS_logs` artifact. A completed
GDS build is insufficient: the workflow fails when the routed setup or hold checks
fail, even if a GDS file was produced. Precheck and gate-level simulation still run
independently so their diagnostics remain available during timing work.

The expected clock period comes from `info.yaml`'s advertised `project.clock_hz`.
The checker accepts exactly one `*-openroad-stapostpnr` stage in the selected run,
and reads its `config.json` and `state_out.json`. It requires:

- Fast, typical and slow PVT corners, plus every additional configured STA corner.
- Nonnegative setup and hold worst slack (`ws`) and worst negative slack (`wns`).
- Zero setup/hold TNS and violation counts at each corner.
- Zero maximum slew/capacitance violations and filtered unannotated nets at each corner.
- Complete, finite numeric metrics and the expected clock period.

Missing or malformed evidence fails the check. Aggregate metrics, synthesis STA,
pre-route STA and a passing typical corner cannot substitute for a routed corner.
`wns = 0` means no negative slack; use `ws` to assess positive timing margin.

CI saves a Markdown table, machine-readable JSON and both raw input files in the
`routed-timing-signoff` artifact, including input SHA-256 hashes and the CI revision.
The summary is published even when timing fails. The upstream `GDS_logs` artifact
contains the remaining reports for investigation.

Run locally, using the period advertised for that revision (20 ns at 50 MHz):

```sh
python3 tools/ci/check_routed_timing.py runs/wokwi --clock-period 20 \
  --json /tmp/pe-timing/report.json --markdown /tmp/pe-timing/report.md
python3 -m unittest discover -s tools/ci/tests -v
```

Scope: register-boundary timing with extracted interconnect, excluding the
uncharacterized CMOS5L pads. This check does not establish electrical pad timing,
protocol correctness, DRC/LVS or a positive engineering margin beyond zero slack.
The shipped frequency still needs a fresh routed run after any timing change.

The regression controls include a clean three-corner run and deliberate violations
at every corner, omitted corners/metrics, aggregate-only evidence, pre-route evidence,
invalid numbers, a clock mismatch and malformed files. A historical downloaded
routed artifact was also checked locally: it correctly failed on slow-corner setup
slack −5.458 ns and 313 setup violations. That artifact is a regression observation,
not a timing measurement of the current branch.
