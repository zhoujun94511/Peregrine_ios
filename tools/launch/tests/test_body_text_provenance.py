"""Real public-snapshot producer and snapshot codec, without device/network.

The shared host carrier replaces XCTest transport, not conversion or validation.
Inputs, compile/run streams and scenarios are preserved for every red/green run.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
NATIVE = Path(__file__).parent / "native"


@unittest.skipUnless(platform.system() == "Darwin", "requires Apple Foundation")
class BodyTextProvenanceTests(unittest.TestCase):
    def test_real_capture_assignment(self):
        prod = Path(os.environ.get("PEREGRINE_BODY_TEXT_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
        archive_root = Path(os.environ.get("PEREGRINE_BODY_TEXT_REPORT_DIR", ROOT / "tools/launch/.local/anonymous-recovery-20261102/body-text-green"))
        archive_root.mkdir(parents=True, exist_ok=True)
        build = Path(tempfile.mkdtemp(prefix="capture-", dir=archive_root))
        sources = ("peregrine-runner/screen/PGStepScreen.m", "peregrine-runner/screen/PGStepScreen+VisualAugment.m", "peregrine-runner/screen/PGScreenOCR.m",
                   "peregrine-runner/screen/PGVisualIconDetector.m", "peregrine-behavior/screen/PGOverlayRules.m",
                   "peregrine-behavior/session/PGLexicon.m", "peregrine-runner/record/PGSourceDiagnostics.m",
                   "peregrine-behavior/screen/PGElementTree.m", "peregrine-behavior/screen/PGElementGeometry.m",
                   "peregrine-behavior/screen/PGHitTestEvidence.m", "peregrine-behavior/screen/PGVisibilityEvidence.m",
                   "peregrine-behavior/screen/PGTreeIntegrity.m")
        if (prod / "peregrine-behavior/screen/PGNodeOwnership.m").exists():
            sources += ("peregrine-behavior/screen/PGNodeOwnership.m",)
        if (prod / "peregrine-runner/run/PGXCTestIdleBudget.m").exists():
            sources += ("peregrine-runner/run/PGXCTestIdleBudget.m",)
        original = {str(Path("Peregrine") / p.relative_to(prod)): p for p in set(prod / s for s in sources)}
        original.update({str(Path("Peregrine") / p.relative_to(prod)): p for p in prod.glob("peregrine-*/**/*.h")})
        original.update({str(p.relative_to(ROOT)): p for p in [Path(__file__), NATIVE / "body_text_capture_scenarios.m", NATIVE / "source_capture_harness.m", NATIVE / "source_capture_prefix.h", *NATIVE.glob("**/*.h")]})
        inputs = build / "inputs"
        hashes = {}
        for relative, path in original.items():
            data = path.read_bytes()
            target = inputs / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            hashes[relative] = hashlib.sha256(data).hexdigest()
        (build / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2) + "\n")
        frozen_prod = inputs / "Peregrine"
        native = inputs / "tools/launch/tests/native"
        command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fblocks", "-fmodules",
                   f"-fmodules-cache-path={build / 'modules'}", "-Wno-nonnull", "-include", str(native / "source_capture_prefix.h"),
                   "-I", str(native), "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision", "-framework", "CoreML"]
        for include in sorted({p.parent for p in frozen_prod.glob("peregrine-*/**/*.h")} | {frozen_prod / "peregrine-behavior"}):
            command.extend(["-I", str(include)])
        command.extend(str(frozen_prod / s) for s in sources)
        command.extend([str(native / "body_text_capture_scenarios.m"), "-o", str(build / "scenarios")])
        (build / "compile-command.json").write_text(json.dumps(command, indent=2) + "\n")
        compiled = subprocess.run(command, capture_output=True, text=True, timeout=90)
        for stream in ("stdout", "stderr"):
            (build / f"compile.{stream}").write_text(getattr(compiled, stream))
        (build / "compile-exit-code.txt").write_text(str(compiled.returncode) + "\n")
        print(f"\nBody text real capture evidence: {build}")
        self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
        result = subprocess.run([str(build / "scenarios")], capture_output=True, text=True, timeout=30)
        (build / "native.stdout").write_text(result.stdout)
        (build / "native.stderr").write_text(result.stderr)
        (build / "native-exit-code.txt").write_text(str(result.returncode) + "\n")
        report = json.loads(result.stdout)
        (build / "scenarios.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        self.assertEqual(len(report["scenarios"]), 7)
        self.assertFalse([r for r in report["scenarios"] if not r["passed"]], report)
        self.assertEqual(result.returncode, 0)

    def test_real_producer_and_codec(self):
        prod = Path(os.environ.get("PEREGRINE_BODY_TEXT_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
        archive_root = Path(os.environ.get("PEREGRINE_BODY_TEXT_REPORT_DIR", ROOT / "tools/launch/.local/anonymous-recovery-20261102/body-text-green"))
        archive_root.mkdir(parents=True, exist_ok=True)
        build = Path(tempfile.mkdtemp(prefix="producer-codec-", dir=archive_root))
        # Source catalog is read only. Freeze all build inputs before compilation.
        previous = os.environ.get("PEREGRINE_NATIVE_PRODUCTION_ROOT")
        os.environ["PEREGRINE_NATIVE_PRODUCTION_ROOT"] = str(prod)
        try:
            spec = importlib.util.spec_from_file_location("body_text_source_catalog", Path(__file__).parent / "test_native_exploration.py")
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        finally:
            if previous is None:
                os.environ.pop("PEREGRINE_NATIVE_PRODUCTION_ROOT", None)
            else:
                os.environ["PEREGRINE_NATIVE_PRODUCTION_ROOT"] = previous
        # Recovery identities are owned by another slice and are not exercised.
        sources = tuple(s for s in module.SOURCES if not s.endswith(("PGRecoveryProbe.m", "PGRecoveryIdentity.m"))) + (
            "peregrine-runner/screen/PGSnapshotTree.m", "peregrine-behavior/session/PGEnvironment.m")
        inputs = build / "inputs"
        original = {str(Path("Peregrine") / p.relative_to(prod)): p for p in set(prod / s for s in sources)}
        original.update({str(Path("Peregrine") / p.relative_to(prod)): p for p in prod.glob("peregrine-*/**/*.h")})
        device_fixture = Path(os.environ.get("PEREGRINE_ANONYMOUS_DEVICE_FIXTURE", ROOT / "tools/launch/tests/fixtures/anonymous_recovery_fixture.m")).resolve()
        fixture_files = [Path(__file__), NATIVE / "body_text_provenance_scenarios.m", NATIVE / "snapshot_pipeline_scenarios.m", NATIVE / "device_boundary.m", device_fixture, *NATIVE.glob("**/*.h")]
        original.update({str(p.relative_to(ROOT)): p for p in fixture_files})
        hashes = {}
        for relative, p in original.items():
            data = p.read_bytes()
            hashes[relative] = hashlib.sha256(data).hexdigest()
            saved = inputs / relative
            saved.parent.mkdir(parents=True, exist_ok=True)
            saved.write_bytes(data)
        (build / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2) + "\n")
        frozen_prod = inputs / "Peregrine"
        native = inputs / "tools/launch/tests/native"
        # Feed the actual UIKit fixture's geometry to the real producer/Gate;
        # do not make a separate host copy of the current preview dimensions.
        device_source = (inputs / device_fixture.relative_to(ROOT)).read_text()
        preview_rect = re.findall(r"UIImageView\s*\*image=\[\[UIImageView alloc\] initWithFrame:(CGRectMake\([^)]*\))\]", device_source)
        close_rect = re.findall(r"close\.frame=(CGRectMake\([^)]*\))", device_source)
        self.assertEqual(len(preview_rect), 1, "fixture preview geometry is ambiguous")
        self.assertEqual(len(close_rect), 1, "fixture close geometry is ambiguous")
        geometry = {"preview": preview_rect[0], "close": close_rect[0],
                    "source": str(device_fixture.relative_to(ROOT)),
                    "source_sha256": hashes[str(device_fixture.relative_to(ROOT))]}
        (build / "device-geometry.json").write_text(json.dumps(geometry, indent=2) + "\n")
        # These two PUBLIC enum values are absent in the older shared host
        # boundary. Extend only this new fixture; never patch production enums.
        boundary = build / "boundary/XCTest/XCTest.h"
        boundary.parent.mkdir(parents=True)
        boundary.write_text((native / "XCTest/XCTest.h").read_text().replace(
            "XCUIElementTypeColorWell\n", "XCUIElementTypeColorWell, XCUIElementTypeTabBar, XCUIElementTypeToolbar\n"))
        prefix = build / "prefix.h"
        prefix.write_text('#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n@class UIImage;\n@interface NSValue (PGHostCGPoint)\n+ (NSValue *)valueWithCGPoint:(CGPoint)p;\n- (CGPoint)CGPointValue;\n@end\n')
        command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules", "-DPG_HOST_REAL_SNAPSHOT_TREE=1",
                   f"-DPG_DEVICE_PREVIEW_RECT={preview_rect[0]}", f"-DPG_DEVICE_CLOSE_RECT={close_rect[0]}",
                   f"-fmodules-cache-path={build / 'modules'}", "-include", str(prefix), "-I", str(boundary.parent.parent),
                   "-I", str(native), "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision", "-framework", "CoreML"]
        for include in sorted({p.parent for p in frozen_prod.glob("peregrine-*/**/*.h")} | {frozen_prod / "peregrine-behavior"}):
            command.extend(["-I", str(include)])
        command.extend(str(frozen_prod / s) for s in sources)
        command.extend([str(native / "body_text_provenance_scenarios.m"), str(native / "device_boundary.m"), "-o", str(build / "scenarios")])
        (build / "compile-command.json").write_text(json.dumps(command, indent=2) + "\n")
        compiled = subprocess.run(command, capture_output=True, text=True, timeout=180)
        (build / "compile.stdout").write_text(compiled.stdout)
        (build / "compile.stderr").write_text(compiled.stderr)
        (build / "compile-exit-code.txt").write_text(str(compiled.returncode) + "\n")
        print(f"\nBody text producer/codec evidence: {build}")
        self.assertEqual(compiled.returncode, 0, compiled.stderr[-10000:])
        result = subprocess.run([str(build / "scenarios")], capture_output=True, text=True, timeout=30)
        (build / "native.stdout").write_text(result.stdout)
        (build / "native.stderr").write_text(result.stderr)
        (build / "native-exit-code.txt").write_text(str(result.returncode) + "\n")
        report = json.loads(result.stdout)
        (build / "scenarios.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        failed = [r for r in report["scenarios"] if not r["passed"]]
        self.assertEqual(len(report["scenarios"]), 52)
        self.assertEqual(len({r["name"] for r in report["scenarios"]}), len(report["scenarios"]))
        self.assertFalse(failed, json.dumps(failed, ensure_ascii=False, indent=2))
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
