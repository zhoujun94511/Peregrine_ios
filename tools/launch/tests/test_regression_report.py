"""Unit tests for tools/launch/regression_report.py."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

LAUNCH_DIR = Path(__file__).resolve().parents[1]
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import regression_report as rr


def _write_synthetic_round(
    root: Path,
    run_id: str,
    *,
    bundle_id: str = "com.example.game",
    actions: int = 120,
    steps: int = 150,
    change_rate: float = 0.65,
    max_same_streak: int = 8,
    outside_steps: int = 5,
    durations_ms: list[float] | None = None,
    crashes: int = 0,
    purchase_clicks: int = 0,
    end_reason: str = "duration",
) -> Path:
    rdir = root / run_id
    (rdir / "device").mkdir(parents=True, exist_ok=True)
    (rdir / "crash").mkdir(parents=True, exist_ok=True)
    (rdir / "run-status.json").write_text(
        json.dumps({"evidence": "complete", "end_reason": end_reason, "outcome": "passed"}),
        encoding="utf-8",
    )
    (rdir / f"{run_id}.log").write_text(
        f"PEREGRINE_BUNDLE_ID={bundle_id}\n"
        f"visual model loaded PGVisualIconDetector.mlmodelc (unified 16 classes; per-class thresholds active)\n"
        f"anomaly summary suspected_crash {crashes} ad_exit_close_requests 4 ad_exit_close_succeeded 4\n"
        f"explore score steps {steps} actions {actions} change_rate {change_rate:.2f} "
        f"max_same_streak {max_same_streak} outside_steps {outside_steps} clicks 90\n",
        encoding="utf-8",
    )
    (rdir / "device" / "perf-report.txt").write_text(
        "内存峰值 412.5 MiB，18:00:00\n"
        "  pid 1001  18:00:00 至 18:05:00  起 120.0 MiB  止 380.0 MiB  峰 412.5 MiB\n",
        encoding="utf-8",
    )
    events = [
        {"event_type": "task_start", "uptime": 1000.0},
    ]
    for idx, ms in enumerate(durations_ms or [22.0, 14.0, 16.0, 18.0]):
        events.append(
            {
                "event_type": "observation_visual_detector",
                "uptime": 1010.0 + idx * 10.0,
                "cache_hit": False,
                "duration_ms": ms,
                "classes": {"close_icon": 1, "purchase_cta": 1},
            }
        )
    for _ in range(purchase_clicks):
        events.append({"event_type": "purchase_click", "uptime": 1200.0})
    events.append({"event_type": "task_end", "uptime": 1300.0})
    (rdir / "device" / "peregrine-events.jsonl").write_text(
        "\n".join(json.dumps(e) for e in events) + "\n",
        encoding="utf-8",
    )
    return rdir


class RegressionReportTests(unittest.TestCase):
    def test_parse_round_pass_and_diff_markdown(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bdir = _write_synthetic_round(root, "run-base", actions=60, change_rate=0.30, outside_steps=40, durations_ms=[30.0, 20.0, 22.0])
            cdir = _write_synthetic_round(root, "run-curr", actions=150, change_rate=0.72, outside_steps=6, durations_ms=[22.0, 15.0, 16.0])
            base = rr.parse_round(bdir)
            curr = rr.parse_round(cdir)
            self.assertEqual(curr["verdict"], "PASS")
            self.assertAlmostEqual(curr["actions_per_min"], 30.0, places=1)
            self.assertEqual(curr["median_ms"], 15.5)
            self.assertEqual(curr["class_counts"]["close_icon"], 3)
            self.assertEqual(curr["peak_mb"], 412.5)
            md = rr.format_markdown([curr], [base])
            self.assertIn("Baseline Diff", md)
            self.assertIn("+18.0", md)

    def test_fail_and_warn_gates(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fdir = _write_synthetic_round(root, "run-fail", purchase_clicks=1)
            wdir = _write_synthetic_round(root, "run-warn", max_same_streak=75, durations_ms=[20.0, 15.0, 16.0, 112.0])
            self.assertEqual(rr.parse_round(fdir)["verdict"], "FAIL")
            warn = rr.parse_round(wdir)
            self.assertEqual(warn["verdict"], "WARN")
            self.assertIn("max_same_streak=75", warn["warn_reasons"])
            self.assertIn("ge100_frames=1", warn["warn_reasons"])

    def test_suite_runner_manifest_and_crash_summary_json(self):
        import suite_runner as sr

        entries = sr.load_suite_entries(None, ["com.zhihu.ios:10", "com.happyelements.1OSAnimal:5"])
        self.assertEqual(len(entries), 2)
        self.assertEqual(entries[0]["duration"], 10)
        cmd = sr.build_cli_command(entries[1], perf=True, shots="change", keep=0)
        self.assertIn("com.happyelements.1OSAnimal", cmd)
        self.assertIn("--perf", cmd)
        self.assertIn("change", cmd)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            rdir = _write_synthetic_round(root, "run-json-crash", crashes=0)
            (rdir / "crash" / "crash-summary.json").write_text(
                json.dumps({"crashes": 2, "jetsam": 1, "signatures": 1}),
                encoding="utf-8",
            )
            parsed = rr.parse_round(rdir)
            self.assertEqual(parsed["crashes"], 2)
            self.assertEqual(parsed["jetsam"], 1)
            self.assertEqual(parsed["verdict"], "FAIL")

    def test_flywheel_v2_flags_and_crash_dsym_helpers(self):
        fw_src = (LAUNCH_DIR.parent / "vision" / "vision_flywheel.py").read_text(encoding="utf-8")
        for flag in ("--backbone", "--init-weights", "--copypaste-prob", "--nms-conf", "--auto-prelabel"):
            self.assertIn(flag, fw_src)
        crash_src = (
            (LAUNCH_DIR.parent / "crash" / "collect.py").read_text(encoding="utf-8")
            + "\n"
            + (LAUNCH_DIR.parent / "crash" / "crash_report_writer.py").read_text(encoding="utf-8")
        )
        self.assertIn("def build_dsym_index(", crash_src)
        self.assertIn("def symbolicate_frame_with_atos(", crash_src)
        self.assertIn("crash-summary.json", crash_src)


if __name__ == "__main__":
    unittest.main()
