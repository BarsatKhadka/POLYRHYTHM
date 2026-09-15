# Local RTL → GDS flow

Runs the whole Tiny Tapeout hardening flow on this machine — no Docker, no CI,
no waiting on GitHub Actions. Minutes instead of push-and-wait.

## Use it

```bash
source local-flow/env.sh                          # once per shell
python tt/tt_tool.py --create-user-config --ihp   # info.yaml -> LibreLane config
python tt/tt_tool.py --harden --ihp --no-docker   # RTL -> GDS
python tt/tt_tool.py --open-in-klayout --ihp --no-docker    # look at the layout
python tt/tt_tool.py --open-in-openroad --ihp --no-docker   # look at it in OpenROAD
```

Output lands in `runs/wokwi/` — every stage's logs, reports and intermediate files.

## What `env.sh` sets up

The tools were already on this machine in the nix store; they just were not on `PATH`.

| Tool | Version | Source |
|---|---|---|
| LibreLane | 3.0.4 | nix store |
| OpenROAD | 2026-02-17 | nix store |
| Yosys | 0.62 (with plugins) | nix store |
| Magic | 8.3.623 | nix store |
| KLayout | 0.30.7 | nix store |
| OpenSTA | — | nix store |

Three things `env.sh` gets right that are easy to get wrong:

1. **Homebrew goes last on `PATH`.** Brew's yosys 0.69 would otherwise shadow the
   nix yosys-with-plugins 0.62 that LibreLane expects.
2. **`python` must satisfy two masters.** `tt_tool.py --harden` shells out to
   `python -m librelane`, so one interpreter needs both librelane *and*
   tt-support-tools' deps. `local-flow/venv` is built with
   `--system-site-packages` on LibreLane's nix python, then has the rest pip
   installed into it.
3. **`DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib`** — cairocffi `dlopen()`s
   libcairo, which macOS does not search for in Homebrew's prefix.

`env.sh` locates the repo by walking up from `$PWD` rather than using
`BASH_SOURCE`, because this machine's default shell is zsh, which does not set it.

## One-time setup (already done)

```bash
# 1. IHP CMOS5L PDK  (~1.3 GB, installs to ~/pdk-ihp)
PDK_ROOT=~/pdk-ihp bash local-flow/install-pdk.sh

# 2. tt-support-tools -- the branch the CI actually uses, not TinyTapeout/main
git clone -b cmos --depth 1 https://github.com/htfab/tt-support-tools.git tt

# 3. python env
/nix/store/2nwh5dbd...-python3-3.13.9-env/bin/python -m venv --system-site-packages local-flow/venv
local-flow/venv/bin/pip install chevron gitpython mistune cairosvg gdstk matplotlib yowasp-yosys
```

### Gotchas hit during setup

- `install-pdk.sh` **fails partway**: upstream now vendors `ihp-sg13cmos5l`
  *inside* IHP-Open-PDK, so the script's second `git clone` hits an existing
  directory and the patch steps never run. Applied by hand afterwards: the
  `IHP_rcx_patterns.rules` symlink, the `SOURCES` file, and stripping the
  `%include rule_decks/` lines from the KLayout DRC deck (all but `layers_def`).
  `config.tcl` already had the magic/netgen setup upstream, so that step is moot.
- **The repo needs at least one commit.** `harden()` calls
  `get_git_commit_hash()` to stamp provenance into the GDS, which throws on an
  empty repo.
- `--create-user-config` needs **`yowasp-yosys`** (a WASM yosys) to read module
  ports. It is not pulled in by the packages above; install it explicitly.
- **Magic hangs forever at `57-magic-streamout`** if the cell library is not the
  pinned revision. Symptom: 100% CPU, empty `magic-streamout.log`, no progress
  for ~50 min on a 22-cell design. Cause: the failed clone above left
  IHP-Open-PDK `dev` HEAD's vendored `ihp-sg13cmos5l` in place instead of the
  separate repo at `ae7613984daf3ac2b14897321399df497278068f`, which is what
  the flow is tested against. Fix:

      mv ~/pdk-ihp/ihp-sg13cmos5l ~/pdk-ihp/ihp-sg13cmos5l.devhead
      git clone https://github.com/IHP-GmbH/ihp-sg13cmos5l.git ~/pdk-ihp/ihp-sg13cmos5l
      cd ~/pdk-ihp/ihp-sg13cmos5l && git checkout ae7613984daf3ac2b14897321399df497278068f
      # then re-apply: config.tcl magic/netgen patch, SOURCES, DRC rule_decks strip

  The pinned tree ships only `sg13cmos5l_stdcell` (no IO library), which is fine
  for a digital-only design.

## Local vs CI

Local is for iteration; CI is the reference. They are **not** identical:

| | local | CI |
|---|---|---|
| LibreLane | 3.0.4 | 3.0.0rc1 |
| PDK revision | IHP-Open-PDK `dev` HEAD | pinned `ae761398` |

`install-pdk.sh` says it is pinned for "LibreLane 3.0.0rc1 (magic 8.3.616)"; this
machine has magic 8.3.623. Close enough to iterate against, but treat a CI run as
the authority before believing any final area or timing number.
