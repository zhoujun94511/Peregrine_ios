"""Exercise the production planner against an action-dependent environment."""
import json
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]


@unittest.skipUnless(platform.system() == "Darwin", "requires Xcode and Foundation")
class ExplorationBenchmarkTests(unittest.TestCase):
    def test_closed_loop_oracles_receipts_and_reproducibility(self):
        with tempfile.TemporaryDirectory(prefix="peregrine-benchmark-contract-") as folder:
            output = Path(folder) / "report.json"
            process = subprocess.run(
                [sys.executable, str(ROOT / "tools/launch/exploration_benchmark.py"),
                 "--seeds", "7,19", "--output", str(output)],
                capture_output=True, text=True, timeout=180, cwd=ROOT,
            )
            self.assertEqual(process.returncode, 0, process.stderr[-6000:])
            report = json.loads(output.read_text(encoding="utf-8"))
        self.assertTrue(report["reproducibility"]["byte_identical_second_run"])
        self.assertTrue(report["build"]["temporary_build_removed"])
        self.assertEqual(report["build"]["warning_lines"], 0)
        self.assertEqual(report["seeds"], [7, 19])
        self.assertEqual(
            {environment["name"] for environment in report["environments"]},
            {"branching", "dynamic_local", "round_trip", "search_control",
             "primary_navigation", "long_press_hidden", "input_reset", "multi_input_reset"},
        )
        for environment in report["environments"]:
            with self.subTest(environment=environment["name"]):
                oracle = environment["oracle"]
                self.assertTrue(oracle["pages"])
                self.assertTrue(oracle["branches"])
                for run in environment["runs"]:
                    self.assertIn(run["policy"], report["policies"])
                    self.assertLessEqual(run["metrics"]["simulated_ms"], 30000)
                    self.assertLessEqual(len(run["trace"]), 48)
                    self.assertLessEqual(set(run["metrics"]["pages"]), set(oracle["pages"]))
                    self.assertLessEqual(set(run["metrics"]["branches"]), set(oracle["branches"]))
                    self.assertEqual(run["metrics"]["protected_strategy_calls"], 0)
                    self.assertEqual(run["metrics"]["branches_per_budget_minute"], len(run["metrics"]["branches"]) * 2)
                    timeline = run["metrics"]["branch_discovery_timeline"]
                    self.assertEqual([row["branches"] for row in timeline], list(range(1, len(run["metrics"]["branches"]) + 1)))
                    self.assertEqual(sorted(row["simulated_ms"] for row in timeline), [row["simulated_ms"] for row in timeline])


if __name__ == "__main__":
    unittest.main()
