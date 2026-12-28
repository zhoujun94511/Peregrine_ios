#!/usr/bin/env python3
"""Unit tests for Phase 7: --pause-for-login, FPS drop Top-5 attribution & P10,
visual_diff Before/After comparator, and Web UI /api/suites + /api/defects helpers."""
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "launch"))

import regression_report as rr  # noqa: E402
import repro_report  # noqa: E402
import server  # noqa: E402
import suite_runner  # noqa: E402
import visual_diff  # noqa: E402

try:
    from PIL import Image  # type: ignore
except ImportError:
    Image = None


def _jpg(rgb):
    if Image is None:
        return b"\xff\xd8\xff\xd9"
    buf = io.BytesIO()
    Image.new("RGB", (120, 240), rgb).save(buf, format="JPEG")
    return buf.getvalue()


class TestPhase7Tooling(unittest.TestCase):
    def test_pause_for_login_forwarding(self):
        cmd = suite_runner.build_cli_command({"bundle_id": "com.example.app", "duration": 5, "pause_for_login": 45})
        self.assertIn("--pause-for-login", cmd)
        self.assertIn("45", cmd)

    def test_fps_p10_and_drop_attribution(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = Path(tmp) / "run-20261220-130000"
            (rdir / "device").mkdir(parents=True)
            (rdir / "run-status.json").write_text(json.dumps({"outcome": "passed", "evidence": "complete", "end_reason": "duration"}))
            (rdir / "run.log").write_text("PEREGRINE_BUNDLE_ID=com.example.fps\nexplore score steps 20 actions 10 clicks 8 change_rate 0.5 max_same_streak 2 outside_steps 0\n")
            base_iso = [
                (0, "2026-12-20T05:00:00+00:00"),
                (60, "2026-12-20T05:00:01+00:00"),
                (58, "2026-12-20T05:00:02+00:00"),
                (22, "2026-12-20T05:00:05+00:00"),
                (60, "2026-12-20T05:00:06+00:00"),
            ]
            (rdir / "device" / "perf-fps.jsonl").write_text(
                "\n".join(json.dumps({"fps": f, "timestamp": ts}) for f, ts in base_iso) + "\n"
            )
            parsed = rr.parse_round(rdir)
            self.assertEqual(parsed["fps_low_count"], 1)
            self.assertEqual(parsed["fps_p10"], 22.0)

            fps_series = repro_report.load_fps_series(rdir)
            epoch_at_5 = fps_series[3]["epoch"]
            drops = repro_report.attribute_fps_drops(
                fps_series,
                [{"step": 7, "time": int((epoch_at_5 - 2.0) * 1000), "act": "SWIPE_UP", "text": "Feed", "activity": "FeedVC"}],
            )
            self.assertEqual(len(drops), 1)
            self.assertEqual(drops[0]["fps"], 22.0)
            self.assertEqual(drops[0]["step"], 7)

    def test_visual_diff_pairs_activities_and_computes_delta(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, color in (("run-20261220-100000", (20, 20, 20)), ("run-20261220-110000", (230, 230, 230))):
                rdir = root / name
                (rdir / "device").mkdir(parents=True)
                with zipfile.ZipFile(rdir / "device" / "peregrine-shots.zip", "w") as zf:
                    zf.writestr("peregrine-shots/index.jsonl", json.dumps({"step": 1, "activity": "HomeVC", "file": "0001.jpg", "raw_file": "raw/0001.jpg"}) + "\n")
                    zf.writestr("peregrine-shots/raw/0001.jpg", _jpg(color))
            out_html = root / "diff.html"
            res = visual_diff.compare_rounds(root / "run-20261220-100000", root / "run-20261220-110000", out_html=out_html)
            self.assertEqual(res["matched_pages"], 1)
            self.assertTrue(out_html.is_file())
            if Image is not None:
                self.assertGreater(res["top_changes"][0]["changed_pct"], 90.0)

    def test_server_suites_and_defect_ledger_helpers(self):
        suites = server.list_suite_templates()
        self.assertGreaterEqual(len(suites), 3)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "defect-ledger.json").write_text(json.dumps({
                "sig1": {"signature": "sig1", "bundle_id": "com.a", "kind": "crash", "title": "EXC", "last_seen": "run-2", "seen_count": 2}
            }))
            loaded = server.load_defect_ledger(root)
            self.assertEqual(loaded["total"], 1)
            self.assertEqual(loaded["items"][0]["signature"], "sig1")


if __name__ == "__main__":
    unittest.main()
