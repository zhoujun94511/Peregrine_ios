"""Regression tests for the code-audit hardening (host tooling, model promotion, Runner/Stub contracts)."""
from __future__ import annotations

import json
import os
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

LAUNCH_DIR = Path(__file__).resolve().parents[1]
REPO = LAUNCH_DIR.parents[1]
VISION_DIR = REPO / "tools" / "vision"
for path in (LAUNCH_DIR, VISION_DIR):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

import core  # noqa: E402
import defect_ledger  # noqa: E402
import fsutil  # noqa: E402
import issue_draft  # noqa: E402
import model_install  # noqa: E402
import server  # noqa: E402


def read(rel: str) -> str:
    return (REPO / rel).read_text(encoding="utf-8")


class TestHostHardening(unittest.TestCase):
    def test_body_reader_exists(self):
        # Regression: three POST routes called a reader that was never defined.
        self.assertTrue(callable(getattr(server.Handler, "_read_json_body", None)))

    def test_suite_job_never_takes_webhook_from_request_and_validates_names(self):
        mgr = server.SuiteJobManager()
        with self.assertRaises(ValueError):
            mgr.start("../../etc/passwd")
        with self.assertRaises(FileNotFoundError):
            mgr.start("missing.json")
        src = read("tools/launch/server.py") + "\n" + read("tools/launch/server_http.py") + "\n" + read("tools/launch/server_suite.py")
        self.assertIn("start_new_session=True", src)
        self.assertIn("os.killpg", src)
        suite_src = read("tools/launch/server_suite.py")
        self.assertIn('os.name == "nt"', suite_src)
        self.assertIn("CREATE_NEW_PROCESS_GROUP", suite_src)
        self.assertNotIn("body.get(\"webhook\")", src)

    def test_suite_stop_uses_windows_process_group_branch(self):
        src = read("tools/launch/suite_runner.py")
        self.assertIn('os.name == "nt"', src)
        self.assertIn("CREATE_NEW_PROCESS_GROUP", src)
        self.assertIn("CTRL_BREAK_EVENT", src)
        mgr = server.SuiteJobManager()
        proc = mock.Mock()
        with mock.patch.object(server.os, "name", "nt"), mock.patch.object(
            server.signal, "CTRL_BREAK_EVENT", 1, create=True
        ):
            mgr._signal_group(proc, server.signal.SIGTERM)
        proc.send_signal.assert_called()
        proc.kill.assert_not_called()

    def test_login_resume_uses_registered_forward_without_ssrf_port_override(self):
        src = read("tools/launch/server.py") + "\n" + read("tools/launch/server_http.py") + "\n" + read("tools/launch/server_suite.py")
        self.assertIn("login-resume.json", src)
        self.assertNotIn('body.get("port")', src)
        self.assertTrue(callable(core.start_command_forward))


