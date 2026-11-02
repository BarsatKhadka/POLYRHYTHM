"""Regression controls for a GDS job that previously passed despite bad timing."""

import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "check_routed_timing.py"
spec = importlib.util.spec_from_file_location("check_routed_timing", SCRIPT)
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class RoutedTimingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.run = Path(self.tmp.name)
        self.stage = self.run / "55-openroad-stapostpnr"
        self.stage.mkdir()
        self.config = {"CLOCK_PERIOD": 20, "STA_CORNERS": list(gate.REQUIRED_CORNERS)}
        self.metrics = {}
        for corner in gate.REQUIRED_CORNERS:
            for name in gate.NONNEGATIVE + gate.ZERO:
                self.metrics[f"{name}__corner:{corner}"] = 0

    def write(self):
        (self.stage / "config.json").write_text(json.dumps(self.config))
        (self.stage / "state_out.json").write_text(json.dumps({"metrics": self.metrics}))

    def inspect(self):
        self.write()
        return gate.inspect(self.run, 20)

    def test_clean_three_corner_run_passes_and_records_hashes(self):
        report = self.inspect()
        self.assertEqual(report["status"], "PASS")
        self.assertEqual(len(report["corners"]), 3)
        self.assertEqual(len(report["sources"]["state_out.json"]["sha256"]), 64)

    def test_each_violation_fails_at_each_corner(self):
        for corner in gate.REQUIRED_CORNERS:
            for metric in gate.NONNEGATIVE + gate.ZERO:
                key = f"{metric}__corner:{corner}"
                with self.subTest(key=key):
                    self.metrics[key] = -0.001 if metric in gate.NONNEGATIVE else 1
                    self.assertEqual(self.inspect()["status"], "FAIL")
                    self.metrics[key] = 0

    def test_missing_or_invalid_metric_cannot_pass(self):
        key = f"timing__setup__wns__corner:{gate.REQUIRED_CORNERS[0]}"
        for invalid in (None, "0", True, float("nan"), float("inf"), -float("inf")):
            with self.subTest(value=invalid):
                self.metrics[key] = invalid
                self.assertEqual(self.inspect()["status"], "FAIL")
        del self.metrics[key]
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_aggregate_metrics_cannot_hide_a_missing_corner(self):
        self.metrics = {k: v for k, v in self.metrics.items() if "slow" not in k}
        self.metrics["timing__setup__wns"] = 0
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_config_must_keep_all_required_corners(self):
        self.config["STA_CORNERS"] = [gate.REQUIRED_CORNERS[0]]
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_extra_configured_corner_is_also_required(self):
        self.config["STA_CORNERS"].append("extra_corner")
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_clock_mismatch_cannot_pass(self):
        self.config["CLOCK_PERIOD"] = 40
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_preroute_metrics_cannot_substitute_for_routed_metrics(self):
        self.stage = self.run / "31-openroad-stamidpnr"
        self.stage.mkdir()
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_multiple_postroute_stages_are_ambiguous(self):
        (self.run / "99-openroad-stapostpnr").mkdir()
        self.assertEqual(self.inspect()["status"], "FAIL")

    def test_cli_returns_failure_and_saves_both_reports(self):
        key = f"timing__setup__wns__corner:{gate.REQUIRED_CORNERS[1]}"
        self.metrics[key] = -20.2
        self.write()
        result = subprocess.run([
            sys.executable, str(SCRIPT), str(self.run), "--clock-period", "20",
            "--json", str(self.run / "report.json"),
            "--markdown", str(self.run / "report.md"),
        ], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(json.loads((self.run / "report.json").read_text())["status"], "FAIL")
        self.assertIn("-20.2", (self.run / "report.md").read_text())

    def test_malformed_or_missing_state_fails(self):
        self.write()
        for content in ("{", "[]", '{"metrics": null}'):
            with self.subTest(content=content):
                (self.stage / "state_out.json").write_text(content)
                self.assertEqual(gate.inspect(self.run, 20)["status"], "FAIL")
        (self.stage / "state_out.json").unlink()
        self.assertEqual(gate.inspect(self.run, 20)["status"], "FAIL")


if __name__ == "__main__":
    unittest.main()
