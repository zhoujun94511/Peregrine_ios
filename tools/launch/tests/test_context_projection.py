"""Real producer methods -> Gate/Feedback/Runner choice/Readiness/Player.

The capture/cache lifecycle and device are substituted. Producer method bodies
and the Runner choice expression are extracted unchanged from production.
"""
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

import test_native_exploration as native

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = Path(os.environ.get("PEREGRINE_CONTEXT_PRODUCTION", ROOT / "Peregrine"))
NATIVE = Path(__file__).parent / "native"


def method(source, name):
    start = source.index(name)
    following = source.find("\n- (", start + len(name))
    if following < 0:
        following = source.index("\n@end", start)
    return source[start:following].strip()


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS Objective-C compiler")
class ContextProjectionTests(unittest.TestCase):
    def test_producer_to_execution(self):
        archive = Path(os.environ.get("PEREGRINE_CONTEXT_EVIDENCE", tempfile.mkdtemp(prefix="pg-context-evidence-")))
        archive.mkdir(parents=True, exist_ok=True)
        source = (PRODUCTION / "peregrine-runner/screen/PGStepScreen.m").read_text()
        methods = []
        for selector in ("- (void)setNodes:", "- (NSArray<PGElementNode *> *)explorationNodes",
                         "- (NSArray<PGElementNode *> *)pointNodesClearOfExcluded:",
                         "- (NSArray<PGElementNode *> *)nodes:",
                         "- (NSArray<PGElementNode *> *)operableSnapshotNodes:",
                         "- (BOOL)adoptOperableSnapshot:"):
            if selector in source:
                methods.append(method(source, selector))
        if "- (NSArray<PGElementNode *> *)explorationNodes" not in source:
            methods.append("- (NSArray *)explorationNodes {return self.nodes;}")
        header = (PRODUCTION / "peregrine-runner/screen/PGStepScreen.h").read_text(encoding="utf-8")
        # Older production trees kept these ivars in PGStepScreen.m.
        ivars = '' if '_explorationNodes;' in header else (
            ' { NSArray *_explorationNodes, *_cachedNodes, *_cachedVisualEvidence; '
            'uint64_t _cachedFingerprint; NSString *_traceCacheObservationID, *_cachedActivity; '
            'BOOL _cachedOutside, _cachedPointTree, _cachedCorrectionDone; }')
        producer = ('@implementation PGStepScreen' + ivars + '\n'
                    '@synthesize nodes = _nodes;\n' + "\n".join(methods) + '\n'
                    '- (void)discardTreeCache {}\n'
                    '- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)app {'
                    'PGStepSnapshot *s=[PGStepSnapshot new];s.nodes=PGHostStepSnapshotNodes ?: self.nodes;return s;}\n@end\n')
        (archive / "producer.inc").write_text(producer)
        runner = (PRODUCTION / "peregrine-runner/run/PGTestRun.m").read_text()
        start = runner.index("PGOperate *operate = remote.act.length")
        end = runner.index("\n            if(!higherPriority", start)
        (archive / "runner-choice.inc").write_text(runner[start:end])
        fixture = ROOT / "tools/launch/tests/fixtures/context-projection-20261106.json"
        with tempfile.TemporaryDirectory(prefix="pg-context-build-") as name:
            build = Path(name)
            prefix = build / "prefix.h"
            prefix.write_text('#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n'
                              '@class UIImage;\n@interface NSValue (PGHostCGPoint)\n'
                              '+ (NSValue *)valueWithCGPoint:(CGPoint)p;\n- (CGPoint)CGPointValue;\n@end\n')
            (build / "runner_model_failure.inc").write_text("")
            (build / "runner_exploration_exhaustion.inc").write_text("")
            driver = build / "main.m"
            driver.write_text('#define PGSTEP_PRODUCER_IMPLEMENTATION "producer.inc"\n'
                              '#define main PGUnusedMain\n#include "exploration_scenarios.m"\n#undef main\n'
                              '#include "context_projection_scenarios.h"\n'
                              'int main(void){@autoreleasepool{NSArray *a=PGContextProjectionScenarios();'
                              'puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:a options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);'
                              'for(NSDictionary *r in a)if(![r[@"passed"] boolValue])return 1;}return 0;}\n')
            sources = [PRODUCTION / p for p in native.SOURCES]
            extras = ("target_readiness", "action_outcome", "visual_control", "alert_choice", "recovery_probe",
                      "external_outcome", "execution_receipt", "external_feedback", "injection_boundary",
                      "clipped_geometry", "hit_test_evidence", "source_diagnostics", "visibility_evidence",
                      "source_integrity", "anonymous_recovery", "verification_feedback", "input_readiness")
            sources += [NATIVE / (p + "_scenarios.m") for p in extras]
            sources += [NATIVE / "device_boundary.m", driver]
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules", "-include", str(prefix),
                       "-fmodules-cache-path=" + str(build / "modules"), "-I", str(NATIVE), "-I", str(archive), "-I", str(build),
                       "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision", "-framework", "CoreML"]
            for p in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(p)]
            command += [str(p) for p in sources] + ["-o", str(build / "test")]
            inputs = set(sources) | set(PRODUCTION.glob("peregrine-*/**/*.h")) | set(NATIVE.glob("*.h"))
            inputs |= {PRODUCTION / p for p in ("peregrine-runner/screen/PGStepScreen.m", "peregrine-runner/run/PGTestRun.m")}
            inputs |= {Path(__file__), NATIVE / "exploration_scenarios.m", fixture}
            hashes = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
            (archive / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2))
            compiled = subprocess.run(command, text=True, capture_output=True, timeout=120)
            (archive / "compile.log").write_text(compiled.stdout + compiled.stderr)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-7000:])
            result = subprocess.run([str(build / "test")], text=True, capture_output=True, timeout=90,
                                    env=dict(os.environ, PEREGRINE_CONTEXT_FIXTURE=str(fixture)))
            (archive / "run.log").write_text(result.stderr)
            (archive / "scenarios.json").write_text(result.stdout)
            rows = json.loads(result.stdout)
            for row in rows:
                with self.subTest(scenario=row["name"]):
                    self.assertTrue(row["passed"], row)
            self.assertEqual(result.returncode, 0)
            self.assertFalse([str(p) for p in inputs if hashlib.sha256(p.read_bytes()).hexdigest() != hashes[str(p)]])
            print(f"Context projection production chain: {len(rows)}/{len(rows)} passed; {archive}")
