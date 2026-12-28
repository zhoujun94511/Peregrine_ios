"""Execute production Objective-C decisions without a phone or Simulator runtime."""
import json
import hashlib
import importlib.util
import os
import pathlib
import platform
import subprocess
import shutil
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
PRODUCTION_ROOT = pathlib.Path(os.environ.get("PEREGRINE_NATIVE_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
SOURCES = (
    "peregrine-behavior/screen/PGElementTree.m",
    "peregrine-behavior/screen/PGSystemPicker.m",
    "peregrine-behavior/screen/PGOverlayRules.m",
    "peregrine-behavior/operate/PGOperate.m",
    "peregrine-behavior/operate/PGActionSafety.m",
    "peregrine-behavior/operate/PGCommandPlayer.m",
    "peregrine-behavior/session/PGSession.m",
    "peregrine-behavior/strategy/PGActionFilter.m",
    "peregrine-behavior/flow/PGBlockRecovery.m",
    "peregrine-behavior/flow/PGFormRecovery.m",
    "peregrine-behavior/flow/PGFormExit.m",
    "peregrine-behavior/flow/PGAlertChoice.m",
    "peregrine-behavior/flow/PGReviewPrompt.m",
    "peregrine-behavior/screen/PGElementExclusion.m",
    "peregrine-behavior/screen/PGVisualControlEvidence.m",
    "peregrine-behavior/flow/PGTargetReadiness.m",
    "peregrine-behavior/flow/PGVisualAttemptGuard.m",
    "peregrine-behavior/flow/PGActionOutcomeMemory.m",
    "peregrine-behavior/flow/PGProtectedExcursion.m",
    "peregrine-behavior/session/PGLexicon.m",
    "peregrine-behavior/operate/PGInputGenerator.m",
    "peregrine-behavior/strategy/PGOperateSelector.m",
    "peregrine-behavior/strategy/PGPreference.m",
    "peregrine-behavior/strategy/PGExploreStrategy.m",
    "peregrine-behavior/strategy/PGGestureMix.m",
    "peregrine-behavior/result/PGReuseModel.m",
    "peregrine-behavior/strategy/PGGraph.m",
    "peregrine-behavior/strategy/PGNavigationCycleGuard.m",
    "peregrine-behavior/strategy/PGModel.m",
    "peregrine-behavior/strategy/PGModelInternal.m",
    "peregrine-behavior/strategy/PGModel+Observation.m",
    "peregrine-behavior/strategy/PGModel+Execution.m",
    "peregrine-behavior/strategy/PGModel+Decision.m",
    "peregrine-behavior/strategy/PGActionCycle.m",
    "peregrine-runner/run/PGExplorationFeedback.m",
    "peregrine-runner/run/PGExplorationFeedback+Recovery.m",
    "peregrine-runner/run/PGAppRestart.m",
    "peregrine-runner/run/PGRecoveryProbe.m",
    "peregrine-runner/record/PGRecoveryLedger.m",
    "peregrine-runner/run/PGExecutionPolicy.m",
    "peregrine-runner/gate/PGAppWatch.m",
    "peregrine-runner/gate/PGOverlayGate.m",
    "peregrine-runner/gate/PGOverlayCloseResolver.m",
    "peregrine-runner/gate/PGOverlayAdExit.m",
    "peregrine-runner/gate/PGStartupGate.m",
    "peregrine-runner/gate/PGImageGate.m",
    "peregrine-runner/gate/PGOutsideGate.m",
    "peregrine-runner/gate/PGTransitionGate.m",
    "peregrine-runner/run/PGElementQuery.m",
    "peregrine-runner/run/PGTargetBinding.m",
    "peregrine-runner/run/PGOperatePlayer.m",
    "peregrine-runner/run/PGOperateChoice.m",
    "peregrine-runner/run/PGClickCorrector.m",
    "peregrine-runner/record/PGActionTiming.m",
    "peregrine-runner/record/PGEventLog.m",
    "peregrine-runner/record/PGObservationTrace.m",
    "peregrine-runner/record/PGObservationTraceCodec.m",
    "peregrine-runner/record/PGObservationTraceReader.m",
    "peregrine-runner/record/PGAnomalyTrail.m",
    "peregrine-behavior/flow/PGCaseSchedule.m",
    "peregrine-behavior/flow/PGAppletSession.m",
)
if (PRODUCTION_ROOT / "peregrine-runner/record/PGSourceDiagnostics.m").exists():
    SOURCES += ("peregrine-runner/record/PGSourceDiagnostics.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/screen/PGElementGeometry.m").exists():
    SOURCES += ("peregrine-behavior/screen/PGElementGeometry.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/screen/PGHitTestEvidence.m").exists():
    SOURCES += ("peregrine-behavior/screen/PGHitTestEvidence.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/screen/PGVisibilityEvidence.m").exists():
    SOURCES += ("peregrine-behavior/screen/PGVisibilityEvidence.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/screen/PGSnapshotStructure.m").exists():
    SOURCES += ("peregrine-behavior/screen/PGSnapshotStructure.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/screen/PGNodeOwnership.m").exists():
    SOURCES += ("peregrine-behavior/screen/PGNodeOwnership.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/screen/PGTreeIntegrity.m").exists():
    SOURCES += ("peregrine-behavior/screen/PGTreeIntegrity.m", "peregrine-runner/run/PGObservationAdmission.m")
if (PRODUCTION_ROOT / "peregrine-runner/run/PGExecutionReceipt.m").exists():
    SOURCES += ("peregrine-runner/run/PGExecutionReceipt.m",)
if (PRODUCTION_ROOT / "peregrine-runner/run/PGInjectionGuard.m").exists():
    SOURCES += ("peregrine-runner/run/PGInjectionGuard.m",)
if (PRODUCTION_ROOT / "peregrine-runner/run/PGRecoveryIdentity.m").exists():
    SOURCES += ("peregrine-runner/run/PGRecoveryIdentity.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/flow/PGPreparationBudget.m").exists():
    SOURCES += ("peregrine-behavior/flow/PGPreparationBudget.m",)
if (PRODUCTION_ROOT / "peregrine-runner/run/PGInputReadiness.m").exists():
    SOURCES += ("peregrine-runner/run/PGInputReadiness.m",)
if (PRODUCTION_ROOT / "peregrine-runner/screen/PGAdVisualClose.m").exists():
    SOURCES += ("peregrine-runner/screen/PGAdVisualClose.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/strategy/PGExplorationState.m").exists():
    SOURCES += ("peregrine-behavior/strategy/PGExplorationState.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/strategy/PGRouteAction.m").exists():
    SOURCES += ("peregrine-behavior/strategy/PGRouteAction.m",)
if (PRODUCTION_ROOT / "peregrine-behavior/flow/PGPaywallExit.m").exists():
    SOURCES += ("peregrine-behavior/flow/PGPaywallExit.m",)
if (PRODUCTION_ROOT / "peregrine-runner/run/PGXCTestIdleBudget.m").exists():
    SOURCES += ("peregrine-runner/run/PGXCTestIdleBudget.m",)


@unittest.skipUnless(platform.system() == "Darwin", "native decisions require macOS and Xcode")
class NativeExplorationTests(unittest.TestCase):
    def test_production_alert_gate_keeps_unsafe_prompts_protected(self):
        # Real XCTest headers, production Gate, and fixtures only for snapshots
        # and coordinate injection. No simulator or actual system alerts.
        native = pathlib.Path(__file__).parent / "native"
        developer = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
        frameworks = pathlib.Path(developer) / "Platforms/MacOSX.platform/Developer/Library/Frameworks"
        with tempfile.TemporaryDirectory(prefix="peregrine-alert-gate-") as directory:
            build = pathlib.Path(directory)
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                       f"-fmodules-cache-path={build / 'modules'}", "-F", str(frameworks),
                       f"-Wl,-rpath,{frameworks}", "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "XCTest"]
            for subdir in ("peregrine-runner/gate", "peregrine-runner/run", "peregrine-behavior/flow", "peregrine-behavior/screen", "peregrine-behavior/session"):
                command.extend(["-I", str(ROOT / "Peregrine" / subdir)])
            command.extend([str(ROOT / "Peregrine" / path) for path in (
                "peregrine-runner/gate/PGAlertGate.m", "peregrine-runner/run/PGXCTestIdleBudget.m",
                "peregrine-behavior/flow/PGAlertChoice.m",
                "peregrine-behavior/screen/PGOverlayRules.m",
                "peregrine-behavior/session/PGLexicon.m")])
            command.extend([str(native / "alert_gate_scenarios.m"), "-o", str(build / "scenarios")])
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-10000:])
            result = subprocess.run([str(build / "scenarios")], capture_output=True, text=True, timeout=30)
            scenarios = json.loads(result.stdout)
            for scenario in scenarios:
                with self.subTest(scenario=scenario["name"]):
                    self.assertTrue(scenario["passed"], scenario)
            self.assertEqual(result.returncode, 0, result.stderr[-6000:])
            print(f"\nProduction AlertGate integration scenarios: {len(scenarios)}/{len(scenarios)} passed")
            archive = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
            if archive:
                destination = pathlib.Path(archive)
                destination.mkdir(parents=True, exist_ok=True)
                (destination / "alert-gate-scenarios.json").write_text(json.dumps(scenarios, indent=2), encoding="utf-8")
                (destination / "alert-gate.log").write_text(result.stderr, encoding="utf-8")

    def test_production_decision_scenarios(self):
        self._run_production_decisions(preparation_only=False)

    def test_production_preparation_feedback(self):
        self._run_production_decisions(preparation_only=True)

    def _run_production_decisions(self, preparation_only):
        native = pathlib.Path(__file__).parent / "native"
        with tempfile.TemporaryDirectory(prefix="peregrine-whitebox-") as directory:
            build = pathlib.Path(directory)
            prefix = build / "prefix.h"
            prefix.write_text(
                "#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
                "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
                "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
                "- (CGPoint)CGPointValue;\n@end\n", encoding="utf-8")
            # Feedback-only replay used to miss the Runner's pre-feedback
            # blacklist. Compile its actual failure branch from the chosen
            # production tree, including when replaying the frozen baseline.
            runner_source = (PRODUCTION_ROOT / "peregrine-runner/run/PGTestRun.m").read_text(encoding="utf-8")
            failure_start = runner_source.index("if(modelClick && (result == PGOperateResultTargetNotFound")
            failure_end = runner_source.index("if(modelClick) [feedback noteExecution:", failure_start)
            runner_failure = runner_source[failure_start:failure_end]
            (build / "runner_model_failure.inc").write_text(runner_failure, encoding="utf-8")
            exhaustion_marker = "if(modelClick && model.explorationExhausted)"
            exhaustion_start = runner_source.find(exhaustion_marker)
            runner_exhaustion = (runner_source[exhaustion_start:runner_source.index(
                "if(modelClick) operate = [feedback guardVisualOperate:", exhaustion_start)]
                if exhaustion_start >= 0 else "")
            (build / "runner_exploration_exhaustion.inc").write_text(runner_exhaustion, encoding="utf-8")
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                       f"-fmodules-cache-path={build / 'modules'}", "-include", str(prefix),
                       "-I", str(native), "-I", str(build), "-framework", "Foundation", "-framework", "CoreGraphics"]
            includes = sorted({path.parent for path in PRODUCTION_ROOT.glob("peregrine-*/*/*.h")})
            includes.append(PRODUCTION_ROOT / "peregrine-behavior")
            for include in includes:
                command.extend(["-I", str(include)])
            command.extend(str(PRODUCTION_ROOT / path) for path in SOURCES)
            command.extend([str(native / ("preparation_feedback_main.m" if preparation_only else "exploration_scenarios.m")), str(native / "target_readiness_scenarios.m"), str(native / "action_outcome_scenarios.m"), str(native / "visual_control_scenarios.m"), str(native / "alert_choice_scenarios.m"), str(native / "recovery_probe_scenarios.m"), str(native / "device_boundary.m"), "-o", str(build / "scenarios")])
            for name in ("external_outcome_scenarios.m", "execution_receipt_scenarios.m", "external_feedback_scenarios.m", "injection_boundary_scenarios.m", "clipped_geometry_scenarios.m", "hit_test_evidence_scenarios.m", "source_diagnostics_scenarios.m", "visibility_evidence_scenarios.m", "source_integrity_scenarios.m", "anonymous_recovery_scenarios.m", "verification_feedback_scenarios.m", "input_readiness_scenarios.m"):
                if (native / name).exists():
                    command.insert(-2, str(native / name))
            if preparation_only:
                command.insert(-2, str(native / "preparation_feedback_scenarios.m"))
            # Capture inputs and raw outputs BEFORE assertions: red production
            # baselines are evidence too, and must survive TemporaryDirectory.
            archive = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
            destination = pathlib.Path(archive) if archive else None
            if destination and preparation_only:
                destination = destination / "preparation-feedback"
            input_hashes = {}
            if destination:
                destination.mkdir(parents=True, exist_ok=True)
                inputs = {PRODUCTION_ROOT / path for path in SOURCES}
                inputs.add(PRODUCTION_ROOT / "peregrine-runner/run/PGTestRun.m")
                (destination / "runner-model-failure.inc").write_text(runner_failure, encoding="utf-8")
                (destination / "runner-exploration-exhaustion.inc").write_text(runner_exhaustion, encoding="utf-8")
                inputs.update(PRODUCTION_ROOT.glob("peregrine-*/**/*.h"))
                inputs.update(path for path in native.rglob("*") if path.suffix in (".m", ".h"))
                inputs.update((pathlib.Path(__file__).resolve(), ROOT / "tools/crash/collect.py"))
                if (ROOT / "tools/crash/source_report.py").exists():
                    inputs.add(ROOT / "tools/crash/source_report.py")
                inputs.add(ROOT / "tools/launch/tests/fixtures/external-run-20261101-063707.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/hit_fixture_targets.h")
                inputs.add(ROOT / "tools/launch/tests/fixtures/anonymous-recovery-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/candidate-preference-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/common-core-dynamic-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/form-role-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/planning-receipt-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/receipt-attribution-20261104.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/preparation-scope-20261105.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/point-diversity-20261105.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/candidate-rejection-20261105.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/row-context-20261105.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/interior-point-20261106.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/preparation-center-20261105.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/route-goal-20261105.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/binding-query-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/paywall-exit-role-20261102.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/paywall-fresh-exit-20261104.json")
                inputs.add(ROOT / "tools/launch/tests/fixtures/paywall-navigation-20261105.json")
                for path in sorted(inputs):
                    relative = path.relative_to(ROOT)
                    saved = destination / "inputs" / relative
                    saved.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(path, saved)
                    input_hashes[str(relative)] = hashlib.sha256(path.read_bytes()).hexdigest()
                (destination / "prefix.h").write_text(prefix.read_text(), encoding="utf-8")
                (destination / "compile-command.json").write_text(json.dumps({"cwd": str(ROOT), "argv": command}, indent=2), encoding="utf-8")
                (destination / "inputs-sha256.json").write_text(json.dumps(input_hashes, indent=2), encoding="utf-8")
            compile_result = subprocess.run(command, capture_output=True, text=True, timeout=120)
            if destination:
                (destination / "compile.stdout.log").write_text(compile_result.stdout, encoding="utf-8")
                (destination / "compile.stderr.log").write_text(compile_result.stderr, encoding="utf-8")
                (destination / "compile-exit-code.txt").write_text(str(compile_result.returncode), encoding="utf-8")
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr[-16000:])
            fixture_env = {**os.environ, "PEREGRINE_EXTERNAL_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/external-run-20261101-063707.json"),
                           "PEREGRINE_CANDIDATE_PREFERENCE_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/candidate-preference-20261102.json"),
                           "PEREGRINE_COMMON_CORE_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/common-core-dynamic-20261102.json"),
                           "PEREGRINE_FORM_ROLE_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/form-role-20261102.json"),
                           "PEREGRINE_PLANNING_RECEIPT_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/planning-receipt-20261102.json"),
                           "PEREGRINE_ANONYMOUS_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/anonymous-recovery-20261102.json"),
                           "PEREGRINE_BINDING_QUERY_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/binding-query-20261102.json"),
                           "PEREGRINE_PAYWALL_EXIT_FIXTURE": str(ROOT / "tools/launch/tests/fixtures/paywall-exit-role-20261102.json")}
            fixture_env["PEREGRINE_RECEIPT_ATTRIBUTION_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/receipt-attribution-20261104.json")
            fixture_env["PEREGRINE_PREPARATION_SCOPE_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/preparation-scope-20261105.json")
            fixture_env["PEREGRINE_POINT_DIVERSITY_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/point-diversity-20261105.json")
            fixture_env["PEREGRINE_CANDIDATE_REJECTION_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/candidate-rejection-20261105.json")
            fixture_env["PEREGRINE_ROUTE_GOAL_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/route-goal-20261105.json")
            fixture_env["PEREGRINE_PREPARATION_CENTER_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/preparation-center-20261105.json")
            fixture_env["PEREGRINE_ROW_CONTEXT_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/row-context-20261105.json")
            fixture_env["PEREGRINE_INTERIOR_POINT_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/interior-point-20261106.json")
            fixture_env["PEREGRINE_PAYWALL_FRESH_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/paywall-fresh-exit-20261104.json")
            fixture_env["PEREGRINE_PAYWALL_NAVIGATION_FIXTURE"] = str(ROOT / "tools/launch/tests/fixtures/paywall-navigation-20261105.json")
            # The preparation suite exercises 512 real Model choices/cancellations
            # across confirmed families to reach the bounded preference history.
            # Keep a finite host timeout without weakening any device budget.
            result = subprocess.run([str(build / "scenarios")], capture_output=True, text=True,
                                    timeout=120 if preparation_only else 30, env=fixture_env)
            if destination:
                (destination / "scenarios.stdout.json").write_text(result.stdout, encoding="utf-8")
                (destination / "native.log").write_text(result.stderr, encoding="utf-8")
                changed = [path for path, digest in input_hashes.items()
                           if hashlib.sha256((ROOT / path).read_bytes()).hexdigest() != digest]
                (destination / "execution.json").write_text(json.dumps({
                    "exit_code": result.returncode, "changed_inputs_during_run": changed,
                    "runtime": "macOS host; production decisions; simulated device transport",
                }, indent=2), encoding="utf-8")
                self.assertEqual(changed, [], "inputs changed during the archived production baseline")
            self.assertTrue(result.stdout.strip(), result.stderr[-6000:])
            scenarios = json.loads(result.stdout)
            if destination:
                (destination / "scenarios.json").write_text(json.dumps(scenarios, ensure_ascii=False, indent=2), encoding="utf-8")
            passed = sum(scenario["passed"] for scenario in scenarios)
            print(f"\nProduction Objective-C scenarios: {passed}/{len(scenarios)} passed")
            self.assertGreaterEqual(len(scenarios), 11 if preparation_only else 125)
            for scenario in scenarios:
                with self.subTest(scenario=scenario["name"]):
                    self.assertTrue(scenario["passed"], scenario.get("reason", ""))
            self.assertEqual(result.returncode, 0, result.stderr[-6000:])
            if preparation_only:
                return
            # Use actual NSLog anomaly lines from the native player, not a second
            # hand-written copy of the event schema, to exercise the report chain.
            native_log = build / "native.log"
            native_log.write_text(result.stderr, encoding="utf-8")
            spec = importlib.util.spec_from_file_location("whitebox_crash_collect", ROOT / "tools/crash/collect.py")
            collect = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(collect)
            anomalies, _ = collect.read_runner_log(native_log)
            timeouts = [item for item in anomalies if item.get("kind") == "action_timeout"]
            observed = {item["timing"]["slowest_phase"] for item in timeouts}
            self.assertTrue({"resolve_element", "resolve_snapshot", "inject_gesture", "inject_text"} <= observed)
            report = collect.write_report(
                build / "report", "whitebox.execution", timeouts[0]["moment"], timeouts[-1]["moment"],
                [], [], [], {"action_timeout": len(timeouts)}, timeouts,
                {"name": "白盒模拟设备传输", "model": "macOS host"},
                {"name": "生产代码场景（非真机）"})
            self.assertEqual(len(report["timeouts"]), len(timeouts))
            for event, saved in zip(timeouts, report["timeouts"]):
                self.assertEqual(saved["timing"], event["timing"])
                self.assertEqual(saved["action"], event["action"])
            # Two distinct production gate/player feedback scenarios emit their
            # real aggregator summaries. Keep these separate from timeout cases.
            form_reports = []
            recovery_lines = [line for line in result.stderr.splitlines() if "whitebox_recovery_episode " in line]
            self.assertEqual(len(recovery_lines), 1)
            recovery_log = build / "recovery-episode.log"
            recovery_log.write_text(recovery_lines[0] + "\n", encoding="utf-8")
            _, recovery_summary = collect.read_runner_log(recovery_log)
            self.assertEqual(recovery_summary["recovery_episodes_started"], 1)
            self.assertEqual(recovery_summary["recovery_episodes_recovered"], 1)
            self.assertEqual(recovery_summary["recovery_episodes_failed"], 0)
            recovery_folder = build / "recovery-episode"
            collect.write_report(recovery_folder, "whitebox.recovery", timeouts[0]["moment"], timeouts[-1]["moment"],
                                 [], [], [], recovery_summary, [], {"name": "白盒模拟设备传输"},
                                 {"name": "真实专用Gate和Player及后续新观察（非真机）"})
            self.assertIn("恢复后验验证计量", (recovery_folder / "crash-report.md").read_text(encoding="utf-8"))
            form_reports.append(recovery_folder)
            for outcome in ("failure", "success"):
                summary_log = build / f"form-{outcome}.log"
                observed_lines = [line for line in result.stderr.splitlines() if f"whitebox_form_{outcome} " in line]
                self.assertEqual(len(observed_lines), 1)
                summary_log.write_text(observed_lines[0] + "\n", encoding="utf-8")
                _, summary = collect.read_runner_log(summary_log)
                metric = "form_unconfirmed_exits" if outcome == "failure" else "form_confirmed_exits"
                self.assertEqual(summary[metric], 1)
                folder = build / f"form-{outcome}"
                collect.write_report(folder, "whitebox.form", timeouts[0]["moment"], timeouts[-1]["moment"],
                                     [], [], [], summary, [], {"name": "白盒模拟设备传输"},
                                     {"name": f"单次表单{outcome}流程（非真机）"})
                markdown = (folder / "crash-report.md").read_text(encoding="utf-8")
                self.assertIn("表单恢复计量", markdown)
                if outcome == "failure":
                    self.assertNotIn("form_confirmed_exits", summary)
                form_reports.append(folder)
            exploration_log = build / "exploration.log"
            exploration_lines = [line for line in result.stderr.splitlines() if "whitebox_exploration " in line]
            self.assertEqual(len(exploration_lines), 1)
            exploration_log.write_text(exploration_lines[0] + "\n", encoding="utf-8")
            _, exploration_summary = collect.read_runner_log(exploration_log)
            self.assertEqual(exploration_summary["exploration_no_progress"], 3)
            self.assertEqual(exploration_summary["exploration_avoided_targets"], 1)
            self.assertEqual(exploration_summary["target_readiness_ready"], 3)
            self.assertNotIn("exploration_progress_observations", exploration_summary)
            exploration_folder = build / "exploration"
            collect.write_report(exploration_folder, "whitebox.exploration", timeouts[0]["moment"], timeouts[-1]["moment"],
                                 [], [], [], exploration_summary, [], {"name": "白盒模拟设备传输"},
                                 {"name": "三次执行无进展后选择其他控件（非真机）"})
            self.assertIn("普通探索反馈计量", (exploration_folder / "crash-report.md").read_text(encoding="utf-8"))
            form_reports.append(exploration_folder)
            protected_lines = [line for line in result.stderr.splitlines() if "whitebox_protected_outcome " in line]
            self.assertEqual(len(protected_lines), 1)
            protected_log = build / "protected-outcome.log"
            protected_log.write_text(protected_lines[0] + "\n", encoding="utf-8")
            _, protected_summary = collect.read_runner_log(protected_log)
            for metric in ("exploration_protected_entries", "exploration_protected_returns",
                           "exploration_protected_avoided", "exploration_avoided_targets"):
                self.assertEqual(protected_summary[metric], 1)
            self.assertNotIn("exploration_progress_observations", protected_summary)
            self.assertNotIn("exploration_protected_transitions", protected_summary)
            protected_folder = build / "protected-outcome"
            collect.write_report(protected_folder, "whitebox.protected", timeouts[0]["moment"], timeouts[-1]["moment"],
                                 [], [], [], protected_summary, [], {"name": "白盒模拟设备传输"},
                                 {"name": "生产图库专用退出和入口退避（非真机）"})
            self.assertIn("保护场景往返观察", (protected_folder / "crash-report.md").read_text(encoding="utf-8"))
            form_reports.append(protected_folder)
            restart_lines = [line for line in result.stderr.splitlines() if "whitebox_restart " in line]
            self.assertGreaterEqual(len(restart_lines), 2)
            restart_log = build / "restart.log"
            restart_log.write_text(restart_lines[0] + "\n", encoding="utf-8")
            _, restart_summary = collect.read_runner_log(restart_log)
            self.assertEqual(restart_summary["restart_attempts"], 1)
            self.assertEqual(restart_summary["restart_commands_returned"], 1)
            self.assertEqual(restart_summary["restart_execution_failures"], 0)
            restart_folder = build / "restart"
            collect.write_report(restart_folder, "whitebox.restart", timeouts[0]["moment"], timeouts[-1]["moment"],
                                 [], [], [], restart_summary, [], {"name": "白盒模拟设备传输"},
                                 {"name": "真实生产重启边界计量（非真机）"})
            self.assertIn("重启执行计量", (restart_folder / "crash-report.md").read_text(encoding="utf-8"))
            form_reports.append(restart_folder)
            for kind, metric in (("protected", "blocked_protected"), ("restart", "blocked_restart")):
                lines = [line for line in result.stderr.splitlines() if f"whitebox_permission_{kind} " in line]
                self.assertEqual(len(lines), 1)
                permission_log = build / f"permission-{kind}.log"
                permission_log.write_text(lines[0] + "\n", encoding="utf-8")
                _, summary = collect.read_runner_log(permission_log)
                self.assertEqual(summary[metric], 1)
                self.assertEqual(summary["restart_attempts"], 0)
                folder = build / f"permission-{kind}"
                collect.write_report(folder, "whitebox.permission", timeouts[0]["moment"], timeouts[-1]["moment"],
                                     [], [], [], summary, [], {"name": "白盒模拟设备传输"},
                                     {"name": "真实共同许可阻断（非真机）"})
                markdown = (folder / "crash-report.md").read_text(encoding="utf-8")
                self.assertIn("保护场景许可阻断" if kind == "protected" else "全局禁止重启阻断", markdown)
                form_reports.append(folder)
            archive = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
            if archive:
                destination = pathlib.Path(archive)
                destination.mkdir(parents=True, exist_ok=True)
                shutil.copy2(native_log, destination / "native.log")
                for file in (build / "report").glob("crash-report.*"):
                    shutil.copy2(file, destination / file.name)
                for folder in form_reports:
                    shutil.copytree(folder, destination / folder.name, dirs_exist_ok=True)
                (destination / "scenarios.json").write_text(json.dumps(scenarios, ensure_ascii=False, indent=2), encoding="utf-8")


if __name__ == "__main__":
    unittest.main(verbosity=2)
