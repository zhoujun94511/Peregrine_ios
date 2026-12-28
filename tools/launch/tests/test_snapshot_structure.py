"""Bounded pre-prune public structure through the real converter and codec.

The UI source is host constructed. This does not assert that a raw container
intercepts touches, or that a historical custom modal had a native Sheet role.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[3]
NATIVE = Path(__file__).parent / "native"
PRODUCTION_ROOT = Path(os.environ.get("PEREGRINE_NATIVE_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
ARCHIVE = Path(os.environ.get("PEREGRINE_STRUCTURE_REPORT_DIR", ROOT / "tools/launch/.local/snapshot-structure-20261104/whitebox"))


@unittest.skipUnless(platform.system() == "Darwin", "native public structure requires macOS and Xcode")
class SnapshotStructureTests(unittest.TestCase):
    def test_public_structure_capture_and_strict_codec(self):
        archive = ARCHIVE / ("run-" + uuid.uuid4().hex)
        archive.mkdir(parents=True)
        catalog = ROOT / "tools/launch/tests/test_native_exploration.py"
        spec = importlib.util.spec_from_file_location("structure_production_sources", catalog)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        sources = [PRODUCTION_ROOT / source for source in dict.fromkeys((*module.SOURCES,
            "peregrine-runner/screen/PGSnapshotTree.m", "peregrine-behavior/session/PGEnvironment.m"))]
        # Both old and current implementations compile against the exact same
        # fixture contract; absence of capture/codec must fail semantically.
        new_value = PRODUCTION_ROOT / "peregrine-behavior/screen/PGSnapshotStructure.m"
        if new_value.exists() and new_value not in sources:
            sources.append(new_value)
        own = NATIVE / "snapshot_structure_scenarios.m"
        boundary = NATIVE / "device_boundary.m"
        inputs = sorted(set([*sources, own, boundary, catalog, Path(__file__),
            *PRODUCTION_ROOT.glob("peregrine-*/**/*.h"), *NATIVE.glob("**/*.h"),
            NATIVE / "snapshot_pipeline_scenarios.m"]))
        manifest = {"production_source_root": str(PRODUCTION_ROOT), "sourcehash": {},
                    "runtime": "macOS production converter/codec; host public trees; no physical gesture"}
        for path in inputs:
            relative = path.relative_to(PRODUCTION_ROOT) if path.is_relative_to(PRODUCTION_ROOT) else path.relative_to(ROOT)
            saved = archive / "inputs" / relative
            saved.parent.mkdir(parents=True, exist_ok=True)
            saved.write_bytes(path.read_bytes())
            manifest["sourcehash"][str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
        try:
            with tempfile.TemporaryDirectory(prefix="peregrine-structure-") as directory:
                build = Path(directory)
                prefix = build / "prefix.h"
                prefix.write_text("#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
                                  "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
                                  "+ (NSValue *)valueWithCGPoint:(CGPoint)p;\n- (CGPoint)CGPointValue;\n@end\n")
                binary = build / "structure"
                command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                           "-DPG_HOST_REAL_SNAPSHOT_TREE=1", f"-fmodules-cache-path={build / 'modules'}",
                           "-include", str(prefix), "-I", str(NATIVE), "-framework", "Foundation", "-framework", "CoreGraphics"]
                for include in sorted({p.parent for p in PRODUCTION_ROOT.glob("peregrine-*/*/*.h")}):
                    command.extend(["-I", str(include)])
                command.extend(["-I", str(PRODUCTION_ROOT / "peregrine-behavior")])
                command.extend(map(str, [*sources, own, boundary]))
                command.extend(["-o", str(binary)])
                (archive / "compile-command.json").write_text(json.dumps(command, indent=2))
                compiled = subprocess.run(command, capture_output=True, text=True, timeout=180)
                (archive / "compile.stdout").write_text(compiled.stdout)
                (archive / "compile.stderr").write_text(compiled.stderr)
                manifest["compile_exit_code"] = compiled.returncode
                self.assertEqual(compiled.returncode, 0, compiled.stderr[-10000:])
                result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
                (archive / "native.stdout.json").write_text(result.stdout)
                (archive / "native.stderr").write_text(result.stderr)
                manifest["native_exit_code"] = result.returncode
                report = json.loads(result.stdout)
                scenarios = report["scenarios"]
                manifest["scenario_count"] = len(scenarios)
                manifest["failed_scenarios"] = [r["name"] for r in scenarios if not r["passed"]]
                self.assertEqual(len(scenarios), 38)
                self.assertEqual(len({r["name"] for r in scenarios}), len(scenarios))
                for row in scenarios:
                    with self.subTest(scenario=row["name"]):
                        self.assertTrue(row["passed"], row.get("reason"))
                self.assertEqual(result.returncode, 0, result.stderr[-2000:])
        finally:
            manifest["changed_inputs_during_run"] = [p for p, value in manifest["sourcehash"].items()
                if hashlib.sha256(Path(p).read_bytes()).hexdigest() != value]
            (archive / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
            print("Snapshot structure archive:", archive)
        self.assertEqual(manifest["changed_inputs_during_run"], [])


if __name__ == "__main__":
    unittest.main()
