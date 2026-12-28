"""Image exhaustion: real Gates/Policy/Player/AppWatch and extracted Runner branches.

No capture, XCTest runtime, phone, or full runWithEnvironment lifecycle is exercised.
The generated driver is intentionally local; common native registration is untouched.
"""
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

import test_native_exploration as native_suite

ROOT = native_suite.ROOT
PRODUCTION = native_suite.PRODUCTION_ROOT
NATIVE = Path(__file__).parent / "native"


def between(text, start, end):
    return text[text.index(start):text.index(end, text.index(start))]


@unittest.skipUnless(platform.system() == "Darwin", "requires local macOS compiler")
class ImageExhaustionTests(unittest.TestCase):
    SCENARIO_HEADER = "image_exhaustion_scenarios.h"
    SCENARIO_FUNCTION = "PGImageExhaustionScenarios"
    EVIDENCE_NAME = "image-exhaustion"

    def test_production_image_runner_path(self):
        archive_root = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        explicit_archive = os.environ.get("PEREGRINE_" + self.EVIDENCE_NAME.upper().replace("-", "_") + "_EVIDENCE_DIR")
        if self.EVIDENCE_NAME == "image-exhaustion":
            explicit_archive = os.environ.get("PEREGRINE_IMAGE_EVIDENCE_DIR", explicit_archive)
        if explicit_archive:
            archive = Path(explicit_archive)
        elif archive_root:
            archive = Path(archive_root) / self.EVIDENCE_NAME
        else:
            archive = Path(tempfile.mkdtemp(prefix="image-evidence-"))
        archive.mkdir(parents=True, exist_ok=True)
        runner = (PRODUCTION / "peregrine-runner/run/PGTestRun.m").read_text()
        helpers_path = PRODUCTION / "peregrine-runner/run/PGTestRunSessionHelpers.m"
        helpers = helpers_path.read_text(encoding="utf-8")
        fragments = {
            "runner-image.inc": between(runner, "PGOverlayDecision *overlay = [outsideGate", "NSURL *schemaURL"),
            "runner-watchdog.inc": between(runner, "if([appWatch consumeSlowStep]", "PGForegroundWatch process ="),
            "runner-alert.inc": between(runner, "if(alertHandled)", "if([appWatch consumeSlowStep]"),
            "runner-process.inc": between(runner, "PGForegroundWatch process =", "if(!stubAlive && ([appWatch coverHoldActive]"),
            "runner-cover.inc": between(runner, "if(!stubAlive || screens.outside)", "if(screens.activity.length == 0)"),
            "runner-admission.inc": between(runner, "if(![PGObservationAdmission admitScreen:", "if(!stubAlive || screens.outside)"),
            "runner-store.inc": between(runner, "BOOL externalStorePage =", "PGOverlayDecision *overlay = [outsideGate"),
            "runner-outside-score.inc": between(helpers, "void PGNoteOutside(", "@implementation PGTestRunSessionHelpers"),
            "runner-return.inc": between(helpers, "void PGReturnToApp(", "void PGNoteOutside("),
            "runner-end.inc": between(runner, "NSMutableDictionary *endFields =", "[endFields addEntriesFromDictionary:[score fields]];"),
            "runner-cycle.inc": between(runner, "if(modelClick && model.explorationExhausted)", "if(modelClick) operate = [feedback guardVisualOperate:"),
        }
        for name, fragment in fragments.items():
            (archive / name).write_text(fragment)
        with tempfile.TemporaryDirectory(prefix="pg-image-build-") as directory:
            build = Path(directory)
            prefix = build / "prefix.h"
            prefix.write_text('#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n'
                              '@class UIImage;\n@interface NSValue (PGHostCGPoint)\n'
                              '+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n- (CGPoint)CGPointValue;\n@end\n')
            # Existing fixtures supply only observation and device transport;
            # no suite is run and no permanent native registry is changed.
            (build / "runner_model_failure.inc").write_text("")
            (build / "runner_exploration_exhaustion.inc").write_text(fragments["runner-cycle.inc"])
            driver = build / "image_main.m"
            driver.write_text('#define main PGUnusedNativeMain\n#include "exploration_scenarios.m"\n#undef main\n'
                              f'#include "{self.SCENARIO_HEADER}"\n'
                              f'int main(void) {{ @autoreleasepool {{ NSArray *rows={self.SCENARIO_FUNCTION}();\n'
                              'puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rows options:0 error:NULL] '
                              'encoding:NSUTF8StringEncoding].UTF8String);\n'
                              'for(NSDictionary *r in rows) if(![r[@"passed"] boolValue]) return 1; } return 0; }\n')
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                       f"-fmodules-cache-path={build / 'modules'}", "-include", str(prefix),
                       "-I", str(NATIVE), "-I", str(archive), "-I", str(build),
                       "-framework", "Foundation", "-framework", "CoreGraphics"]
            for include in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(include)]
            sources = [PRODUCTION / p for p in native_suite.SOURCES]
            sources += [PRODUCTION / "peregrine-runner/record/PGExploreScore.m"]
            fixture_names = ("target_readiness", "action_outcome", "visual_control", "alert_choice", "recovery_probe",
                             "external_outcome", "execution_receipt", "external_feedback", "injection_boundary",
                             "clipped_geometry", "hit_test_evidence", "source_diagnostics", "visibility_evidence",
                             "source_integrity", "anonymous_recovery", "verification_feedback", "input_readiness")
            sources += [NATIVE / f"{n}_scenarios.m" for n in fixture_names]
            sources += [NATIVE / "device_boundary.m", driver]
            command += [str(p) for p in sources] + ["-o", str(build / "image")]
            inputs = set(sources) | set(PRODUCTION.glob("peregrine-*/**/*.h")) | set(NATIVE.glob("*.h"))
            inputs |= {PRODUCTION / "peregrine-runner/run/PGTestRun.m", helpers_path, Path(__file__), NATIVE / "exploration_scenarios.m"}
            hashes = {str(p.resolve()): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
            (archive / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2))
            (archive / "compile-command.json").write_text(json.dumps(command, indent=2))
            (archive / "image_main.m").write_text(driver.read_text())
            compiled = subprocess.run(command, text=True, capture_output=True, timeout=120)
            (archive / "compile.log").write_text(compiled.stdout + compiled.stderr)
            (archive / "compile-exit.txt").write_text(str(compiled.returncode))
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-14000:])
            env = dict(os.environ, PEREGRINE_PAYWALL_EXHAUSTION_FIXTURE=str(NATIVE.parent / "fixtures/paywall-exhaustion-20261106.json"))
            result = subprocess.run([str(build / "image")], capture_output=True, text=True, timeout=45, env=env)
            (archive / "native.log").write_text(result.stderr)
            (archive / "scenarios.json").write_text(result.stdout)
            changed = [p for p, sha in hashes.items() if hashlib.sha256(Path(p).read_bytes()).hexdigest() != sha]
            (archive / "execution.json").write_text(json.dumps({"exit_code": result.returncode, "changed_inputs": changed,
                "boundary": "extracted Runner branches, production Gates/Policy/Player/AppWatch; host observations/transport"}, indent=2))
            self.assertEqual(changed, [])
            rows = json.loads(result.stdout)
            for row in rows:
                with self.subTest(scenario=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason"))
            self.assertEqual(result.returncode, 0)
            print(f"{self.EVIDENCE_NAME} production scenarios: {len(rows)}/{len(rows)} passed; {archive}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
