"""Compile the production paywall chain; reconstructed semantics are not a tree replay."""
import hashlib
import json
import os
import pathlib
import platform
import subprocess
import tempfile
import unittest

# Reuse the existing production-source inventory, without its scenario main or
# registrations. This standalone executable has only paywall scenarios.
if __package__:
    from .test_native_exploration import ROOT, SOURCES
else:
    from test_native_exploration import ROOT, SOURCES


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS host compiler")
class PaywallRecoveryTests(unittest.TestCase):
    def test_production_paywall_chain(self):
        native = pathlib.Path(__file__).parent / "native"
        with tempfile.TemporaryDirectory(prefix="peregrine-paywall-") as directory:
            build = pathlib.Path(directory)
            prefix = build / "prefix.h"
            prefix.write_text(
                "#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
                "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
                "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n- (CGPoint)CGPointValue;\n@end\n")
            command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                       "-DPG_PAYWALL_SCENARIOS_MAIN=1",
                       f"-fmodules-cache-path={build / 'modules'}", "-include", str(prefix),
                       "-I", str(native), "-framework", "Foundation", "-framework", "CoreGraphics"]
            includes = sorted({path.parent for path in (ROOT / "Peregrine").glob("peregrine-*/*/*.h")})
            for include in [*includes, ROOT / "Peregrine/peregrine-behavior"]:
                command.extend(["-I", str(include)])
            sources = [ROOT / "Peregrine" / source for source in SOURCES]
            sources.extend([native / "paywall_recovery_scenarios.m", native / "device_boundary.m"])
            command.extend([*(str(source) for source in sources), "-o", str(build / "scenarios")])
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-12000:])
            result = subprocess.run([str(build / "scenarios")], capture_output=True, text=True, timeout=30)
            self.assertTrue(result.stdout.strip(), result.stderr[-6000:])
            scenarios = json.loads(result.stdout)
            prefix = os.environ.get("PEREGRINE_PAYWALL_EVIDENCE_PREFIX")
            if prefix:
                evidence = pathlib.Path(prefix)
                evidence.parent.mkdir(parents=True, exist_ok=True)
                evidence.with_suffix(".json").write_text(result.stdout, encoding="utf-8")
                evidence.with_suffix(".log").write_text(result.stderr, encoding="utf-8")
                provenance = {
                    "kind": "screenshot/action-evidence semantic reconstruction; NOT original tree replay",
                    "screenshot": "/private/tmp/recovery-baseline-0041.jpg",
                    "historical_events": "tools/launch/.local/protected-outcomes-20261101/smoke/peregrine-events.jsonl",
                    "run": "run_20261101_003653", "event_sequences": [466, 552],
                    "assumptions": "Synthetic frames and static/action roles except the two logged buttons. No original complete hierarchy was saved.",
                    "exit_code": result.returncode,
                    "passed": sum(bool(item["passed"]) for item in scenarios), "total": len(scenarios),
                    "source_sha256": {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sources},
                }
                evidence.with_suffix(".sources.json").write_text(json.dumps(provenance, indent=2), encoding="utf-8")
            failed = [item for item in scenarios if not item["passed"]]
            print(f"\nProduction paywall scenarios: {len(scenarios) - len(failed)}/{len(scenarios)} passed")
            self.assertFalse(failed, json.dumps(failed, ensure_ascii=False, indent=2))
            self.assertEqual(result.returncode, 0, result.stderr[-6000:])


if __name__ == "__main__":
    unittest.main()
