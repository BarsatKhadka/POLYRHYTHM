{
  # PE-Chip reproducible environment (checklist I2), the nix form.
  #
  # Two dev shells:
  #   * `nix develop`            -- the FAST suite env (OCaml 5.3 + dune + z3 +
  #                                 sigrok-cli); `bash tools/repro.sh` runs green.
  #   * `nix develop .#eda`      -- additionally puts the EXACT nix-store EDA tools
  #                                 this project hardened with on PATH, by sourcing
  #                                 the store paths pinned in local-flow/.toolpaths
  #                                 (LibreLane 3.0.4, OpenROAD 2026-02-17, Yosys 0.62
  #                                 w/ plugins, Magic 8.3.623, KLayout 0.30.7, Netgen
  #                                 1.5.316, Verilator 5.044, iverilog s20250103-60).
  #
  # The EDA tools are referenced by their store paths (already realised on the
  # build machine via local-flow) rather than rebuilt here: those are the precise
  # derivations LibreLane expects, and re-deriving them needs the same LibreLane
  # nixpkgs pin. `local-flow/env.sh` is the canonical activator; this flake wraps
  # it so `nix develop .#eda` reproduces the same PATH. See Dockerfile for the
  # EDA-free, fully self-contained image and the full pinned-version table.

  description = "PE-Chip: appointment-queue protocol emulator ASIC (reproducible env)";

  inputs = {
    # Pin nixpkgs so the FAST-suite tool versions are reproducible. (The EDA
    # tools come from local-flow's own pins, not this nixpkgs.)
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-24.11";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };

        # Fast-suite toolchain: OCaml 5.3 + dune + hardcaml deps come from the
        # project's opam switch; here we provide the compiler, opam, a z3-capable
        # python, and sigrok-cli with its decoders.
        pyWithZ3 = pkgs.python3.withPackages (ps: [ ps.z3 ]);

        fastInputs = [
          pkgs.ocaml-ng.ocamlPackages_5_3.ocaml
          pkgs.opam
          pkgs.dune_3
          pyWithZ3
          pkgs.sigrok-cli
          pkgs.libsigrokdecode
          pkgs.gnumake
          pkgs.git
        ];
      in {
        devShells.default = pkgs.mkShell {
          name = "pe-chip-fast";
          packages = fastInputs;
          shellHook = ''
            echo "pe-chip fast shell: OCaml 5.3 / dune / z3 / sigrok-cli $(sigrok-cli --version 2>/dev/null | head -1)"
            echo "  build:  eval \$(opam env) && dune build"
            echo "  run:    ./reproduce.sh      # core suite + wall-clock timing"
            export PATH="$PWD/_opam/bin:$PATH"
          '';
        };

        # EDA shell: fast tools PLUS the exact nix-store EDA paths from local-flow.
        devShells.eda = pkgs.mkShell {
          name = "pe-chip-eda";
          packages = fastInputs;
          shellHook = ''
            echo "pe-chip EDA shell: wiring the pinned local-flow EDA tool store paths"
            if [ -f local-flow/.toolpaths ]; then
              while IFS= read -r d; do
                case ":$PATH:" in *":$d:"*) ;; *) [ -d "$d" ] && PATH="$d:$PATH" ;; esac
              done < local-flow/.toolpaths
              export PATH
            else
              echo "  (local-flow/.toolpaths missing -- run local-flow setup first)"
            fi
            export PDK_ROOT="''${PDK_ROOT:-$HOME/pdk-ihp}"
            export PDK="''${PDK:-ihp-sg13cmos5l}"
            export PATH="$PWD/_opam/bin:$PATH"
            for t in yosys openroad magic klayout sta verilator iverilog; do
              printf '  %-10s %s\n' "$t" "$(command -v $t || echo MISSING)"
            done
            echo "  harden: python tt/tt_tool.py --harden --ihp --no-docker"
          '';
        };
      });
}
