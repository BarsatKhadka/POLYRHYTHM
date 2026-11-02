# Tile configurations: 4×4 submission + 8×4 ready-to-switch

**Status:** 8×4 config **prepared + locally validated**. Tiny Tapeout
**precheck / harden is CI-bound and is NOT run here** — this document never
claims a precheck pass. See "What is validated vs CI-bound" below.

PDK: `ihp-sg13cmos5l` (IHP 130 nm CMOS5L), the active TT process for this repo.

## How tile size flows into the flow

Tile size is set in a single place — the `tiles:` key in `info.yaml`. The TT
tooling (`tt/project.py :: create_user_config`) derives everything else from it:

1. `tiles` is validated against `tt/tech/<pdk>/tile_sizes.yaml` (must be a key).
2. `DIE_AREA` is looked up as `tile_sizes[tiles]`.
3. `FP_DEF_TEMPLATE` is `tt/tech/<pdk>/def/tt_block_<tiles>_<def_suffix>.def`
   (`def_suffix = "pgvdd"` for IHP).
4. These, plus `DESIGN_NAME`, `VERILOG_FILES`, power pins and `RT_MAX_LAYER`,
   are written to `src/user_config.json`.
5. `create_merged_config` does `config = read_config("src/config"); config.update(user_config)`
   → `src/config_merged.json` (generated on demand; not tracked). So
   `src/config.json` (the hand-tuned PnR base — `SYNTH_MAX_FANOUT`, margin
   mults, `FP_SIZING: absolute`, clock, etc.) is **not** tile-specific and is
   shared unchanged across tile sizes; only `DIE_AREA` + `FP_DEF_TEMPLATE`
   change between 4×4 and 8×4.

`DIE_AREA` is therefore **not** in `src/config.json` — it comes from the
derived `user_config`. Switching tile size needs **no edit to `src/config.json`**.

## The two configs (IHP, `tile_sizes.yaml`)

| Config | `tiles:` | DIE_AREA (µm) | area (µm²) | DEF template |
|---|---|---|---|---|
| **4×4 (submission, default)** | `4x4` | `0 0 854.40 710.64` | 607,250 | `tt_block_4x4_pgvdd.def` |
| **8×4 (ready-to-switch)** | `8x4` | `0 0 1724.16 710.64` | 1,225,250 | `tt_block_8x4_pgvdd.def` |

8×4 roughly doubles the die width (same height) → ~2.0× the floor area, the
room the G3 scaling study / A14 wanted for the multi-thread / wider variants.

## Committed artifacts

- `info.yaml` — **4×4**, the active submission config (unchanged, still default).
- `info.8x4.yaml` — full drop-in copy of `info.yaml`, identical except
  `tiles: "8x4"` (verified field-by-field by the validator). Not read by the
  flow (TT only ever reads `info.yaml`); it is the ready-to-switch artifact.
- `src/user_config.8x4.json` — the exact `user_config` that
  `create_user_config()` emits for 8×4 (verified equal to the tool's logic),
  mirroring the committed `src/user_config.json` (4×4).

## How to switch to 8×4 (one line, two equivalent ways)

**Canonical (one-line edit).** In `info.yaml` change:

```yaml
  tiles: "4x4"   ->   tiles: "8x4"
```

then regenerate in CI / with the TT toolchain (`tt_tool.py --ihp
--create-user-config`), which rewrites `src/user_config.json` with the 8×4
DIE_AREA + DEF template automatically.

**Drop-in (no toolchain needed to stage the config).**

```sh
cp info.8x4.yaml info.yaml
cp src/user_config.8x4.json src/user_config.json
```

To revert to the 4×4 submission, `git checkout info.yaml src/user_config.json`.

## What is validated locally vs what is CI-bound

**Validated locally** (see `tools/`/temp validator replicating
`create_user_config` + `create_merged_config`):

- `info.yaml` (4×4) and `info.8x4.yaml` (8×4) both parse as YAML.
- `tiles: "8x4"` is a legal TT tile size (present in IHP `tile_sizes.yaml`).
- The two info files are identical except the `tiles` value.
- The 8×4 DEF template `tt_block_8x4_pgvdd.def` exists in the repo.
- `src/user_config.8x4.json` equals exactly what `create_user_config()` would
  emit for 8×4 (correct `DIE_AREA` and `FP_DEF_TEMPLATE`).
- The merged 8×4 config (`src/config.json` + `user_config.8x4.json`) is valid
  JSON, carries the 8×4 `DIE_AREA`, and preserves every hand-tuned PnR key
  (`SYNTH_MAX_FANOUT`, `MAX_FANOUT_CONSTRAINT`, setup/hold margins, margin
  mults, `FP_SIZING: absolute`, `CLOCK_PERIOD`).

**NOT run here — CI-bound (requires the full TT/LibreLane toolchain):**

- `tt_tool.py --create-user-config` itself does not run in this environment
  (missing Python deps `chevron`, and `yowasp-yosys` for its port check). The
  config-generation logic was therefore validated by faithful replication, not
  by invoking the tool.
- **Tiny Tapeout precheck** and **harden (GDS)** — these need LibreLane / the
  PDK / Docker and run only in the `tt-gds-action` CI. Neither config's
  precheck is claimed to pass from this environment. The 8×4 harden in
  particular (placement/routing/DRC/timing closure at the larger die) is
  **unverified** until it runs in CI.
