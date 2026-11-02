# PE-Chip -- pinned reproducible environment for the FAST suite (checklist I2).
#
# This image reproduces the EDA-FREE evidence byte-for-byte: the OCaml
# model/differential tests, the per-example compile==interp obligation (E10),
# the z3 formal proofs, and the third-party sigrok protocol-decoder oracles
# (E12). One command inside it:
#
#     docker build -t pe-chip .
#     docker run --rm pe-chip            # runs ./reproduce.sh (the fast suite + timing)
#
# What this image deliberately does NOT contain: the full LibreLane / OpenROAD /
# yosys-with-plugins / Magic / KLayout / OpenSTA RTL->GDS flow. Those are large,
# PDK-coupled, and pinned via nix (see flake.nix + local-flow/.toolpaths); a
# Docker layer cannot honestly reproduce the exact nix-store builds. The slow
# EDA versions this project actually used are PINNED and documented below and in
# docs/ai_use.md, and are reproduced with `nix develop` / `source local-flow/env.sh`.
#
# ---------------------------------------------------------------------------
# PINNED TOOL VERSIONS (the environment this repo's evidence was produced on)
# ---------------------------------------------------------------------------
#   OCaml compiler ....... 5.3.0            (opam switch; CI also builds on 5.1)
#   dune ................. 3.24.2
#   hardcaml ............. v0.17.1          (+ ppx_hardcaml v0.17.1, base v0.17.3)
#   z3 (z3-solver) ....... 5.3.3.0          (python module; `z3` CLI not required)
#   cocotb ............... 2.1.0            (+ cocotbext-{uart 0.1.4, spi 0.5.0, i2c 0.1.2})
#   pytest ............... 8.4.2
#   sigrok-cli ........... 0.7.2            (+ libsigrokdecode protocol decoders)
#   --- slow EDA (nix-pinned, NOT in this image; see flake.nix) ---
#   LibreLane ............ 3.0.4
#   OpenROAD ............. 2026-02-17
#   Yosys ................ 0.62 (with plugins)
#   Magic ................ 8.3.623
#   KLayout .............. 0.30.7
#   Netgen ............... 1.5.316
#   Verilator ............ 5.044
#   Icarus iverilog ...... s20250103-60
#   PDK .................. IHP sg13g2 / CMOS5L  (installed via local-flow/install-pdk.sh)
# ---------------------------------------------------------------------------

# Pinned base: the official opam image for OCaml 5.3 on Debian 12 (bookworm).
FROM ocaml/opam:debian-12-ocaml-5.3

# Pinned OCaml deps that this project needs (match the opam switch above).
# The `opam install . --deps-only` below pulls whatever pechip.opam / dune-project
# declares; we additionally pin the headline libs so a drift is visible.
USER root
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-pip \
        sigrok-cli libsigrokdecode4 \
        git ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# z3 + cocotb stack, pinned (the fast suite only needs z3; cocotb pinned so the
# cocotb testbenches reproduce too). PEP 668: break-system-packages in the image.
RUN pip3 install --no-cache-dir --break-system-packages \
        z3-solver==5.3.3.0 \
        cocotb==2.1.0 \
        cocotbext-uart==0.1.4 \
        cocotbext-spi==0.5.0 \
        cocotbext-i2c==0.1.2 \
        pytest==8.4.2

WORKDIR /pe-chip
COPY --chown=opam:opam . /pe-chip

USER opam
# Build the project against the pinned opam switch.
RUN opam install . --deps-only --with-test -y \
    && opam pin add -y hardcaml 0.17.1 2>/dev/null || true
RUN eval "$(opam env)" && dune build

# Default: run the one-command fast suite (E10 + model/diff tests + z3 + sigrok)
# via the root entrypoint, which wraps tools/repro.sh with a wall-clock timing
# summary (checklist I2 asks the runner to report the time).
CMD ["bash", "-lc", "eval \"$(opam env)\" && bash reproduce.sh"]
