#!/usr/bin/env python3
"""Unit tests for repro_report.py, visual_defects.py, suite_runner webhook, and CLI --seeds."""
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
import suite_runner  # noqa: E402
import visual_defects  # noqa: E402

try:
    from PIL import Image  # type: ignore
except ImportError:
    Image = None


def _make_jpeg_bytes(rgb: tuple[int, int, int], size=(120, 240)) -> bytes:
    if Image is None:
        return b""
    buf = io.BytesIO()
    Image.new("RGB", size, rgb).save(buf, format="JPEG")
    return buf.getvalue()


class TestVisualDefectsAndRepro(unittest.TestCase):
    def _create_sample_round(self, root: Path, *, include_blank: bool = True) -> Path:
        rdir = root / "run-20261219-103000"
        (rdir / "device").mkdir(parents=True)
        (rdir / "crash").mkdir(parents=True)
        (rdir / "run-status.json").write_text(json.dumps({
            "outcome": "passed", "evidence": "complete", "end_reason": "duration"
        }))
        (rdir / "run.log").write_text(
            "PEREGRINE_BUNDLE_ID=com.example.demo\n"
            "explore score steps 40 actions 20 clicks 15 change_rate 0.40 max_same_streak 5 outside_steps 0\n"
            "anomaly summary suspected_crash 0 ad_exit_close_requests 0 ad_exit_close_succeeded 0\n"
        )
        (rdir / "device" / "perf-process.jsonl").write_text(
            json.dumps({"pid": 10, "physFootprint": 100 * 1024 * 1024, "threadCount": 12, "timestamp": "2026-12-19T10:30:00+00:00"}) + "\n" +
            json.dumps({"pid": 10, "physFootprint": 210 * 1024 * 1024, "threadCount": 14, "timestamp": "2026-12-19T10:30:05+00:00"}) + "\n"
        )
        (rdir / "device" / "perf-report.txt").write_text("内存峰值 210.0 MiB\npid 10\n")
        (rdir / "device" / "peregrine-events.jsonl").write_text(
            "".join(json.dumps({"event_type": "action_start", "uptime": 100.0 + i}) + "\n" for i in range(5)) +
            json.dumps({"event_type": "hang_detected", "reason": "slow_step", "recovery": "restart", "activity": "HomeVC"}) + "\n"
        )

        # Create peregrine-shots.zip with error surface, infinite loading, and optional solid white blank frames
        shots_entries = [
            {"step": 1, "file": "0001-CLICK.jpg", "raw_file": "raw/0001-CLICK.jpg", "fingerprint": "fp-err", "nodes": 5, "act": "CLICK", "target": [10, 20, 40, 40], "text": "网络异常 请重试", "activity": "ErrorVC"},
            {"step": 2, "file": "0002-CLICK.jpg", "raw_file": "raw/0002-CLICK.jpg", "fingerprint": "fp-load", "nodes": 2, "act": "CLICK", "target": [50, 60, 40, 40], "text": "加载中", "activity": "LoadVC"},
            {"step": 3, "file": "0003-CLICK.jpg", "raw_file": "raw/0003-CLICK.jpg", "fingerprint": "fp-load", "nodes": 2, "act": "CLICK", "target": [50, 60, 40, 40], "text": "加载中", "activity": "LoadVC"},
            {"step": 4, "file": "0004-CLICK.jpg", "raw_file": "raw/0004-CLICK.jpg", "fingerprint": "fp-load", "nodes": 2, "act": "CLICK", "target": [50, 60, 40, 40], "text": "加载中", "activity": "LoadVC"},
            {"step": 5, "file": "0005-CLICK.jpg", "raw_file": "raw/0005-CLICK.jpg", "fingerprint": "fp-load", "nodes": 2, "act": "CLICK", "target": [50, 60, 40, 40], "text": "加载中", "activity": "LoadVC"},
        ]
        white_jpg = _make_jpeg_bytes((255, 255, 255)) if include_blank else b""
        with zipfile.ZipFile(rdir / "device" / "peregrine-shots.zip", "w") as zf:
            zf.writestr("peregrine-shots/index.jsonl", "\n".join(json.dumps(e, ensure_ascii=False) for e in shots_entries) + "\n")
            if white_jpg:
                for e in shots_entries:
                    zf.writestr("peregrine-shots/" + e["file"], white_jpg)
                    zf.writestr("peregrine-shots/" + e["raw_file"], white_jpg)
        return rdir

    def test_visual_defects_and_three_in_one_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = self._create_sample_round(Path(tmp), include_blank=True)
            res = visual_defects.scan_round_visual_defects(rdir, write_json=True)
            self.assertIn("error_surface", res["counts_by_kind"])
            self.assertIn("infinite_loading", res["counts_by_kind"])
            if Image is not None:
                self.assertIn("blank_screen", res["counts_by_kind"])
            self.assertTrue((rdir / "visual-defects.json").is_file())

            # regression_report should surface visual_defects and raise WARN
            parsed = rr.parse_round(rdir)
            self.assertGreaterEqual(parsed["visual_defects"], 2)
            self.assertEqual(parsed["verdict"], "WARN")
            self.assertTrue(any("visual_defects=" in r for r in parsed["reasons"]))

    def test_repro_report_html_and_replay_cases(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = self._create_sample_round(Path(tmp), include_blank=True)
            visual_defects.scan_round_visual_defects(rdir, write_json=True)
            out = repro_report.generate_repro_report(rdir, window=10)
            self.assertTrue(Path(out["html_path"]).is_file())
            self.assertTrue(Path(out["cases_path"]).is_file())
            # Should catch hang + memory_spike (+110 MiB) + visual defects
            self.assertGreaterEqual(out["incidents"], 3)
            self.assertEqual(out["steps_exported"], 5)
            html_text = Path(out["html_path"]).read_text(encoding="utf-8")
            self.assertIn("单步内存暴涨 +110.0 MiB", html_text)
            self.assertIn("svg", html_text)

            cases = json.loads(Path(out["cases_path"]).read_text(encoding="utf-8"))
            self.assertEqual(cases["steps"][0]["x"], 30.0)
            self.assertEqual(cases["steps"][0]["y"], 40.0)

    def test_suite_webhook_payload_and_seeds_forwarding(self):
        rows = [
            {"run_id": "run-1", "bundle_id": "com.a.app", "verdict": "PASS", "actions": 100, "median_ms": 15.0, "peak_mb": 200.0, "crashes": 0, "jetsam": 0, "visual_defects": 0, "reasons": []},
            {"run_id": "run-2", "bundle_id": "com.b.app", "verdict": "FAIL", "actions": 40, "median_ms": 28.0, "peak_mb": 650.0, "crashes": 1, "jetsam": 0, "visual_defects": 2, "reasons": ["crashes=1"]},
        ]
        base = [
            {"bundle_id": "com.b.app", "actions": 120, "peak_mb": 400.0},
        ]
        feishu = suite_runner.build_webhook_payload("https://open.feishu.cn/open-apis/bot/v2/hook/abc", rows, base)
        self.assertEqual(feishu["msg_type"], "interactive")
        self.assertEqual(feishu["card"]["header"]["template"], "red")
        txt = json.dumps(feishu["card"]["elements"], ensure_ascii=False)
        self.assertIn("PASS **1**", txt)
        self.assertIn("FAIL **1**", txt)
        self.assertIn("动作退化 120→40", txt)
        self.assertIn("内存上升 400.0→650.0MiB", txt)
        self.assertIn("visual_defects=2", txt)

        generic = suite_runner.build_webhook_payload("https://hooks.example.com/notify", rows, base)
        self.assertEqual(generic["counts"]["FAIL"], 1)

        cmd = suite_runner.build_cli_command({"bundle_id": "com.a.app", "duration": 5, "seeds": "seeds.txt"})
        self.assertIn("--seeds", cmd)
        self.assertIn("seeds.txt", cmd)


if __name__ == "__main__":
    unittest.main()
