"""Local-only visual close contract. Private image path comes from the environment."""
import hashlib
import json
import os
import pathlib
import platform
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"
COMPONENT = PRODUCTION / "peregrine-runner/screen/PGAdVisualClose"


@unittest.skipUnless(platform.system() == "Darwin", "Apple Vision requires macOS")
class AdVisualCloseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        report = os.environ.get("PEREGRINE_AD_VISUAL_REPORT_DIR")
        cls.report = pathlib.Path(report).resolve() if report else None
        if cls.report:
            cls.report.mkdir(parents=True, exist_ok=False)
        availability = {"status": "available" if COMPONENT.with_suffix(".m").exists() else "feature_absent",
                        "semantic_red": False, "reason": "A missing feature is not a semantic failure baseline."}
        if cls.report:
            (cls.report / "availability.json").write_text(json.dumps(availability, indent=2))
        if not all(COMPONENT.with_suffix(suffix).exists() for suffix in (".h", ".m")):
            raise AssertionError("feature_absent: PGAdVisualClose is not implemented; this is not semantic red")
        cls.build_dir = tempfile.TemporaryDirectory(prefix="peregrine-ad-visual-")
        cls.addClassCleanup(cls.build_dir.cleanup)
        cls.build = pathlib.Path(cls.build_dir.name)
        screen = PRODUCTION / "peregrine-behavior/screen"
        session = PRODUCTION / "peregrine-behavior/session"
        native = pathlib.Path(__file__).parent / "native/ad_visual_close_scenarios.m"
        sources = [COMPONENT.with_suffix(".m"), native,
                   session / "PGLexicon.m",
                   *(screen / name for name in ("PGElementTree.m", "PGElementGeometry.m", "PGHitTestEvidence.m",
                                                 "PGVisibilityEvidence.m", "PGTreeIntegrity.m"))]
        if (screen / "PGNodeOwnership.m").exists():
            sources.append(screen / "PGNodeOwnership.m")
        cls.inputs = [*sources, *(p.with_suffix(".h") for p in sources if p != native),
                      PRODUCTION / "peregrine-behavior/operate/PGOperate.h", pathlib.Path(__file__).resolve()]
        cls.hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in cls.inputs}
        command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                   "-mmacosx-version-min=10.15", "-Werror=unguarded-availability-new",
                   f"-fmodules-cache-path={cls.build / 'modules'}", "-include", "CoreGraphics/CoreGraphics.h",
                   "-I", str(screen), "-I", str(session), "-I", str(COMPONENT.parent),
                   "-I", str(PRODUCTION / "peregrine-behavior/operate"),
                   "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision", "-framework", "ImageIO",
                   *(str(p) for p in sources), "-o", str(cls.build / "scenarios")]
        if cls.report:
            for source in cls.inputs:
                saved = cls.report / "inputs" / source.relative_to(ROOT)
                saved.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, saved)
            (cls.report / "compile-command.json").write_text(json.dumps(command, indent=2))
            (cls.report / "hash-manifest.json").write_text(json.dumps(cls.hashes, indent=2))
            image = os.environ.get("PEREGRINE_AD_VISUAL_IMAGE")
            if image:
                path = pathlib.Path(image).resolve()
                (cls.report / "image-manifest.json").write_text(json.dumps({
                    "local_path": str(path), "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                    "copied": False,
                }, indent=2))
        compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
        if cls.report:
            (cls.report / "compile.stdout.log").write_text(compiled.stdout)
            (cls.report / "compile.stderr.log").write_text(compiled.stderr)
        if compiled.returncode:
            raise AssertionError(compiled.stderr[-12000:])

    def _run(self, mode):
        result = subprocess.run([str(self.build / "scenarios"), mode], capture_output=True, text=True, timeout=60)
        if self.report:
            (self.report / f"{mode}.stdout.json").write_text(result.stdout)
            (self.report / f"{mode}.stderr.log").write_text(result.stderr)
        self.assertTrue(result.stdout.strip(), result.stderr)
        rows = json.loads(result.stdout)
        changed = [str(p.relative_to(ROOT)) for p in self.inputs
                   if hashlib.sha256(p.read_bytes()).hexdigest() != self.hashes[str(p.relative_to(ROOT))]]
        if self.report:
            (self.report / f"{mode}.execution.json").write_text(json.dumps({
                "exit_code": result.returncode, "passed": sum(r["passed"] for r in rows), "total": len(rows),
                "changed_inputs_during_run": changed,
            }, indent=2))
        self.assertEqual(changed, [])
        for row in rows:
            with self.subTest(scenario=row["name"]):
                self.assertTrue(row["passed"], row.get("reason", ""))
        self.assertEqual(result.returncode, 0, result.stderr)
        print(f"Visual ad close {mode}: {sum(r['passed'] for r in rows)}/{len(rows)} passed", flush=True)

    def test_parser_contract(self):
        self._run("parser")

    @unittest.skipUnless(os.environ.get("PEREGRINE_AD_VISUAL_IMAGE"), "private local screenshot path not configured")
    def test_actual_local_vision(self):
        self._run("image")

    def test_ios12_availability_guards(self):
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        command = ["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios12.0", "-isysroot", sdk,
                   "-fobjc-arc", "-fmodules", "-fsyntax-only", "-Werror=unguarded-availability-new",
                   f"-fmodules-cache-path={self.build / 'ios-modules'}", "-include", "CoreGraphics/CoreGraphics.h",
                   "-I", str(PRODUCTION / "peregrine-behavior/screen"),
                   "-I", str(PRODUCTION / "peregrine-behavior/session"),
                   "-I", str(COMPONENT.parent),
                   str(COMPONENT.with_suffix(".m"))]
        result = subprocess.run(command, capture_output=True, text=True, timeout=60)
        if self.report:
            (self.report / "ios12-command.json").write_text(json.dumps(command, indent=2))
            (self.report / "ios12.stderr.log").write_text(result.stderr)
            (self.report / "ios12-exit-code.txt").write_text(str(result.returncode))
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
