import sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import memory_diagnose as md


def seg(values, pid=1, step=30.0):
    return [{"t": i * step, "epoch": i * step, "mb": v, "pid": pid, "threads": 10} for i, v in enumerate(values)]


class MemoryDiagnoseTests(unittest.TestCase):
    def test_leak_is_floor_rising(self):
        vals = [100 + i * 2 for i in range(60)]  # +4 MiB/min for 30 min
        self.assertEqual(md.classify_segment(seg(vals))["kind"], "leak_suspect")

    def test_sawtooth_is_reclaimed(self):
        vals = [200 + (i % 10) * 15 for i in range(60)]
        self.assertEqual(md.classify_segment(seg(vals))["kind"], "sawtooth")

    def test_flat_and_short(self):
        self.assertEqual(md.classify_segment(seg([500.0] * 60))["kind"], "flat")
        self.assertEqual(md.classify_segment(seg([100, 900, 900]))["kind"], "too_short")

    def test_warmup_is_not_a_leak(self):
        vals = [100, 300, 500] + [520] * 57  # big launch ramp then steady
        self.assertEqual(md.classify_segment(seg(vals))["kind"], "flat")

    def test_step_and_plateau_are_not_misclassified_as_leak(self):
        # Xiaohongshu / Happy Elements pattern: jumps after entering feed/level then holds flat
        step_vals = [410.0] * 15 + [600.0] * 45
        self.assertEqual(md.classify_segment(seg(step_vals))["kind"], "step_growth")
        # DemoArt / Tomato pattern: gentle early cache fill then completely flat in Q3->Q4
        plateau_vals = [60.0 + i * 2.5 for i in range(20)] + [110.0] * 40
        self.assertEqual(md.classify_segment(seg(plateau_vals))["kind"], "warmup_plateau")

    def test_system_ssl_context_is_cached(self):
        import core
        self.assertIs(core.system_ssl_context(), core.system_ssl_context())

    def test_sustained_hitch_detection_and_attribution(self):
        import repro_report as rr
        fps = [
            {"t": 0.0, "epoch": 1000.0, "fps": 5.0},   # cold-launch warmup (< 15s): must be ignored
            {"t": 1.0, "epoch": 1001.0, "fps": 6.0},
            {"t": 2.0, "epoch": 1002.0, "fps": 7.0},
            {"t": 3.5, "epoch": 1003.5, "fps": 8.0},
            {"t": 16.0, "epoch": 1016.0, "fps": 10.0}, # single 1s blip: must be ignored
            {"t": 17.0, "epoch": 1017.0, "fps": 55.0},
            {"t": 25.0, "epoch": 1025.0, "fps": 8.0},
            {"t": 26.0, "epoch": 1026.0, "fps": 6.0},
            {"t": 27.0, "epoch": 1027.0, "fps": 9.0},
            {"t": 28.5, "epoch": 1028.5, "fps": 11.0}, # 3.5s sustained hitch after warmup
            {"t": 30.0, "epoch": 1030.0, "fps": 59.0},
        ]
        shots = [{"step": 12, "time": 1024.0, "act": "CLICK", "activity": "FeedPage", "text": "OpenVideo"}]
        hitches = rr.detect_sustained_hitches(fps, shots)
        self.assertEqual(len(hitches), 1)
        self.assertEqual(hitches[0]["min_fps"], 6.0)
        self.assertEqual(hitches[0]["step_hint"], 12)
        self.assertEqual(hitches[0]["activity"], "FeedPage")
        self.assertIn("OpenVideo", hitches[0]["detail"])

    def test_defect_ledger_and_feishu_card_surface_memory_and_hitch(self):
        import json, tempfile
        import defect_ledger as dl
        import suite_runner as sr
        with tempfile.TemporaryDirectory() as td:
            rd = Path(td) / "run-20261223-010000"
            rd.mkdir()
            (rd / "repro-cases.json").write_text(json.dumps({
                "memory_diagnosis": {
                    "segments": [{"kind": "leak_suspect", "slope_mb_per_min": 12.5, "floor_rise_mb": 140.0, "peak_mb": 650.0}]
                },
                "sustained_hitches": [
                    {"act": "CLICK", "activity": "FeedPage", "title": "严重持续掉帧 6.0 fps (持续 3.5s)"}
                ],
            }), encoding="utf-8")
            defects = dl.extract_round_defects(rd, "com.example.app")
            kinds = {d["kind"] for d in defects}
            self.assertIn("memory:leak_suspect", kinds)
            self.assertIn("perf:hitch", kinds)

        card = sr.build_feishu_card_payload([{
            "run_id": "run-1", "bundle_id": "com.example.app", "verdict": "WARN",
            "actions": 100, "actions_per_min": 10.0, "change_rate": 0.4, "max_same_streak": 10,
            "crashes": 0, "jetsam": 0, "purchase_clicks": 0, "visual_defects": 0,
            "memory_curve_kind": "leak_suspect", "memory_slope_mb_per_min": 12.5, "sustained_hitches": 2,
        }])
        card_json = json.dumps(card, ensure_ascii=False)
        self.assertIn("内存曲线疑似泄漏(+12.5MiB/m)", card_json)
        self.assertIn("严重持续掉帧=2次", card_json)

    def test_canvas_deadlock_restart_contract(self):
        fb = (Path(__file__).resolve().parents[3] / "Peregrine/peregrine-runner/run/PGExplorationFeedback.m").read_text(encoding="utf-8")
        self.assertIn("PGCanvasDeadlockMaxRestarts", fb)
        self.assertIn("PGCanvasDeadlockRestartCooldown", fb)
        self.assertIn("canvas_stagnation_restart", fb)

    def test_issue_draft_includes_memory_diagnosis_and_sustained_hitches(self):
        import json, tempfile
        import issue_draft as idraft
        with tempfile.TemporaryDirectory() as td:
            rd = Path(td) / "run-20261223-020000"
            rd.mkdir()
            repro = {
                "memory_diagnosis": {
                    "segments": [{"pid": 99, "kind": "leak_suspect", "peak_mb": 720.0, "slope_mb_per_min": 8.4, "floor_rise_mb": 95.0, "span_s": 600}]
                },
                "sustained_hitches": [
                    {"title": "严重持续掉帧 5.0 fps (均值 8.0, 持续 4.0s)", "detail": "t=30.0s · 触发动作: #5 CLICK Feed"}
                ],
            }
            draft = idraft.build_issue_draft(rd, repro_data=repro)
            self.assertIn("内存曲线诊断", draft["body"])
            self.assertIn("leak_suspect", draft["body"])
            self.assertIn("严重持续掉帧", draft["body"])

    def test_suite_runner_dsym_and_server_memory_endpoint_wired(self):
        sr_src = (Path(__file__).resolve().parents[1] / "suite_runner.py").read_text(encoding="utf-8")
        self.assertIn("--dsym-dir", sr_src)
        srv_src = (
            (Path(__file__).resolve().parents[1] / "server.py").read_text(encoding="utf-8")
            + "\n"
            + (Path(__file__).resolve().parents[1] / "server_http.py").read_text(encoding="utf-8")
        )
        self.assertIn('endswith("/memory")', srv_src)
        self.assertIn("def _send_run_memory", srv_src)

    def test_traversal_and_probing_high_roi_fixes(self):
        root = Path(__file__).resolve().parents[3]
        step_src = (root / "Peregrine/peregrine-runner/screen/PGStepScreen.m").read_text(encoding="utf-8")
        # No back-to-back duplicate CoreML calls in captureScreenshot
        dup = "applyVisualIconDetectorIfNeededWithPixelSize:CGSizeMake(pixelWidth, pixelHeight) fingerprint:fingerprint];"
        self.assertNotIn(f"{dup}\n        [{dup}", step_src)
        self.assertNotIn(f"{dup}\n    [{dup}", step_src)

        run_src = (root / "Peregrine/peregrine-runner/run/PGTestRun.m").read_text(encoding="utf-8")
        self.assertIn("gridSceneKey", run_src)
        self.assertIn("screens.fingerprint != 0", run_src)

        model_src = "\n".join(
            (root / f"Peregrine/peregrine-behavior/strategy/{name}").read_text(encoding="utf-8")
            for name in ("PGModel.m", "PGModel+Observation.m", "PGModel+Execution.m", "PGModel+Decision.m")
        )
        self.assertLess(model_src.index("allowPaginationPreRevisit"), model_src.index('planningSecondaryGesture=@"LONG_PRESS"'))
        self.assertIn('![action hasPrefix:@"pagination:"]', model_src)
        self.assertIn("isBackAct || immediateReturn ||", model_src)
        self.assertIn("triedOnPage < 4", model_src)
        self.assertIn("0.70", model_src)

        lex = (root / "Peregrine/peregrine-behavior/config/exploration-lexicon.json").read_text(encoding="utf-8")
        self.assertIn("立即体验", lex)
        br = (root / "Peregrine/peregrine-behavior/flow/PGBlockRecovery.m").read_text(encoding="utf-8")
        self.assertIn("globalRestartCooldown", br)

    def test_app_display_name_resolution_and_feishu_rendering(self):
        import json, tempfile
        import models, suite_runner as sr
        self.assertFalse(hasattr(models, "KNOWN_APP_NAMES"))
        with tempfile.TemporaryDirectory() as td:
            cache = Path(td) / "app-names.json"
            models.cache_app_names([{"bundleId": "com.custom.demo", "name": "自研测试App"}], cache_path=cache)
            self.assertEqual(models.resolve_app_name("com.custom.demo", cache_path=cache), "自研测试App")
            self.assertEqual(models.resolve_app_name("com.unknown.app", cache_path=cache), "")
        card = sr.build_feishu_card_payload([{
            "run_id": "run-20261223-150811", "bundle_id": "com.netease.cloudmusic", "app_name": "网易云音乐", "verdict": "FAIL",
            "actions": 38, "actions_per_min": 4.0, "change_rate": 0.47, "max_same_streak": 8,
            "crashes": 0, "jetsam": 0, "purchase_clicks": 0, "visual_defects": 0,
        }])
        card_json = json.dumps(card, ensure_ascii=False)
        self.assertIn("网易云音乐 (`com.netease.cloudmusic`)", card_json)


if __name__ == "__main__":
    unittest.main()
