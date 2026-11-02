#!/usr/bin/env python3
"""Require multi-corner routed timing closure from a LibreLane run.

Uses only the Python standard library. Synthesis and pre-route STA metrics cannot
substitute for the OpenROAD.STAPostPNR state and its configuration.
"""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path


REQUIRED_CORNERS = (
    "nom_fast_1p32V_m40C",
    "nom_slow_1p08V_125C",
    "nom_typ_1p20V_25C",
)
# WNS is clipped to zero on a passing path; use worst slack (ws) to show margin.
NONNEGATIVE = (
    "timing__setup__ws", "timing__hold__ws",
    "timing__setup__wns", "timing__hold__wns",
)
ZERO = (
    "timing__setup__tns", "timing__hold__tns",
    "timing__setup_vio__count", "timing__hold_vio__count",
    "design__max_slew_violation__count",
    "design__max_cap_violation__count",
    "timing__unannotated_net_filtered__count",
)


def number(value, label):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{label}: expected a finite JSON number, got {value!r}")
    if not math.isfinite(value):
        raise ValueError(f"{label}: expected a finite JSON number, got {value!r}")
    return value


def inspect(run_dir, clock_period):
    report = {"status": "FAIL", "errors": [], "corners": {}, "sources": {}}
    errors = report["errors"]
    try:
        # Do not scan other runs or fall back to inherited final/synthesis metrics.
        stages = sorted(Path(run_dir).glob("*-openroad-stapostpnr"))
        if len(stages) != 1:
            raise ValueError(f"expected exactly one post-route STA stage in {run_dir}, found {len(stages)}")
        stage = stages[0]
        documents = {}
        for filename in ("state_out.json", "config.json"):
            path = stage / filename
            data = path.read_bytes()
            documents[filename] = json.loads(data)
            report["sources"][filename] = {
                "path": str(path), "sha256": hashlib.sha256(data).hexdigest(),
            }
        config = documents["config.json"]
        metrics = documents["state_out.json"]["metrics"]
        period = number(config["CLOCK_PERIOD"], "CLOCK_PERIOD")
        report["clock_period_ns"] = period
        if period != clock_period:
            errors.append(f"CLOCK_PERIOD is {period} ns; expected {clock_period} ns")
        configured = config["STA_CORNERS"]
        if not isinstance(configured, list) or not all(isinstance(c, str) for c in configured):
            raise ValueError("STA_CORNERS must be a list of corner names")
        missing = set(REQUIRED_CORNERS) - set(configured)
        if missing:
            errors.append(f"required PVT corners absent from STA_CORNERS: {', '.join(sorted(missing))}")
        # Also check any extra configured corner: adding one cannot weaken the gate.
        for corner in sorted(set(configured) | set(REQUIRED_CORNERS)):
            row = report["corners"][corner] = {}
            for metric in NONNEGATIVE + ZERO:
                key = f"{metric}__corner:{corner}"
                try:
                    value = number(metrics[key], key)
                except KeyError:
                    errors.append(f"missing metric: {key}")
                    continue
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                row[metric] = value
                if metric in ZERO and value != 0:
                    errors.append(f"{key} = {value}; expected 0")
                elif metric in NONNEGATIVE and value < 0:
                    errors.append(f"{key} = {value}; expected >= 0")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        errors.append(str(exc))
    report["status"] = "FAIL" if errors else "PASS"
    return report


def markdown(report):
    lines = [
        "# Routed timing gate", "",
        f"Result: **{report['status']}**. Clock period: {report.get('clock_period_ns', 'unknown')} ns.", "",
        "Scope: extracted post-route timing at the register boundary; uncharacterized pads excluded.",
        "A pass requires all configured corners, including fast, typical and slow, with no negative",
        "setup/hold slack, timing violations, slew/capacitance violations or filtered unannotated nets.", "",
        "| Corner | Setup worst slack (ns) | Hold worst slack (ns) | Setup TNS (ns) | Hold TNS (ns) |",
        "|---|---:|---:|---:|---:|",
    ]
    for corner, row in report["corners"].items():
        values = [row.get(k, "missing") for k in (
            "timing__setup__ws", "timing__hold__ws", "timing__setup__tns", "timing__hold__tns",
        )]
        lines.append(f"| {corner} | " + " | ".join(str(v) for v in values) + " |")
    lines.extend(["", "## Evidence", ""])
    for name, source in report["sources"].items():
        lines.append(f"- `{name}`: `{source['path']}`; SHA-256 `{source['sha256']}`")
    if report.get("commit"):
        lines.append(f"- CI revision: `{report['commit']}`")
    if report["errors"]:
        lines.extend(["", "## Failures", ""])
        lines.extend(f"- {error}" for error in report["errors"])
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_dir", type=Path, help="one LibreLane run, e.g. runs/wokwi")
    parser.add_argument("--clock-period", type=float, required=True, help="expected period in ns")
    parser.add_argument("--json", type=Path, help="write machine-readable evidence, even on failure")
    parser.add_argument("--markdown", type=Path, help="write human-readable evidence, even on failure")
    args = parser.parse_args()
    if not math.isfinite(args.clock_period) or args.clock_period <= 0:
        parser.error("--clock-period must be finite and positive")
    report = inspect(args.run_dir, args.clock_period)
    report["commit"] = os.environ.get("GITHUB_SHA")
    summary = markdown(report)
    for path, content in (
        (args.json, json.dumps(report, indent=2, allow_nan=False) + "\n"),
        (args.markdown, summary),
    ):
        if path:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
    print(summary, end="")
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