class TestLedgerSafety(unittest.TestCase):
    def test_concurrent_updates_and_triage_never_lose_or_corrupt_the_ledger(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ledger = root / "defect-ledger.json"
            seed = {f"sig{i:02d}": {"signature": f"sig{i:02d}", "bundle_id": "a", "kind": "crash", "title": "t",
                                   "status": "open", "seen_count": 1, "last_seen": "run-0"} for i in range(8)}
            ledger.write_text(json.dumps(seed), encoding="utf-8")
            errors: list[BaseException] = []

            def triage(sig: str):
                try:
                    for _ in range(15):
                        defect_ledger.set_defect_status(ledger, sig, "fixed")
                        defect_ledger.set_defect_status(ledger, sig, "open")
                except BaseException as exc:  # pragma: no cover - reported below
                    errors.append(exc)

            threads = [threading.Thread(target=triage, args=(f"sig{i:02d}",)) for i in range(8)]
            for t in threads:
                t.start()
            for t in threads:
                t.join()
            self.assertEqual(errors, [])
            final = json.loads(ledger.read_text(encoding="utf-8"))
            self.assertEqual(sorted(final), sorted(seed))

    def test_corrupt_ledger_is_moved_aside_not_silently_reset(self):
        with tempfile.TemporaryDirectory() as td:
            ledger = Path(td) / "defect-ledger.json"
            ledger.write_text("{not json", encoding="utf-8")
            state = defect_ledger._load_ledger_state(ledger)
            self.assertEqual(state, {})
            self.assertTrue(any(p.name.startswith("defect-ledger.json.corrupt-") for p in Path(td).iterdir()))

    def test_atomic_write_never_exposes_partial_content(self):
        with tempfile.TemporaryDirectory() as td:
            target = Path(td) / "x.json"
            fsutil.atomic_write_text(target, "old")
            with mock.patch("os.replace", side_effect=OSError("boom")):
                with self.assertRaises(OSError):
                    fsutil.atomic_write_text(target, "new")
            self.assertEqual(target.read_text(encoding="utf-8"), "old")
            self.assertEqual([p.name for p in Path(td).iterdir() if p.name.endswith(".tmp")], [])


class TestSecretsAndStamps(unittest.TestCase):
    def test_gitlab_token_is_not_placed_in_curl_argv(self):
        captured: dict[str, list[str]] = {}

        def fake_run(cmd, **kwargs):
            captured["cmd"] = list(cmd)
            return subprocess.CompletedProcess(cmd, 0, stdout=b"{}", stderr=b"")

        cert_error = urllib.error.URLError(ssl.SSLCertVerificationError("self signed certificate in certificate chain"))
        with mock.patch("urllib.request.urlopen", side_effect=cert_error), mock.patch("subprocess.run", side_effect=fake_run):
            ok, _ = issue_draft._gitlab_api_post("https://gitlab.example/api/v4/x", "SUPER-SECRET-TOKEN", {"a": 1})
        self.assertTrue(ok)
        self.assertNotIn("SUPER-SECRET-TOKEN", " ".join(captured["cmd"]))
        self.assertTrue(any(a.startswith("@") for a in captured["cmd"]))

    def test_reserved_run_stamps_are_unique_even_within_one_second(self):
        with tempfile.TemporaryDirectory() as td:
            with mock.patch.object(core, "ROUNDS_DIR", td):
                stamps = [core.new_stamp(reserve_kind="run") for _ in range(4)]
            self.assertEqual(len(set(stamps)), 4)
            for stamp in stamps:
                self.assertTrue((Path(td) / f"run-{stamp}").is_dir())
                self.assertRegex(stamp, r"^\d{8}-\d{6}$")


class TestVisionPromotionSafety(unittest.TestCase):
    def make_model(self, root: Path, name: str, complete: bool = True) -> Path:
        model = root / name
        model.mkdir()
        (model / "weights.bin").write_text(name, encoding="utf-8")
        if complete:
            (model / "coremldata.bin").write_text("ok", encoding="utf-8")
        return model

    def test_atomic_replace_keeps_production_model_when_candidate_is_incomplete(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            prod = self.make_model(root, "prod.mlmodelc")
            bad = self.make_model(root, "bad.mlmodelc", complete=False)
            with self.assertRaises(RuntimeError):
                model_install.atomic_replace_dir(bad, prod)
            self.assertEqual((prod / "weights.bin").read_text(encoding="utf-8"), "prod.mlmodelc")
            good = self.make_model(root, "good.mlmodelc")
            model_install.atomic_replace_dir(good, prod)
            self.assertEqual((prod / "weights.bin").read_text(encoding="utf-8"), "good.mlmodelc")
            self.assertFalse((root / "prod.mlmodelc.old").exists())
            self.assertFalse((root / "prod.mlmodelc.staging").exists())

    def test_monotonic_guard_survives_a_reset_flywheel_state(self):
        with tempfile.TemporaryDirectory() as td:
            metrics = Path(td) / "metrics.json"
            model_install.save_production_metrics("vision_flywheel", 0.3068, path=metrics)
            with mock.patch.object(model_install, "PRODUCTION_METRICS_PATH", metrics):
                worse, why = model_install.promotion_allowed(0.25, "vision_flywheel", installed_model_exists=True, state_has_best=False)
                better, _ = model_install.promotion_allowed(0.35, "vision_flywheel", installed_model_exists=True, state_has_best=False)
            self.assertFalse(worse)
            self.assertIn("does not beat", why)
            self.assertTrue(better)

    def test_unknown_installed_baseline_is_not_overwritten_by_first_candidate(self):
        with tempfile.TemporaryDirectory() as td:
            with mock.patch.object(model_install, "PRODUCTION_METRICS_PATH", Path(td) / "none.json"), \
                    mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop("PEREGRINE_ALLOW_UNVERIFIED_PROMOTION", None)
                blocked, _ = model_install.promotion_allowed(0.9, "vision_flywheel", installed_model_exists=True, state_has_best=False)
                fresh, _ = model_install.promotion_allowed(0.1, "vision_flywheel", installed_model_exists=False, state_has_best=False)
            self.assertFalse(blocked)
            self.assertTrue(fresh)

    def test_production_floor_is_seeded_with_v6_and_installers_use_the_guard(self):
        seeded = json.loads(read("tools/vision/production_model_metrics.json"))
        self.assertGreaterEqual(seeded["train_unified_detector"]["macro_f1"], 0.4010)
        self.assertGreaterEqual(seeded["train_v6_ane_detector"]["gt_macro_f1"], 0.4010)
        flywheel = read("tools/vision/vision_flywheel.py")
        trainer = read("tools/vision/train_unified_detector.py") + "\n" + read("tools/vision/coreml_export_eval.py")
        self.assertNotIn("shutil.rmtree(dst_model)", flywheel)
        self.assertIn("atomic_replace_dir", flywheel)
        self.assertIn("promotion_allowed", trainer)
        self.assertIn("atomic_replace_dir", trainer)

    def test_gold_reviewer_rejects_dot_stems_and_writes_atomically(self):
        import gold_reviewer

        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(ValueError):
                gold_reviewer.save_gold_labels(Path(td), "val", "..", [], num_classes=16)
            out = gold_reviewer.save_gold_labels(Path(td), "val", "frame_1", [], num_classes=16)
            self.assertTrue(out.is_file())
        src = read("tools/vision/gold_reviewer.py")
        self.assertIn("_SAVE_LOCK", src)


class TestRunnerAndStubContracts(unittest.TestCase):
    def test_ax_backoff_is_never_reported_as_an_inspected_hierarchy(self):
        screen = read("Peregrine/peregrine-runner/screen/PGStepScreen.m")
        header = read("Peregrine/peregrine-runner/screen/PGStepScreen.h")
        gate = read("Peregrine/peregrine-runner/gate/PGOverlayGate.m")
        run = read("Peregrine/peregrine-runner/run/PGTestRun.m")
        self.assertIn("fastEmpty.axSkipped = YES", screen)
        self.assertIn("snapshot.failure == nil && !snapshot.axSkipped", screen)
        self.assertIn("forceFullAXProbe", header)
        self.assertIn("if(screen.axSkipped) return NO;", gate)
        self.assertIn("screens.forceFullAXProbe = overlayGate.protectingPaywall || imageGate.protectingPreview || [appWatch coverHoldActive];", run)

    def test_canvas_escape_uses_action_safety_and_resets_counters(self):
        src = read("Peregrine/peregrine-runner/run/PGExplorationFeedback.m")
        self.assertIn("[PGActionSafety nodeIsPurchase:node]", src)
        # counters reset on a genuinely new screen / gate loss, but survive interrupts and A/B frame flips
        self.assertIn("_canvasRecentFingerprints", src)
        self.assertIn("_canvasStagnantClicks = 0;", src)
        reset = src[src.index("- (void)resetVisualContinuity"):src.index("- (NSString *)visualRegionForOperate")]
        self.assertNotIn("_canvasStagnantClicks=0", reset)

    def test_pulse_watchdog_uses_generation_tokens_and_login_window_keeps_other_commands(self):
        watch = read("Peregrine/peregrine-runner/gate/PGAppWatch.m")
        self.assertIn("pulseGeneration", watch)
        self.assertIn("@selector(pulseLoop:)", watch)
        run = read("Peregrine/peregrine-runner/run/PGTestRunSessionHelpers.m")
        self.assertIn("takeCommandWithActs:@[@\"RESUME\", @\"LOGIN_DONE\"]", run)
        self.assertIn("@catch(NSException *exception)", run)

    def test_stub_tree_walk_is_depth_capped_and_dom_never_reads_secrets(self):
        builder = read("Peregrine/peregrine-stub/screen/PGStubTreeBuilder.m")
        self.assertIn("PGStubTreeMaxDepth = 64", builder)
        self.assertIn("budget->depth >= PGStubTreeMaxDepth", builder)
        netwatch = read("Peregrine/peregrine-stub/network/PGStubNetWatch.h")
        self.assertIn("@property (atomic, assign) BOOL stopped;", netwatch)
        extractor = read("Peregrine/peregrine-stub/screen/PGStubViewExtractor.m")
        self.assertIn("ty==='password'", extractor)
        self.assertIn("one-time-code", extractor)
        self.assertIn("Math.min(els.length,400)", extractor)

    def test_install_script_protects_secrets(self):
        script = read("tools/launch/suites/install_nightly.sh")
        self.assertIn("umask 077", script)
        self.assertIn("chmod 600", script)
        self.assertIn("plutil -lint", script)
        nightly = read("tools/launch/suites/nightly-schedule.sh")
        self.assertIn("mkdir \"$LOCK_DIR\"", nightly)
        self.assertIn("exit \"${SUITE_RC:-0}\"", nightly)


class TestP2Streaming(unittest.TestCase):
    def test_iter_lines_streams_without_reading_the_file_whole(self):
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "events.jsonl"
            path.write_bytes(b"a\nb\r\n\nc")
            self.assertEqual(list(fsutil.iter_lines(path)), ["a", "b", "", "c"])
            self.assertEqual(list(fsutil.iter_lines(Path(td) / "missing.jsonl")), [])
        for name in ("tools/launch/regression_report.py", "tools/launch/repro_report.py"):
            self.assertNotIn('read_text(encoding="utf-8", errors="ignore").splitlines()', read(name).replace("zf.read", ""))

    def test_thumbnail_scales_proportionally_and_never_inlines_huge_unscalable_images(self):
        import repro_report

        calls: list[int] = []

        def fake_scale(raw, edge):
            calls.append(edge)
            return b"x" * (400 * 1024 if edge > 600 else 100 * 1024)  # too big at 720, small enough after shrinking

        with mock.patch.object(repro_report, "_scale_once", side_effect=fake_scale):
            out = repro_report._thumbnail_jpeg(b"raw" * 10)
        self.assertEqual(calls, [720, 540])  # longest side shrinks by 0.75 until under the byte target
        self.assertEqual(len(out), 100 * 1024)

        with mock.patch.object(repro_report, "_scale_once", return_value=None):
            small = b"\xff\xd8small"
            self.assertEqual(repro_report._thumbnail_jpeg(small), small)
            huge = b"0" * (repro_report.MAX_EMBED_SOURCE_BYTES + 1)
            self.assertIsNone(repro_report._thumbnail_jpeg(huge))

    def test_report_files_are_written_atomically_and_world_readable(self):
        with tempfile.TemporaryDirectory() as td:
            target = Path(td) / "repro-report.html"
            fsutil.atomic_write_text(target, "<html/>")
            self.assertEqual(target.read_text(encoding="utf-8"), "<html/>")
            if os.name != "nt":
                self.assertEqual(target.stat().st_mode & 0o777, 0o644)


class TestOcrAndCanvasContracts(unittest.TestCase):
    def test_ocr_is_forced_after_repeated_unchanged_captures(self):
        ocr = read("Peregrine/peregrine-runner/screen/PGScreenOCR.m")
        self.assertIn("stagnation_retry", ocr)
        self.assertIn("!forcedByStagnation && _hasRunOnce", ocr)
        step = read("Peregrine/peregrine-runner/screen/PGStepScreen+VisualAugment.m")
        self.assertIn("_ocrStagnationCount >= 6", step)
        self.assertIn("self.screenOCR.stagnationRetry = NO;", step)

    def test_exact_skip_label_is_accepted_at_any_density_but_forward_needs_low_density(self):
        rules = read("Peregrine/peregrine-behavior/flow/PGEntryWallRules.m")
        self.assertIn("skipIsExact", rules)
        self.assertIn("lowDensity ? PGEntryFindMatchingControl(flat, onboardForward) : nil", rules)

    def test_board_like_regions_are_probed_over_their_whole_area(self):
        src = read("Peregrine/peregrine-runner/run/PGExplorationFeedback.m")
        self.assertIn("boardLike", src)
        self.assertIn("0.6180339887", src)
        self.assertIn("PGCanvasStagnantClickThreshold = 8", src)

    def test_stub_tree_cache_and_synthetic_ax_filter(self):
        stub = read("Peregrine/peregrine-stub/stub.m")
        self.assertIn("PGStubTreeCacheSeconds = 0.1", stub)
        self.assertIn("self.cachedTree", stub)
        ext = read("Peregrine/peregrine-stub/screen/PGStubViewExtractor.m")
        self.assertIn("systemClass", ext)

    def test_event_log_is_bounded_and_does_not_reopen_after_finish(self):
        log = read("Peregrine/peregrine-runner/record/PGEventLog.m")
        self.assertIn("pendingWrites >= 20000", log)
        self.assertIn("if(self.finished && self.handle == nil) return;", log)
        shots = read("Peregrine/peregrine-runner/record/PGStepShots.m")
        self.assertLess(shots.index("dispatch_semaphore_wait(self.inFlightSlots"), shots.index("[screen ensureScreenshot]"))


if __name__ == "__main__":
    unittest.main()
