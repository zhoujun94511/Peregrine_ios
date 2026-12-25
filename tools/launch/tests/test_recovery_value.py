"""Offline E3 replay against one complete production tree, including frozen trees.

The temporary driver includes the preparation helpers and the new scenario
header without changing any existing native registration. Production Probe,
Ledger, Feedback, preparation budget, planner and Player run together; capture,
time and device transport are host fixtures, not real iOS execution.
"""
import hashlib
import json
import os
import pathlib
import platform
import subprocess
import tempfile
import unittest

from test_native_exploration import SOURCES


ROOT = pathlib.Path(__file__).resolve().parents[3]
NATIVE = pathlib.Path(__file__).parent / "native"
PRODUCTION = pathlib.Path(os.environ.get(
    "PEREGRINE_NATIVE_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
COMPANIONS = (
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


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS Foundation and clang")
class RecoveryValueTests(unittest.TestCase):
    def test_production_recovery_value_chain(self):
        report_root = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        report = (pathlib.Path(report_root) / "recovery-value" if report_root else
                  pathlib.Path(tempfile.mkdtemp(prefix="recovery-value-report-")))
        report.mkdir(parents=True, exist_ok=True)
        inputs = {f"production/{p.relative_to(PRODUCTION)}": p for p in
                  (*PRODUCTION.glob("peregrine-*/**/*.h"), *(PRODUCTION / p for p in SOURCES))}
        inputs.update({f"native/{p.name}": p for p in NATIVE.rglob("*")
                       if p.suffix in (".h", ".m")})
        inputs["test_recovery_value.py"] = pathlib.Path(__file__).resolve()
        inputs["test_native_exploration.py"] = pathlib.Path(__file__).with_name("test_native_exploration.py")
        runner_path = PRODUCTION / "peregrine-runner/run/PGTestRun.m"
        inputs["production/peregrine-runner/run/PGTestRun.m"] = runner_path
        hashes = {name: hashlib.sha256(p.read_bytes()).hexdigest() for name, p in inputs.items()}
        (report / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2))
        for name, p in inputs.items():
            saved = report / "inputs" / name
            saved.parent.mkdir(parents=True, exist_ok=True)
            saved.write_bytes(p.read_bytes())
        manifest = {"production_root": str(PRODUCTION), "device_started": False,
                    "network_used": False, "registration_modified": False}
        try:
            with tempfile.TemporaryDirectory(prefix="peregrine-recovery-value-") as directory:
                build = pathlib.Path(directory)
                prefix = (
                    "#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
                    "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
                    "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
                    "- (CGPoint)CGPointValue;\n@end\n")
                driver = (
                    '#include "preparation_feedback_scenarios.m"\n'
                    '#include "recovery_value_scenarios.h"\n'
                    'int main(void) { @autoreleasepool {\n'
                    'NSArray *rows=PGRecoveryValueScenarios();\n'
                    'puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rows '
                    'options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);\n'
                    'for(NSDictionary *r in rows) if(![r[@"passed"] boolValue]) return 1;\n'
                    '} return 0; }\n')
                transport = '#define main PGUnusedExplorationMain\n#include "exploration_scenarios.m"\n'
                runner = runner_path.read_text()
                start = runner.index("if(modelClick && (result == PGOperateResultTargetNotFound")
                end = runner.index("if(modelClick) [feedback noteExecution:", start)
                failure = runner[start:end]
                marker = "if(modelClick && model.explorationExhausted)"
                start = runner.find(marker)
                exhaustion = runner[start:runner.index(
                    "if(modelClick) operate = [feedback guardVisualOperate:", start)] if start >= 0 else ""
                for name, content in {"prefix.h": prefix, "driver.m": driver, "transport.m": transport,
                                      "runner_model_failure.inc": failure,
                                      "runner_exploration_exhaustion.inc": exhaustion}.items():
                    (build / name).write_text(content)
                    (report / name).write_text(content)
                command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                           f"-fmodules-cache-path={build / 'modules'}", "-include", str(build / "prefix.h"),
                           "-I", str(NATIVE), "-I", str(build), "-framework", "Foundation",
                           "-framework", "CoreGraphics"]
                for include in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")}):
                    command.extend(["-I", str(include)])
                command.extend(["-I", str(PRODUCTION / "peregrine-behavior")])
                command.extend(str(PRODUCTION / p) for p in SOURCES)
                command.extend(str(NATIVE / p) for p in COMPANIONS)
                command.extend([str(build / "transport.m"), str(build / "driver.m"), "-o", str(build / "scenarios")])
                (report / "compile-command.json").write_text(json.dumps(command, indent=2))
                compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
                manifest["compile_exit_code"] = compiled.returncode
                (report / "compile.stdout.log").write_text(compiled.stdout)
                (report / "compile.stderr.log").write_text(compiled.stderr)
                self.assertEqual(compiled.returncode, 0, compiled.stderr[-12000:])
                ran = subprocess.run([str(build / "scenarios")], capture_output=True, text=True, timeout=45)
                manifest["native_exit_code"] = ran.returncode
                (report / "native.stdout.log").write_text(ran.stdout)
                (report / "native.stderr.log").write_text(ran.stderr)
                rows = json.loads(ran.stdout)
                (report / "scenarios.json").write_text(json.dumps(rows, ensure_ascii=False, indent=2))
                manifest.update(scenarios=len(rows), passed=sum(bool(r["passed"]) for r in rows),
                                failures=[{"name": r["name"], "reason": r.get("reason")} for r in rows if not r["passed"]])
                changed = [name for name, p in inputs.items()
                           if hashlib.sha256(p.read_bytes()).hexdigest() != hashes[name]]
                manifest["changed_inputs_during_run"] = changed
                self.assertEqual(changed, [], "shared inputs changed during this replay; rerun for stable evidence")
                self.assertGreaterEqual(len(rows), 50)
                for row in rows:
                    with self.subTest(scenario=row["name"]):
                        self.assertTrue(row["passed"], row.get("reason"))
                self.assertEqual(ran.returncode, 0, ran.stderr[-4000:])
        finally:
            (report / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    unittest.main()
