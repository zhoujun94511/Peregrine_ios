"""Bounded ad-close posterior contract through production Gate/policy/Player.

Run this file only; no device, Simulator, or existing full suite is executed.
PEREGRINE_NATIVE_PRODUCTION_ROOT can select a frozen production baseline.
PEREGRINE_WHITEBOX_REPORT_DIR preserves inputs and raw red/green evidence.
An evidence directory with a prior compile command is never overwritten.
"""
import hashlib
import json
import os
import pathlib
import platform
import shutil
import subprocess
import tempfile
import unittest

from test_native_exploration import PRODUCTION_ROOT, ROOT, SOURCES


@unittest.skipUnless(platform.system() == "Darwin", "native decisions require macOS and Xcode")
class AdExitTests(unittest.TestCase):
    def test_production_ad_exit_contract(self):
        self._run_contract(False)

    def test_production_visual_ad_gate_contract(self):
        self._run_contract(True)

    def _run_contract(self, visual):
        native = pathlib.Path(__file__).parent / "native"
        # exploration_scenarios.m supplies the existing host-only observation
        # boundary. Its renamed, uncalled main still needs these linked symbols.
        existing = (
            "target_readiness_scenarios.m", "action_outcome_scenarios.m",
            "visual_control_scenarios.m", "alert_choice_scenarios.m",
            "recovery_probe_scenarios.m", "device_boundary.m",
            "external_outcome_scenarios.m", "execution_receipt_scenarios.m",
            "external_feedback_scenarios.m", "injection_boundary_scenarios.m",
            "clipped_geometry_scenarios.m", "hit_test_evidence_scenarios.m",
            "source_diagnostics_scenarios.m", "visibility_evidence_scenarios.m",
            "source_integrity_scenarios.m", "anonymous_recovery_scenarios.m",
            "verification_feedback_scenarios.m", "input_readiness_scenarios.m",
        )
        report = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        destination = pathlib.Path(report).resolve() / ("ad-visual-gate" if visual else "ad-exit") if report else None
        if destination:
            destination.mkdir(parents=True, exist_ok=True)
            self.assertFalse((destination / "compile-command.json").exists(),
                             "Evidence already exists: choose a fresh directory; red failures must survive")
        with tempfile.TemporaryDirectory(prefix="peregrine-ad-exit-") as directory:
            build = pathlib.Path(directory)
            prefix = build / "prefix.h"
            prefix.write_text(
                "#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
                "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
                "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
                "- (CGPoint)CGPointValue;\n@end\n", encoding="utf-8")
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                       f"-fmodules-cache-path={build / 'modules'}", "-include", str(prefix),
                       "-I", str(native), "-framework", "Foundation", "-framework", "CoreGraphics"]
            includes = sorted({path.parent for path in PRODUCTION_ROOT.glob("peregrine-*/*/*.h")})
            for include in [*includes, PRODUCTION_ROOT / "peregrine-behavior"]:
                command.extend(["-I", str(include)])
            command.extend(str(PRODUCTION_ROOT / path) for path in SOURCES)
            command.extend(str(native / name) for name in (("ad_visual_gate_main.m", *existing) if visual else ("ad_exit_main.m", "ad_exit_scenarios.m", *existing))
                           if (native / name).exists())
            command.extend(["-o", str(build / "scenarios")])

            inputs = {f"Peregrine/{path}": PRODUCTION_ROOT / path for path in SOURCES}
            inputs.update({f"Peregrine/{path.relative_to(PRODUCTION_ROOT)}": path
                           for path in PRODUCTION_ROOT.glob("peregrine-*/**/*.h")})
            inputs.update({str(path.relative_to(ROOT)): path for path in native.rglob("*")
                           if path.suffix in (".m", ".h")})
            inputs[str(pathlib.Path(__file__).resolve().relative_to(ROOT))] = pathlib.Path(__file__).resolve()
            inputs["tools/launch/tests/test_native_exploration.py"] = native.parent / "test_native_exploration.py"
            fixture = native.parent / "fixtures/ad-close-evidence-20261102.json"
            inputs[str(fixture.relative_to(ROOT))] = fixture
            hashes = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in inputs.items()}
            if destination:
                for name, source in inputs.items():
                    saved = destination / "inputs" / name
                    saved.parent.mkdir(parents=True, exist_ok=True)
                    if source.resolve() != saved.resolve():
                        shutil.copy2(source, saved)
                (destination / "prefix.h").write_text(prefix.read_text(), encoding="utf-8")
                (destination / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2), encoding="utf-8")
                (destination / "compile-command.json").write_text(json.dumps({
                    "cwd": str(ROOT), "production_root": str(PRODUCTION_ROOT), "argv": command,
                }, indent=2), encoding="utf-8")
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            if destination:
                (destination / "compile.stdout.log").write_text(compiled.stdout, encoding="utf-8")
                (destination / "compile.stderr.log").write_text(compiled.stderr, encoding="utf-8")
                (destination / "compile-exit-code.txt").write_text(str(compiled.returncode), encoding="utf-8")
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-16000:])
            environment = dict(os.environ, PEREGRINE_AD_CLOSE_FIXTURE=str(fixture))
            result = subprocess.run([str(build / "scenarios")], capture_output=True, text=True, timeout=60,
                                    env=environment)
            changed = [name for name, path in inputs.items()
                       if hashlib.sha256(path.read_bytes()).hexdigest() != hashes[name]]
            if destination:
                (destination / "scenarios.stdout.json").write_text(result.stdout, encoding="utf-8")
                (destination / "native.log").write_text(result.stderr, encoding="utf-8")
                (destination / "execution.json").write_text(json.dumps({
                    "exit_code": result.returncode, "changed_inputs_during_run": changed,
                    "runtime": "macOS host; real Gate/ExecutionPolicy/Player/AnomalyTrail; simulated device transport",
                }, indent=2), encoding="utf-8")
            self.assertEqual(changed, [], "A compiled input changed during the archived run")
            self.assertTrue(result.stdout.strip(), result.stderr[-6000:])
            scenarios = json.loads(result.stdout)
            if destination:
                (destination / "scenarios.json").write_text(
                    json.dumps(scenarios, ensure_ascii=False, indent=2), encoding="utf-8")
            passed = sum(row["passed"] for row in scenarios)
            print(f"\nProduction ad-exit scenarios: {passed}/{len(scenarios)} passed", flush=True)
            self.assertGreaterEqual(len(scenarios), 8)
            for row in scenarios:
                with self.subTest(scenario=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason", ""))
            self.assertEqual(result.returncode, 0, result.stderr[-6000:])


if __name__ == "__main__":
    unittest.main()
