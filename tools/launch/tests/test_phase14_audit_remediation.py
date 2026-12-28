"""Regression tests for Phase 14 full-project audit remediation."""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools" / "launch"))
sys.path.insert(0, str(ROOT / "tools" / "crash"))

import collect as crash_collect  # noqa: E402
import defect_ledger  # noqa: E402
import regression_report  # noqa: E402
import server  # noqa: E402


class TestCrashSymbolicationAndLedger(unittest.TestCase):
    def test_atos_unpacks_run_tuple_without_attribute_error(self):
        with mock.patch.object(
            crash_collect,
            "run",
            return_value=(0, "-[MyAppViewController crashNow] (in MyApp) + 42\n", ""),
        ) as m_run:
            sym = crash_collect.symbolicate_frame_with_atos(
                {"name": "MyApp", "base": 0x100000000, "arch": "arm64"},
                0x1234,
                {"MyApp": "/tmp/MyApp.dSYM/Contents/Resources/DWARF/MyApp"},
            )
        self.assertEqual(sym, "-[MyAppViewController crashNow] (in MyApp) + 42")
        m_run.assert_called_once()

    def test_atos_returns_empty_on_nonzero_rc_or_unresolved_hex(self):
        with mock.patch.object(crash_collect, "run", return_value=(1, "", "err")):
            self.assertEqual(
                crash_collect.symbolicate_frame_with_atos(
                    {"name": "MyApp", "base": 0x1000, "arch": "arm64"},
                    0x20,
                    {"MyApp": "/tmp/dwarf"},
                ),
                "",
            )
        with mock.patch.object(crash_collect, "run", return_value=(0, "0x00001020\n", "")):
            self.assertEqual(
                crash_collect.symbolicate_frame_with_atos(
                    {"name": "MyApp", "base": 0x1000, "arch": "arm64"},
                    0x20,
                    {"MyApp": "/tmp/dwarf"},
                ),
                "",
            )

    def test_defect_ledger_preserves_distinct_crashes_and_avoids_jetsam_double_count(self):
        with tempfile.TemporaryDirectory() as tmp:
            round_dir = pathlib.Path(tmp) / "run-20261223-160000"
            (round_dir / "crash").mkdir(parents=True)
            summary = {
                "bundle_id": "com.example.app",
                "crashes": 2,
                "jetsam": 1,
                "hangs": 0,
                "signatures": 3,
                "groups": [
                    {
                        "count": 1,
                        "kind": "crash",
                        "type": "EXC_BAD_ACCESS",
                        "signature": "EXC_BAD_ACCESS | MyApp foo + 12",
                        "frames": ["MyApp foo + 12", "UIKitCore bar + 4"],
                    },
                    {
                        "count": 1,
                        "kind": "crash",
                        "type": "EXC_BAD_ACCESS",
                        "signature": "EXC_BAD_ACCESS | MyApp baz + 28",
                        "frames": ["MyApp baz + 28"],
                    },
                    {
                        "count": 1,
                        "kind": "jetsam",
                        "type": "JetsamEvent",
                        "signature": "JetsamEvent | com.example.app",
                        "frames": [],
                    },
                ],
            }
            (round_dir / "crash" / "crash-summary.json").write_text(
                json.dumps(summary), encoding="utf-8"
            )
            defects = defect_ledger.extract_round_defects(
                round_dir, bundle_id="com.example.app"
            )
            crash_defs = [d for d in defects if d["kind"] == "crash"]
            jetsam_defs = [d for d in defects if d["kind"] == "jetsam"]
            self.assertEqual(len(crash_defs), 2)
            self.assertNotEqual(crash_defs[0]["signature"], crash_defs[1]["signature"])
            self.assertEqual(len(jetsam_defs), 1)

    def test_defect_ledger_legacy_signature_fallback(self):
        with tempfile.TemporaryDirectory() as tmp:
            round_dir = pathlib.Path(tmp) / "run-20261223-160001"
            (round_dir / "crash").mkdir(parents=True)
            summary = {
                "bundle_id": "com.example.app",
                "crashes": 2,
                "jetsam": 0,
                "groups": [
                    {"count": 1, "type": "EXC_CRASH", "signature": "EXC_CRASH | MyApp alpha + 4"},
                    {"count": 1, "type": "EXC_CRASH", "signature": "EXC_CRASH | MyApp beta + 8"},
                ],
            }
            (round_dir / "crash" / "crash-summary.json").write_text(
                json.dumps(summary), encoding="utf-8"
            )
            defects = defect_ledger.extract_round_defects(
                round_dir, bundle_id="com.example.app"
            )
            self.assertEqual(len(defects), 2)
            self.assertNotEqual(defects[0]["signature"], defects[1]["signature"])


