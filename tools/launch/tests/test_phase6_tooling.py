#!/usr/bin/env python3
"""Unit tests for Phase 6 tooling: --ipa & app_version tracking, cross-run
defect fingerprint ledger, and page transition SVG graph."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "launch"))

import defect_ledger  # noqa: E402
import regression_report as rr  # noqa: E402
import repro_report  # noqa: E402
import suite_runner  # noqa: E402


class TestPhase6Tooling(unittest.TestCase):
    def test_ipa_forwarding_and_app_version_parsing(self):
        cmd = suite_runner.build_cli_command({"bundle_id": "com.example.app", "duration": 5, "ipa": "/tmp/app.ipa"})
        self.assertIn("--ipa", cmd)
        self.assertIn("/tmp/app.ipa", cmd)

        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "run-20261220-120000"
            (rdir / "device").mkdir(parents=True)
            (rdir / "run-status.json").write_text(json.dumps({"outcome": "passed", "evidence": "complete", "end_reason": "duration"}))
            (rdir / "run.log").write_text(
                "PEREGRINE_BUNDLE_ID=com.example.app\n"
                "PEREGRINE_APP_VERSION=2.4.1\n"
                "explore score steps 20 actions 10 clicks 8 change_rate 0.50 max_same_streak 2 outside_steps 0\n"
            )
            parsed = rr.parse_round(rdir)
            self.assertEqual(parsed["app_version"], "2.4.1")

    def test_defect_ledger_new_vs_known_and_webhook_summary(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ledger = root / "defect-ledger.json"

            r1 = root / "run-20261220-100000"
            (r1 / "crash").mkdir(parents=True)
            (r1 / "crash" / "crash-summary.json").write_text(json.dumps({
                "crashes": 1, "jetsam": 0, "groups": [{"exception": "EXC_BAD_ACCESS", "top_frame": "HomeVC::tap"}]
            }))
            s1 = defect_ledger.update_ledger([(r1, "com.example.app")], ledger, write=True)
            self.assertEqual(s1["new_count"], 1)
            self.assertEqual(s1["known_count"], 0)

            # Second round with exact same crash signature should classify as known (seen_count=2)
            r2 = root / "run-20261220-110000"
            (r2 / "crash").mkdir(parents=True)
            (r2 / "crash" / "crash-summary.json").write_text(json.dumps({
                "crashes": 1, "jetsam": 0, "groups": [{"exception": "EXC_BAD_ACCESS", "top_frame": "HomeVC::tap"}]
            }))
            s2 = defect_ledger.update_ledger([(r2, "com.example.app")], ledger, write=True)
            self.assertEqual(s2["new_count"], 0)
            self.assertEqual(s2["known_count"], 1)
            self.assertEqual(s2["known_defects"][0]["seen_count"], 2)

            payload = suite_runner.build_webhook_payload(
                "https://open.feishu.cn/open-apis/bot/v2/hook/test",
                [{"run_id": r1.name, "bundle_id": "com.example.app", "verdict": "FAIL", "actions": 10, "median_ms": 15.0, "peak_mb": 100.0, "crashes": 1, "jetsam": 0, "visual_defects": 0, "reasons": ["crashes=1"]}],
                defect_summary=s1,
            )
            self.assertEqual(payload["msg_type"], "interactive")
            self.assertEqual(payload["card"]["header"]["template"], "red")
            card_blob = json.dumps(payload, ensure_ascii=False)
            self.assertIn("🆕 新增 **1**", card_blob)

    def test_page_transition_graph_and_svg(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "run-20261220-121000"
            (rdir / "device").mkdir(parents=True)
            (rdir / "run-status.json").write_text(json.dumps({"outcome": "passed", "evidence": "complete", "end_reason": "duration"}))
            (rdir / "run.log").write_text("PEREGRINE_BUNDLE_ID=com.example.nav\nexplore score steps 10 actions 4 clicks 4 change_rate 0.75 max_same_streak 1 outside_steps 0\n")
            (rdir / "device" / "peregrine-events.jsonl").write_text(
                "\n".join(json.dumps({"event_type": "action_start", "activity": a}) for a in ("HomeVC", "FeedVC", "DetailVC", "HomeVC")) + "\n"
            )
            graph = repro_report.build_page_transition_graph(rdir)
            self.assertEqual(graph["total_unique_pages"], 3)
            self.assertEqual(len(graph["edges"]), 3)
            out = repro_report.generate_repro_report(rdir)
            html_doc = Path(out["html_path"]).read_text(encoding="utf-8")
            self.assertIn("页面覆盖与跳转路径图", html_doc)
            self.assertIn("Page transition graph", html_doc)


if __name__ == "__main__":
    unittest.main()
