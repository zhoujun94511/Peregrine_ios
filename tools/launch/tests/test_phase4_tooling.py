#!/usr/bin/env python3
"""Unit tests for Phase 4 tooling: balanced train curation, Gold rare priority,
memory growth attribution, cli.py replay/doctor, and standard suite manifests."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "launch"))
sys.path.insert(0, str(ROOT / "tools" / "vision"))

import cli  # noqa: E402
import clean_dataset_noise as cdn  # noqa: E402
import gold_reviewer  # noqa: E402
import repro_report  # noqa: E402
import suite_runner  # noqa: E402
import train_unified_detector as tud  # noqa: E402
import vision_flywheel as vf  # noqa: E402


class TestPhase4Tooling(unittest.TestCase):
    def test_curate_balanced_train_rows_protects_gold_and_rare(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            rows = []
            # 2 gold frames
            for i in range(2):
                lbl = d / f"gold_{i}.txt"
                lbl.write_text("0 0.5 0.5 0.1 0.1\n")
                rows.append((d / f"gold_{i}.jpg", lbl, True))
            # 3 rare-class frames (class 6 = close_icon in v2)
            for i in range(3):
                lbl = d / f"rare_{i}.txt"
                lbl.write_text("6 0.9 0.1 0.05 0.05\n")
                rows.append((d / f"rare_{i}.jpg", lbl, False))
            # 10 generic-only frames (class 0 = button_text)
            for i in range(10):
                lbl = d / f"gen_{i}.txt"
                lbl.write_text("0 0.5 0.5 0.2 0.1\n")
                rows.append((d / f"gen_{i}.jpg", lbl, False))

            curated, stats = tud.curate_balanced_train_rows(
                rows, 384, 640, safety_ids={6}, rare_ids={7}, max_generic_only=4, gold_repeat=5
            )
            self.assertEqual(stats["gold_unique"], 2)
            self.assertEqual(stats["gold_effective"], 10)
            self.assertEqual(stats["priority_kept"], 3)
            self.assertEqual(stats["generic_kept"], 4)
            self.assertEqual(len(curated), 17)

    def test_gold_reviewer_rare_priority_sorts_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            ds = Path(tmp)
            (ds / "classes.txt").write_text("button_text\nclose_icon\n")
            (ds / "images" / "val").mkdir(parents=True)
            (ds / "labels" / "val").mkdir(parents=True)
            for name, cls_id in (("a_generic", 0), ("z_rare", 1)):
                (ds / "images" / "val" / f"{name}.png").write_bytes(b"\x89PNG\r\n\x1a\n")
                (ds / "labels" / "val" / f"{name}.txt").write_text(f"{cls_id} 0.5 0.5 0.1 0.1\n")

            items = gold_reviewer.list_dataset_items(ds, split="val", mode="unreviewed", priority="rare")
            self.assertEqual([i["stem"] for i in items], ["z_rare", "a_generic"])

    def test_memory_attribution_and_replay_config(self):
        base_ts = 1797604400.0
        series = [
            {"t": 0.0, "epoch": base_ts, "mb": 100.0, "pid": 1, "threads": 10},
            {"t": 5.0, "epoch": base_ts + 5.0, "mb": 145.5, "pid": 1, "threads": 12},
            {"t": 10.0, "epoch": base_ts + 10.0, "mb": 147.0, "pid": 1, "threads": 12},
        ]
        shots = [
            {"step": 3, "time": int((base_ts + 3.0) * 1000), "act": "CLICK", "text": "Open Gallery", "activity": "GalleryVC"},
        ]
        top = repro_report.attribute_memory_growth(series, shots, min_delta_mb=5.0, top_k=5)
        self.assertEqual(len(top), 1)
        self.assertEqual(top[0]["delta_mb"], 45.5)
        self.assertEqual(top[0]["step"], 3)
        self.assertEqual(top[0]["activity"], "GalleryVC")

        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "repro-cases.json"
            p.write_text(json.dumps({
                "run_id": "run-1",
                "bundle_id": "com.example.app",
                "steps": [{"step": 1, "act": "CLICK", "x": 120.0, "y": 240.0, "text": "Next"}],
            }))
            cfg = repro_report.build_replay_cases_config(p, step_gap_seconds=3)
            self.assertEqual(cfg["bundle_id"], "com.example.app")
            self.assertEqual(cfg["cases"][0]["time"], 3)
            self.assertEqual(cfg["cases"][0]["x"], 120.0)

    def test_doctor_checks_and_standard_suite_templates(self):
        checks = cli.run_doctor_checks()
        names = {c["name"] for c in checks}
        self.assertIn("visual_model", names)
        vm = next(c for c in checks if c["name"] == "visual_model")
        self.assertEqual(vm["status"], "PASS")

        suites_dir = ROOT / "tools" / "launch" / "suites"
        for fname, expected_min in (("smoke-3apps.json", 3), ("nightly-8apps.json", 8), ("ad-heavy.json", 3)):
            entries = suite_runner.load_suite_entries(suites_dir / fname, None)
            self.assertGreaterEqual(len(entries), expected_min)

    def test_clean_dataset_noise_reverts_run_clip_and_preserves_gold_and_ios1k(self):
        with tempfile.TemporaryDirectory() as tmp:
            ds = Path(tmp)
            classes = [
                "button_text", "icon_button", "tab_item", "list_card", "text_input", "toggle_switch",
                "close_icon", "skip_icon", "back_icon", "more_menu", "play_pause", "popup_modal",
                "ad_badge", "purchase_cta", "destructive_icon",
            ]
            (ds / "classes.txt").write_text("\n".join(classes) + "\n")
            (ds / "labels" / "train").mkdir(parents=True)
            (ds / "labels_gold" / "train").mkdir(parents=True)
            # Noisy run- file: more_menu(9), play_pause(10), bottom close_icon(6), duplicate icon_button(1)
            (ds / "labels" / "train" / "run-20261218-01.txt").write_text(
                "9 0.90 0.10 0.05 0.04\n"
                "10 0.50 0.50 0.05 0.04\n"
                "6 0.50 0.95 0.05 0.04\n"
                "1 0.20 0.20 0.05 0.05\n"
                "1 0.20 0.20 0.05 0.05\n"
            )
            # Clean ios1k file must keep more_menu(9) and play_pause(10)
            (ds / "labels" / "train" / "ios1k__001.txt").write_text("9 0.90 0.10 0.05 0.04\n10 0.50 0.50 0.05 0.04\n")
            # Gold file must be skipped untouched
            (ds / "labels_gold" / "train" / "run-20261218-gold.txt").write_text("9 0.90 0.10 0.05 0.04\n")
            (ds / "labels" / "train" / "run-20261218-gold.txt").write_text("9 0.90 0.10 0.05 0.04\n")

            res = cdn.clean_train_labels(ds, backup=False)
            self.assertEqual(res["stats"]["reverted_run_more_menu"], 1)
            self.assertEqual(res["stats"]["reverted_run_play_pause"], 1)
            self.assertEqual(res["stats"]["reverted_bad_close_icon"], 1)
            self.assertEqual(res["stats"]["dropped_dup_box"], 1)
            self.assertEqual(res["stats"]["skipped_gold_files"], 1)
            # Verify ios1k kept class 9 and 10
            ios_lines = (ds / "labels" / "train" / "ios1k__001.txt").read_text().splitlines()
            self.assertEqual([int(l.split()[0]) for l in ios_lines], [9, 10])

    def test_native_replay_cases_ledger_halt_and_suite_html(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # 1) Native runner_cases format
            p = root / "repro-cases.json"
            p.write_text(json.dumps({
                "run_id": "run-20261220-090000",
                "bundle_id": "com.example.app",
                "steps": [{"step": 1, "act": "CLICK", "rect": [10, 20, 40, 30], "x": 30.0, "y": 35.0, "text": "Go"}],
            }))
            cfg = repro_report.build_replay_cases_config(p, step_gap_seconds=2)
            self.assertEqual(len(cfg["runner_cases"]), 1)
            step0 = cfg["runner_cases"][0]["steps"][0]
            self.assertEqual(step0["pos"], [10.0, 20.0, 40.0, 30.0])
            self.assertEqual(step0["throttle"], 2000)

            # 2) Convergence halt from experiments.jsonl
            ledger = root / "experiments.jsonl"
            ledger.write_text(
                json.dumps({"macro_f1": 0.3068}) + "\n" +
                json.dumps({"macro_f1": 0.2868}) + "\n" +
                json.dumps({"macro_f1": 0.2881}) + "\n"
            )
            halted, reason = vf.should_halt_from_ledger(ledger, min_gain=0.005, max_stagnant=2)
            self.assertTrue(halted)
            self.assertIn("ledger_convergence_plateau", reason)

            # 3) Suite HTML dashboard links repro-report.html
            r1 = root / "run-20261220-090000"
            r1.mkdir()
            (r1 / "repro-report.html").write_text("<html></html>")
            html_doc = suite_runner.render_suite_html([
                {"run_id": "run-20261220-090000", "bundle_id": "com.example.app", "verdict": "PASS", "actions": 50, "actions_per_min": 10.0, "change_rate": 0.5, "median_ms": 15.0, "max_ms": 20.0, "peak_mb": 120.0, "crashes": 0, "jetsam": 0, "visual_defects": 0, "reasons": []}
            ], root)
            self.assertIn("run-20261220-090000/repro-report.html", html_doc)
            self.assertIn("PASS: 1", html_doc)


if __name__ == "__main__":
    unittest.main()
