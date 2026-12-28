"""Real snapshot converter -> production picker/outside/policy, macOS only.

No network, device, simulator, production-source edits, or recorded captures.
Every attempt archives complete build/run streams AND its input sources before
asserting, including a failed compile or malformed/crashed native run.
"""
from datetime import datetime, timezone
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
# Optional immutable production archive permits corrected fixtures to reproduce
# the old chain while another worker updates runtime in the shared checkout.
PRODUCTION_ROOT = Path(os.environ.get("PEREGRINE_SNAPSHOT_PIPELINE_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
ARCHIVE = Path(os.environ.get("PEREGRINE_SNAPSHOT_PIPELINE_REPORT_DIR",
    ROOT / "tools/launch/.local/navigation-transition-20261101/whitebox-after"))
SOURCE_CATALOG = PRODUCTION_ROOT.parent / "tools/launch/tests/test_native_exploration.py"
PREFIX = (
    "#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
    "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
    "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
    "- (CGPoint)CGPointValue;\n@end\n"
)


def production_sources():
    spec = importlib.util.spec_from_file_location(
        "snapshot_pipeline_native_sources", SOURCE_CATALOG
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    # Do not link exploration_scenarios.m's main or its PGStepScreen replacement.
    extra = ("peregrine-runner/gate/PGTransitionGate.m",) if (PRODUCTION_ROOT / "peregrine-runner/gate/PGTransitionGate.h").exists() else ()
    return [PRODUCTION_ROOT / source for source in dict.fromkeys((*module.SOURCES, *extra,
        "peregrine-runner/screen/PGSnapshotTree.m",
        "peregrine-behavior/session/PGEnvironment.m"))]


@unittest.skipUnless(platform.system() == "Darwin", "snapshot host harness requires macOS and Xcode")
class SnapshotPipelineTests(unittest.TestCase):
    def test_real_public_snapshot_pipeline(self):
        # Unique directories preserve the FIRST production failure across reruns.
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        archive = ARCHIVE / f"run-{stamp}-{uuid.uuid4().hex[:8]}"
        archive.mkdir(parents=True)
        artifacts = {"prefix.h": PREFIX}
        manifest = {
            "fixture_provenance": "host constructed public XCUI snapshot trees; no historical device captures",
            "archive": str(archive),
            "production_source_root": str(PRODUCTION_ROOT),
            "scope": "real PGSnapshotTree and PGElementExclusion, Outside/Overlay/Image/Transition gates, PGExecutionPolicy, PGOperate remote parser, PGCaseSchedule, PGObservationTrace snapshot codec, ownership consumer selector/Readiness/final binding/Player; host property carrier and explicit gate/policy handoffs",
            "navigation_fixture_provenance": "public trees reconstructed from normalized 278/302 shapes; NavigationBar ancestry is constructed, not historical raw capture",
            "baseline_only": bool(os.environ.get("PEREGRINE_NAVIGATION_BASELINE_ONLY", "").lower() in ("1", "yes", "true")),
            "limits": ["Public snapshot has no visible read; hidden upstream filtering is not verified.",
                       "Production PGStepScreen capture/cache, runner integration/timers, full runtime replay, device execution and completed return are not exercised.",
                       "Noninteractive text-only body without scroll and pages with only top-band controls may be conservatively held."],
        }

        def run(command, label, timeout):
            manifest[label] = {"command": list(map(str, command))}
            try:
                env = dict(os.environ)
                env["PEREGRINE_OWNERSHIP_PLAYER_LOG_DIR"] = str(archive / "player")
                result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, env=env)
                artifacts[f"{label}.stdout"] = result.stdout
                artifacts[f"{label}.stderr"] = result.stderr
                manifest[label]["returncode"] = result.returncode
                return result
            except subprocess.TimeoutExpired as exc:
                for stream in ("stdout", "stderr"):
                    value = getattr(exc, stream) or ""
                    artifacts[f"{label}.{stream}"] = value.decode(errors="replace") if isinstance(value, bytes) else value
                manifest[label]["timeout_seconds"] = timeout
                raise

        def source_relative(path):
            if path.is_relative_to(PRODUCTION_ROOT.parent):
                return path.relative_to(PRODUCTION_ROOT.parent)
            return path.relative_to(ROOT)

        source_paths = []
        try:
            sources = production_sources()
            own_source = NATIVE / "snapshot_pipeline_scenarios.m"
            boundary = NATIVE / "device_boundary.m"
            source_paths = sorted(set([
                *sources, own_source, boundary, Path(__file__), SOURCE_CATALOG,
                *sorted(PRODUCTION_ROOT.glob("peregrine-*/**/*.h")),
                *sorted(NATIVE.glob("**/*.h")),
            ]))
            manifest["sourcehash"] = {}
            for path in source_paths:
                data = path.read_bytes()
                relative = source_relative(path)
                manifest["sourcehash"][str(relative)] = hashlib.sha256(data).hexdigest()
                saved = archive / "sources" / relative
                saved.parent.mkdir(parents=True, exist_ok=True)
                saved.write_bytes(data)
            artifacts["sourcehash.json"] = json.dumps(manifest["sourcehash"], indent=2)
            with tempfile.TemporaryDirectory(prefix="peregrine-snapshot-pipeline-") as directory:
                build = Path(directory)
                prefix = build / "prefix.h"
                prefix.write_text(PREFIX, encoding="utf-8")
                binary = build / "snapshot-pipeline"
                command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                           "-DPG_HOST_REAL_SNAPSHOT_TREE=1", f"-fmodules-cache-path={build / 'modules'}",
                           "-include", str(prefix), "-I", str(NATIVE),
                           "-framework", "Foundation", "-framework", "CoreGraphics"]
                includes = sorted({path.parent for path in PRODUCTION_ROOT.glob("peregrine-*/*/*.h")})
                for include in [*includes, PRODUCTION_ROOT / "peregrine-behavior"]:
                    command.extend(["-I", str(include)])
                command.extend(map(str, sources))
                command.extend([str(own_source), str(boundary), "-o", str(binary)])
                compiled = run(command, "compile", 180)
                self.assertEqual(compiled.returncode, 0, compiled.stderr[-18000:])
                manifest["binary_sha256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
                result = run([str(binary)], "native", 30)
                report = json.loads(result.stdout)
                artifacts["scenarios.json"] = json.dumps(report, ensure_ascii=False, indent=2)
                scenarios = report["scenarios"]
                failed = [row for row in scenarios if not row["passed"]]
                manifest["scenario_count"] = len(scenarios)
                manifest["failed_scenarios"] = [row["name"] for row in failed]
                print(f"\nSnapshot pipeline: {len(scenarios) - len(failed)}/{len(scenarios)} passed")
                self.assertEqual(len(scenarios), 2 if report["baseline_only"] else 263, "expected complete bounded scenario set")
                self.assertEqual(report.get("affordance_scenarios", 0), 0 if report["baseline_only"] else 9)
                self.assertEqual(report["converter_scenarios"], 0 if report["baseline_only"] else 24)
                self.assertEqual(report["independent_gate_source_probes"], 0 if report["baseline_only"] else 16)
                self.assertEqual(report["navigation_scenarios"], 2 if report["baseline_only"] else 89)
                self.assertEqual(report.get("enabled_scenarios", 0), 0 if report["baseline_only"] else 44)
                self.assertEqual(report.get("ownership_scenarios", 0), 0 if report["baseline_only"] else 20)
                self.assertEqual(report.get("ownership_consumer_scenarios", 0), 0 if report["baseline_only"] else 44)
                self.assertEqual(len({row["name"] for row in scenarios}), len(scenarios), "duplicate scenario names")
                for row in scenarios:
                    with self.subTest(scenario=row["name"]):
                        self.assertTrue(row["passed"], row.get("reason", "missing native result"))
                self.assertEqual(result.returncode, 0, json.dumps(failed, ensure_ascii=False, indent=2))
                self.assertTrue(report["passed"])
        except BaseException as exc:
            manifest["runner_exception"] = {"type": type(exc).__name__, "reason": str(exc)}
            raise
        finally:
            # Detect other workers changing inputs during this compile/run. Hash
            # and archive inputs as read, rather than claiming HEAD identifies a
            # dirty workspace. Do not overwrite the original source bytes.
            manifest["sourcehash_after"] = {
                str(source_relative(path)): hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else "MISSING"
                for path in source_paths
            }
            manifest["changed_inputs_during_run"] = [
                key for key, value in manifest["sourcehash_after"].items()
                if manifest.get("sourcehash", {}).get(key) != value
            ]
            if "scenarios.json" not in artifacts:
                artifacts["scenarios.json"] = json.dumps({"passed": False, "scenarios": [], "reason": "native run did not produce valid scenarios"}, indent=2)
            for name, content in artifacts.items():
                (archive / name).write_text(content, encoding="utf-8")
            (archive / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
            print(f"Snapshot pipeline archive (including failures): {archive}")
        self.assertFalse(manifest["changed_inputs_during_run"], "build inputs changed concurrently; archive is not a stable production baseline")


if __name__ == "__main__":
    unittest.main(verbosity=2)
