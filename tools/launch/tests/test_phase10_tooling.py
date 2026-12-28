"""Offline unit tests for Phase 10 nightly links, Web UI suite jobs, memory leak classification, and AX backoff."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

LAUNCH_DIR = Path(__file__).resolve().parents[1]
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import issue_draft  # noqa: E402
import repro_report  # noqa: E402
import server  # noqa: E402
import suite_runner  # noqa: E402
import visual_diff  # noqa: E402


class TestPhase10Tooling(unittest.TestCase):
    def test_feishu_card_report_url_button_and_visual_diff_kwargs(self):
        payload = suite_runner.build_webhook_payload(
            "https://open.feishu.cn/open-apis/bot/v2/hook/test",
            rows=[{"run_id": "run-1", "bundle_id": "com.demo.app", "verdict": "PASS", "actions": 50, "median_ms": 15.0, "peak_mb": 120.0}],
            report_url="http://10.0.0.5:8080/api/suite-reports/suite-report-20261220.html",
        )
        self.assertEqual(payload["msg_type"], "interactive")
        self.assertEqual(payload["card"]["header"]["template"], "green")
        actions = [el for el in payload["card"]["elements"] if el.get("tag") == "action"]
        self.assertEqual(len(actions), 1)
        self.assertIn("suite-report-20261220.html", actions[0]["actions"][0]["url"])

        with tempfile.TemporaryDirectory() as td:
            b = Path(td) / "run-a"
            c = Path(td) / "run-b"
            b.mkdir()
            c.mkdir()
            out = Path(td) / "custom-diff.html"
            res = visual_diff.compare_rounds(b, c, html_out=out, threshold_pct=3.0)
            self.assertEqual(res["html_path"], str(out))
            self.assertEqual(res["flagged_pages"], 0)
            self.assertTrue(out.is_file())

    def test_suite_job_manager_validation_and_idle_status(self):
        mgr = server.SuiteJobManager()
        st = mgr.status()
        self.assertFalse(st["running"])
        with self.assertRaises(ValueError):
            mgr.start("../etc/passwd")
        with self.assertRaises(FileNotFoundError):
            mgr.start("nonexistent-suite.json")

    def test_memory_leak_classification_vs_initial_load(self):
        # FeedVC is revisited 4 times with memory steadily climbing 120 -> 140 -> 165 -> 195 MiB (suspected_leak)
        # SplashVC is visited once at 260 MiB (initial_load, must NOT be flagged as leak)
        perf_series = [(0.0, 120.0), (10.0, 140.0), (20.0, 260.0), (30.0, 165.0), (40.0, 195.0)]
        shots = [
            {"step": 1, "activity": "FeedVC"},
            {"step": 2, "activity": "FeedVC"},
            {"step": 3, "activity": "SplashVC"},
            {"step": 4, "activity": "FeedVC"},
            {"step": 5, "activity": "FeedVC"},
        ]
        leaks = repro_report.classify_memory_leaks(perf_series, shots)
        self.assertEqual(len(leaks), 1)
        self.assertEqual(leaks[0]["activity"], "FeedVC")
        self.assertEqual(leaks[0]["classification"], "suspected_leak")
        self.assertGreaterEqual(leaks[0]["net_growth_mb"], 70.0)

        with tempfile.TemporaryDirectory() as td:
            rd = Path(td) / "run-20261220-210000"
            (rd / "device").mkdir(parents=True)
            (rd / "device" / "peregrine-events.jsonl").write_text(
                json.dumps({"event_type": "task_start", "result": "com.demo.leak", "uptime": 1.0}) + "\n",
                encoding="utf-8",
            )
            draft = issue_draft.build_issue_draft(rd, repro_data={"memory_leaks": leaks})
            self.assertIn("疑似内存泄漏页面", draft["body"])
            self.assertIn("FeedVC", draft["body"])

    def test_step_screen_pure_canvas_ax_backoff_contract(self):
        src = (LAUNCH_DIR.parents[1] / "Peregrine" / "peregrine-runner" / "screen" / "PGStepScreen.m").read_text(encoding="utf-8")
        self.assertIn("_pixelFallbackAXBackoffCount", src)
        self.assertIn("XCUIApplicationStateRunningForeground", src)


if __name__ == "__main__":
    unittest.main()