class TestServerSuiteReproRouteAndRegressionReport(unittest.TestCase):
    def test_suite_report_relative_repro_link_routes_to_send_run_repro(self):
        called = []

        class DummyHandler(server.Handler):
            def __init__(self, path):
                self.path = path
                self.headers = {}

            def _authorized(self):
                return True

            def _send_run_repro(self, run_id):
                called.append(run_id)

            def _send_suite_report_html(self, name):
                called.append(f"suite:{name}")

        handler = DummyHandler("/api/suite-reports/run-20261223-150811/repro-report.html")
        handler.do_GET()
        self.assertEqual(called, ["run-20261223-150811"])

    def test_regression_report_prefers_status_bundle_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = pathlib.Path(tmp) / "run-20261223-160100"
            rdir.mkdir()
            (rdir / "run-status.json").write_text(
                json.dumps({"bundle_id": "com.dragon.read", "app_name": "番茄小说"}),
                encoding="utf-8",
            )
            (rdir / "explore.log").write_text(
                "PEREGRINE_BUNDLEID=com.dragon.read\n", encoding="utf-8"
            )
            parsed = regression_report.parse_round(rdir)
            self.assertEqual(parsed["bundle_id"], "com.dragon.read")


class TestSourceContracts(unittest.TestCase):
    def test_image_gate_allows_pixel_fallback_when_ax_skipped(self):
        src = (ROOT / "Peregrine/peregrine-runner/gate/PGImageGate.m").read_text(encoding="utf-8")
        self.assertIn("(screen.hierarchyInspected || screen.axSkipped)", src)

    def test_block_recovery_checks_stage_done_before_cooldown(self):
        src = (ROOT / "Peregrine/peregrine-behavior/flow/PGBlockRecovery.m").read_text(encoding="utf-8")
        idx_done = src.index("if(self.stage == PGBlockStageDone")
        idx_cool = src.index("if([self.exhausted containsObject:current] || self.restartCooldown[current] != nil)")
        self.assertLess(idx_done, idx_cool)

    def test_lexicon_no_purchase_substring_collision_in_zh_auth_skip(self):
        lex = json.loads(
            (ROOT / "Peregrine/peregrine-behavior/config/exploration-lexicon.json").read_text(
                encoding="utf-8"
            )
        )
        zh_skip = lex["locales"]["zh-Hans"]["authSkipTargets"]
        self.assertNotIn("游客试用", zh_skip)

    def test_model_secondary_long_press_excludes_capped_range_and_cycle_blocked(self):
        src = (ROOT / "Peregrine/peregrine-behavior/strategy/PGModel+Decision.m").read_text(encoding="utf-8")
        self.assertIn("![cappedRangeActions containsObject:key]", src)

    def test_vision_flywheel_ledger_path_matches_trainer(self):
        src = (ROOT / "tools/vision/vision_flywheel.py").read_text(encoding="utf-8")
        self.assertIn('should_halt_from_ledger(args.export_dir / "experiments.jsonl")', src)

    def test_blind_grid_requires_before_thumb_for_nil_after_gray_progress(self):
        src = (ROOT / "Peregrine/peregrine-runner/screen/PGBlindGridFallback.m").read_text(encoding="utf-8")
        self.assertIn("if(beforeThumb != nil && afterGray == nil)", src)

    def test_paywall_exit_allows_post_restart_explicit_close(self):
        src = (ROOT / "Peregrine/peregrine-behavior/flow/PGPaywallExit.m").read_text(encoding="utf-8")
        self.assertIn("post_restart_explicit_exit", src)

    def test_lexicon_contains_zh_rewarded_ad_phrases(self):
        lex = json.loads(
            (ROOT / "Peregrine/peregrine-behavior/config/exploration-lexicon.json").read_text(
                encoding="utf-8"
            )
        )
        ad_words = lex["gates"]["overlayRules"]["adContentWords"]
        for phrase in ("观看领奖励", "领取权益", "看视频领", "继续观看"):
            self.assertIn(phrase, ad_words)
        purchase_words = lex["gates"]["overlayRules"]["purchaseWords"]
        for phrase in ("限购", "限購", "trial ended", "vips get", "get vip", "become vip"):
            self.assertIn(phrase, purchase_words)

    def test_train_unified_detector_persists_gt_macro_f1(self):
        src = (ROOT / "tools/vision/train_unified_detector.py").read_text(encoding="utf-8") + "\n" + (ROOT / "tools/vision/coreml_export_eval.py").read_text(encoding="utf-8")
        self.assertIn('"gt_macro_f1":', src)
        self.assertIn('"empty_class_fp":', src)
        self.assertIn("def _ensure_resized_cache(", src)
        self.assertIn("def _apply_gpu_color_jitter(", src)
        self.assertIn("class _ModelEMA:", src)
        self.assertIn("OneCycleLR", src)
        self.assertIn("--freeze-backbone-epochs", src)

    def test_trend_report_propagates_dynamic_app_name(self):
        import trend_report
        with tempfile.TemporaryDirectory() as tmp:
            rdir = pathlib.Path(tmp) / "run-20261223-161000"
            rdir.mkdir()
            (rdir / "run-status.json").write_text(
                json.dumps({"bundle_id": "com.example.music", "app_name": "示例音乐"}),
                encoding="utf-8",
            )
            (rdir / "explore.log").write_text(
                "explore score actions 50 change_rate 0.50 max_same_streak 3\n",
                encoding="utf-8",
            )
            trends = trend_report.build_trends(pathlib.Path(tmp))
            self.assertEqual(len(trends["apps"]), 1)
            self.assertEqual(trends["apps"][0]["app_name"], "示例音乐")
            html_out = trend_report.render_trends_html(trends)
            self.assertIn("示例音乐", html_out)

    def test_web_panels_js_registered_and_loaded(self):
        self.assertIn("/panels.js", server.STATIC_PAGES)
        html_src = (ROOT / "tools/launch/web/index.html").read_text(encoding="utf-8")
        self.assertIn('<script src="/launch.js"></script>', html_src)
        self.assertIn('<script src="/panels.js"></script>', html_src)
        self.assertIn('id="runs-search"', html_src)
        self.assertIn('id="bundle-filter"', html_src)
        self.assertIn('id="suite-dialog"', html_src)
        self.assertIn('id="diff-dialog"', html_src)
        panels_src = (ROOT / "tools/launch/web/panels.js").read_text(encoding="utf-8")
        self.assertNotIn("window.prompt(", panels_src)
        self.assertIn("detailRequest", panels_src)
        repro_src = (ROOT / "tools/launch/repro_report.py").read_text(encoding="utf-8")
        self.assertIn('id="shot-lightbox"', repro_src)
        suite_src = (ROOT / "tools/launch/suite_runner.py").read_text(encoding="utf-8")
        self.assertIn('class="table-wrap"', suite_src)
        self.assertIn('id="suite-search"', suite_src)

    def test_slow_ax_backoff_and_revisit_stagnation_cap(self):
        step_src = (ROOT / "Peregrine/peregrine-runner/screen/PGStepScreen.m").read_text(encoding="utf-8")
        self.assertIn("_slowAXSnapshotStreak", step_src)
        self.assertIn("snapshot.elapsedMillis >= 8000", step_src)
        model_src = (ROOT / "Peregrine/peregrine-behavior/strategy/PGModel+Decision.m").read_text(encoding="utf-8")
        self.assertIn("_consecutiveCycleRestarts >= 1 && available.count >= 2 && _cooldownRevisitCount < 8", model_src)
        self.assertIn("revisitFresh.count == 0 && revisitAll.count > 0 && _cooldownRevisitCount < 8", model_src)

    def test_regression_report_warns_on_low_throughput_long_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = pathlib.Path(tmp) / "run-20261224-013315"
            rdir.mkdir()
            (rdir / "run-status.json").write_text(
                json.dumps({
                    "bundle_id": "com.yueyou.cyreader",
                    "app_name": "七猫小说",
                    "evidence": "complete",
                    "end_reason": "duration",
                }),
                encoding="utf-8",
            )
            (rdir / "device").mkdir()
            (rdir / "device" / "peregrine-events.jsonl").write_text(
                json.dumps({"event_type": "task_start", "uptime": 1000.0}) + "\n"
                + json.dumps({"event_type": "task_end", "uptime": 2200.0}) + "\n",
                encoding="utf-8",
            )
            (rdir / "explore.log").write_text(
                "explore score steps 20 actions 13 screen_changes 7 change_rate 0.53 max_same_streak 4 outside_steps 0\n",
                encoding="utf-8",
            )
            parsed = regression_report.parse_round(rdir)
            self.assertEqual(parsed["verdict"], "WARN")
            self.assertTrue(any("low_throughput=" in r for r in parsed["reasons"]))

    def test_self_6apps_nightly_suite_and_sentinel_env_forwarding(self):
        cfg = json.loads(
            (ROOT / "tools/launch/suites/self-6apps-nightly.json").read_text(encoding="utf-8")
        )
        self.assertEqual(cfg["name"], "self-6apps-nightly")
        self.assertEqual(len(cfg["apps"]), 6)
        for app in cfg["apps"]:
            self.assertTrue(app.get("perf"))
            self.assertEqual(app.get("shots"), "change")
            self.assertEqual(app.get("lifecycle_stress"), 90)
        inst_src = (ROOT / "tools/launch/suites/install_nightly.sh").read_text(encoding="utf-8")
        sched_src = (ROOT / "tools/launch/suites/nightly-schedule.sh").read_text(encoding="utf-8")
        self.assertIn("PEREGRINE_DSYM_DIR", inst_src)
        self.assertIn("PEREGRINE_UDID", inst_src)
        self.assertIn("--dsym-dir", sched_src)
        self.assertIn("--gitlab-sync", sched_src)


if __name__ == "__main__":
    unittest.main()
