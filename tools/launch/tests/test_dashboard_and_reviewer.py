#!/usr/bin/env python3
"""Tests for Web UI report APIs, SessionPool, and Gold Label Reviewer."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "launch"))
sys.path.insert(0, str(ROOT / "tools" / "vision"))

import gold_reviewer  # noqa: E402
import server  # noqa: E402


class TestDashboardAPIs(unittest.TestCase):
    def test_list_and_load_run_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            rounds = Path(tmp)
            r1 = rounds / "run-20261219-090000"
            (r1 / "device").mkdir(parents=True)
            (r1 / "crash").mkdir(parents=True)
            (r1 / "run-status.json").write_text(json.dumps({"outcome": "passed", "evidence": "complete", "end_reason": "duration"}))
            (r1 / "run.log").write_text(
                "PEREGRINE_BUNDLE_ID=com.example.app\n"
                "explore score steps 100 actions 80 clicks 60 change_rate 0.50 max_same_streak 4 outside_steps 0\n"
                "anomaly summary suspected_crash 0 ad_exit_close_requests 0 ad_exit_close_succeeded 0\n"
            )
            (r1 / "device" / "perf-report.txt").write_text("内存峰值 128.5 MiB\npid 42\n")
            (r1 / "crash" / "crash-report.md").write_text("# Crash Report\ncrashes: 0\njetsam: 0\n")

            runs = server.list_recent_runs(limit=10, rounds_dir=rounds)
            self.assertEqual(len(runs), 1)
            self.assertEqual(runs[0]["run_id"], "run-20261219-090000")
            self.assertEqual(runs[0]["bundle_id"], "com.example.app")
            self.assertEqual(runs[0]["verdict"], "PASS")

            report = server.load_run_report("run-20261219-090000", rounds_dir=rounds)
            self.assertIn("128.5 MiB", report["perf_report"])
            self.assertIn("Crash Report", report["crash_report"])

            with self.assertRaises(ValueError):
                server.load_run_report("../etc/passwd", rounds_dir=rounds)
            with self.assertRaises(FileNotFoundError):
                server.load_run_report("run-20261219-099999", rounds_dir=rounds)

    def test_session_pool_default_and_multi_udid(self):
        class FakeSession:
            def __init__(self, udid=""):
                self.prefs = {"udid": udid}

            def status(self):
                return {"udid": self.prefs.get("udid", ""), "running": False, "bundleId": "", "outcome": ""}

        default = FakeSession("UDID-A")
        pool = server.SessionPool(default)
        self.assertIs(pool.for_udid(""), default)
        self.assertIs(pool.for_udid("UDID-A"), default)
        summaries = pool.summaries()
        self.assertEqual(len(summaries), 1)
        self.assertTrue(summaries[0]["default"])


    def test_session_pool_read_paths_never_fall_back_to_another_devices_session(self):
        class FakeSession:
            def __init__(self, udid=""):
                self.prefs = {"udid": udid}

        default = FakeSession("UDID-A")
        pool = server.SessionPool(default)
        # Unknown device with create=False must NOT resolve to device A's session (stop/status/export safety).
        self.assertIsNone(pool.for_udid("UDID-B", create=False))
        self.assertIs(pool.for_udid("UDID-A", create=False), default)
        self.assertIs(pool.for_udid("", create=False), default)

    def test_host_allowed_idle_status_and_stop_contracts(self):
        import os
        from unittest import mock

        # Runtime test of _host_allowed: malformed Host returns False (no ValueError),
        # PEREGRINE_ALLOWED_HOSTS strips :port / [...].
        fake = object.__new__(server.Handler)
        fake.headers = {"Host": "[invalid"}
        self.assertFalse(fake._host_allowed())
        with mock.patch.dict(os.environ, {"PEREGRINE_ALLOWED_HOSTS": "host.corp:8765, [fd00::1]"}):
            fake.headers = {"Host": "host.corp:8765"}
            self.assertTrue(fake._host_allowed())
            fake.headers = {"Host": "[fd00::1]:9999"}
            self.assertTrue(fake._host_allowed())
            fake.headers = {"Host": "evil.example:8765"}
            self.assertFalse(fake._host_allowed())

        # Runtime test of _idle_status: zero disk I/O, never leaks another device's bundleId.
        idle = fake._idle_status("00000001-0000000000000001")
        self.assertEqual(idle["udid"], "00000001-0000000000000001")
        self.assertEqual(idle["bundleId"], "")
        self.assertFalse(idle["running"])
        self.assertEqual(fake._idle_status("junk-udid")["udid"], "")

        launch = ROOT / "tools" / "launch"
        suite_src = (launch / "suite_runner.py").read_text(encoding="utf-8")
        self.assertNotIn("active_procs_lock", suite_src)
        self.assertIn("if stop_requested.is_set():\n        print(\"[suite] stopped by signal; skipping postprocess and webhook\", flush=True)\n        return 130", suite_src)
        gate = (ROOT / "Peregrine/peregrine-runner/gate/PGAlertGate.m").read_text(encoding="utf-8")
        self.assertIn("PGAlertGateSheetStreak <= PGAlertGateNoTargetEscalationLimit;", gate)
        self.assertIn("if(isAppPrompt && [self alertStreaksWithinEscalationLimit]) [self noteAppQueryFailure:NO];", gate)
        self.assertNotIn("        if(isAppPrompt) [self noteAppQueryFailure:NO];\n        return NO;", gate)
        det = (ROOT / "Peregrine/peregrine-runner/screen/PGVisualIconDetector.m").read_text(encoding="utf-8")
        self.assertIn("res.visualEvidence = [evidence copy];", det)


class TestGoldReviewer(unittest.TestCase):
    def test_parse_format_list_and_save(self):
        with tempfile.TemporaryDirectory() as tmp:
            ds = Path(tmp)
            (ds / "classes.txt").write_text("close_icon\nskip_icon\n")
            (ds / "images" / "val").mkdir(parents=True)
            (ds / "labels" / "val").mkdir(parents=True)
            (ds / "images" / "val" / "frame_01.png").write_bytes(b"\x89PNG\r\n\x1a\n")
            (ds / "labels" / "val" / "frame_01.txt").write_text("0 0.5 0.5 0.1 0.1\n")

            classes = gold_reviewer.load_class_names(ds)
            self.assertEqual(classes, ["close_icon", "skip_icon"])

            unreviewed = gold_reviewer.list_dataset_items(ds, split="val", mode="unreviewed")
            self.assertEqual(len(unreviewed), 1)
            self.assertFalse(unreviewed[0]["is_gold"])

            saved = gold_reviewer.save_gold_labels(
                ds, "val", "frame_01", [{"cls": 1, "cx": 0.25, "cy": 0.25, "w": 0.2, "h": 0.2}], num_classes=2
            )
            self.assertTrue(saved.is_file())
            self.assertEqual(gold_reviewer.list_dataset_items(ds, split="val", mode="unreviewed"), [])
            gold_items = gold_reviewer.list_dataset_items(ds, split="val", mode="gold")
            self.assertEqual(len(gold_items), 1)
            self.assertTrue(gold_items[0]["is_gold"])

            with self.assertRaises(ValueError):
                gold_reviewer.save_gold_labels(ds, "val", "../escape", [], num_classes=2)
            with self.assertRaises(ValueError):
                gold_reviewer.format_yolo_boxes([{"cls": 99, "cx": 0.5, "cy": 0.5, "w": 0.1, "h": 0.1}], num_classes=2)


if __name__ == "__main__":
    unittest.main()
