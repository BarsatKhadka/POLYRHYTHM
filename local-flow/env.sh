#!/usr/bin/env bash
# Local Tiny Tapeout / LibreLane environment for PE-Chip.
#
#   source local-flow/env.sh
#
# Gives you the full RTL -> GDS flow locally, no Docker, no CI:
#   * nix-built EDA tools (OpenROAD, Yosys 0.62 w/ plugins, Magic, KLayout, OpenSTA)
#   * a `python` that can BOTH `import librelane` and run tt-support-tools
#   * PDK_ROOT pointing at the IHP CMOS5L PDK
#
# Setup performed once by local-flow/install-pdk.sh + the venv in local-flow/venv.

# Locate local-flow/ by walking up from $PWD -- works in bash AND zsh
# (zsh does not set BASH_SOURCE, so we cannot rely on it).
_LF_ROOT=""
_d="$PWD"
while [ "$_d" != "/" ]; do
  if [ -f "$_d/local-flow/env.sh" ]; then _LF_ROOT="$_d/local-flow"; break; fi
  _d="$(dirname "$_d")"
done
if [ -z "$_LF_ROOT" ]; then
  echo "local-flow: could not locate local-flow/ -- run from inside the PE-Chip repo" >&2
  return 1 2>/dev/null || exit 1
fi

# EDA tool bin dirs, harvested from the nix librelane wrapper (see .toolpaths)
while IFS= read -r d; do
  case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH" ;; esac
done < "$_LF_ROOT/.toolpaths"

# Homebrew LAST so nix's yosys-with-plugins wins over brew's yosys
PATH="$PATH:/opt/homebrew/bin"

# venv FIRST: it inherits librelane from the nix env (--system-site-packages)
# and adds tt-support-tools' deps (chevron, gitpython, mistune, cairosvg, gdstk, matplotlib).
# `tt_tool.py --harden` shells out to `python -m librelane`, so this one python must have both.
PATH="$_LF_ROOT/venv/bin:$PATH"
export PATH

# cairocffi dlopen()s libcairo, which is not on the default macOS search path
export DYLD_FALLBACK_LIBRARY_PATH="/opt/homebrew/lib:${DYLD_FALLBACK_LIBRARY_PATH:-}"

export PDK_ROOT="${PDK_ROOT:-$HOME/pdk-ihp}"
export PDK="${PDK:-ihp-sg13cmos5l}"

echo "local-flow ready  |  PDK_ROOT=$PDK_ROOT ($([ -d "$PDK_ROOT" ] && echo ok || echo MISSING))"
printf '  %-9s %s\n' python "$(command -v python)"
for t in yosys openroad magic klayout sta; do
  printf '  %-9s %s\n' "$t" "$(command -v $t || echo MISSING)"
done
