#!/usr/bin/env python3
"""Unit tests for Phase 5 tooling: multi-device pool, retry semantics,
cross-run trend alerts/HTML, and one-click bug issue draft generation."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "launch"))

import issue_draft  # noqa: E402
import repro_report  # noqa: E402
import suite_runner  # noqa: E402
import trend_report  # noqa: E402


class TestPhase5Tooling(unittest.TestCase):
    def test_multi_device_pool_and_retry_guard(self):
        pool = suite_runner.resolve_device_pool(None, "UDID-1, UDID-2, UDID-1", False)
        self.assertEqual(pool, ["UDID-1", "UDID-2"])
        self.assertEqual(suite_runner.resolve_device_pool("UDID-A", None, False), ["UDID-A"])
        self.assertEqual(suite_runner.resolve_device_pool(None, None, False), [None])

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Complete evidence with a real crash must NOT retry
            complete_dir = root / "run-20261220-010000"
            complete_dir.mkdir()
            (complete_dir / "run-status.json").write_text(json.dumps({"outcome": "failed", "evidence": "complete"}))
            self.assertFalse(suite_runner.should_retry_round(complete_dir))

            # Incomplete evidence SHOULD retry
            inc_dir = root / "run-20261220-010500"
            inc_dir.mkdir()
            (inc_dir / "run-status.json").write_text(json.dumps({"outcome": "failed", "evidence": "incomplete"}))
            self.assertTrue(suite_runner.should_retry_round(inc_dir))
            self.assertTrue(suite_runner.should_retry_round(None))

    def test_trend_alerts_and_html_dashboard(self):
        pts = [
            {"run_id": "run-1", "verdict": "PASS", "actions_per_min": 20.0, "peak_mb": 100.0, "median_ms": 14.0, "change_rate": 0.5, "crashes": 0, "visual_defects": 0},
            {"run_id": "run-2", "verdict": "PASS", "actions_per_min": 20.0, "peak_mb": 130.0, "median_ms": 18.0, "change_rate": 0.4, "crashes": 0, "visual_defects": 0},
            {"run_id": "run-3", "verdict": "WARN", "actions_per_min": 12.0, "peak_mb": 170.0, "median_ms": 23.0, "change_rate": 0.3, "crashes": 0, "visual_defects": 1},
        ]
        alerts = trend_report.detect_trend_alerts(pts)
        self.assertTrue(any("内存连续3轮上涨" in a for a in alerts))
        self.assertTrue(any("吞吐下降" in a for a in alerts))
        self.assertTrue(any("推理耗时连涨" in a for a in alerts))
        self.assertTrue(any("视觉异常" in a for a in alerts))

        html_doc = trend_report.render_trends_html({
            "total_apps": 1,
            "apps": [{"bundle_id": "com.example.app", "run_count": 3, "latest_verdict": "WARN", "alerts": alerts, "points": pts}],
        })
        self.assertIn("com.example.app", html_doc)
        self.assertIn("<svg", html_doc)

    def test_issue_draft_and_repro_html_copy_button(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "run-20261220-020000"
            (rdir / "device").mkdir(parents=True)
            (rdir / "crash").mkdir(parents=True)
            (rdir / "run-status.json").write_text(json.dumps({"outcome": "passed", "evidence": "complete", "end_reason": "duration"}))
            (rdir / "run.log").write_text(
                "PEREGRINE_BUNDLE_ID=com.example.buggy\n"
                "explore score steps 50 actions 30 clicks 20 change_rate 0.45 max_same_streak 4 outside_steps 0\n"
                "anomaly summary suspected_crash 1 ad_exit_close_requests 0 ad_exit_close_succeeded 0\n"
            )
            (rdir / "crash" / "crash-report.md").write_text("# Crash\ncrashes: 1\nEXC_BAD_ACCESS at 0x0\n")

            out = repro_report.generate_repro_report(rdir)
            html_doc = Path(out["html_path"]).read_text(encoding="utf-8")
            self.assertIn("copy-issue", html_doc)
            self.assertIn("cli.py replay", html_doc)

            draft = issue_draft.build_issue_draft(rdir)
            self.assertIn("[Peregrine][FAIL] com.example.buggy", draft["title"])
            self.assertIn("EXC_BAD_ACCESS", draft["body"])
            self.assertIn("cli.py replay", draft["body"])


if __name__ == "__main__":
    unittest.main()
