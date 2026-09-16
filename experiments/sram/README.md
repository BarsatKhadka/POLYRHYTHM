# SRAM macro experiment (Phase 2)

Findings and the full config diff: [`../../docs/sram-integration.md`](../../docs/sram-integration.md).

`sram_test.v`      minimal wrapper instantiating `RM_IHPSG13_1P_512x16_c2_bm_bist`
`sram_blackbox.v`  port-only stub (Yosys cannot parse the vendor model's `specify` blocks)

To reproduce: copy both into `src/`, list them in `info.yaml` `source_files`, point
`project.v` at `sram_test`, and apply the config diff at the end of the findings doc.

Status: places and routes, emits a GDS, but no PDN configuration found yet that is
also DRC-clean. Open question for the Tiny Tapeout Discord.
