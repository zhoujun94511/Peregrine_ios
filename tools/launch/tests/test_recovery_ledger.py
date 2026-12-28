"""Bounded, deterministic host tests of the real recovery ledger and aggregator.

Run with ``python3 -m unittest discover -s tools/launch/tests -p test_recovery_ledger.py``.
No device runtime, production substitute, or network service is involved.
"""
import hashlib
import json
import os
import pathlib
import platform
import shlex
import subprocess
import tempfile
import time
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[3]
RECORD = ROOT / "Peregrine/peregrine-runner/record"
NATIVE = pathlib.Path(__file__).parent / "native/recovery_ledger_scenarios.m"
DEFAULT_REPLAY = pathlib.Path(__file__).parent / "fixtures/recovery-run-20261101-003653.json"
PRODUCTION = tuple(RECORD / name for name in (
    "PGRecoveryLedger.h", "PGRecoveryLedger.m", "PGAnomalyTrail.h", "PGAnomalyTrail.m"))


def source_hashes():
    return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in (*PRODUCTION, NATIVE)}


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS Foundation and Apple clang")
class RecoveryLedgerTests(unittest.TestCase):
    def test_real_production_recovery_scenarios(self):
        archive = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        report = pathlib.Path(archive or tempfile.mkdtemp(prefix="peregrine-whitebox-")) / "recovery-ledger"
        report.mkdir(parents=True, exist_ok=True)
        manifest = {"production_sources": source_hashes(), "scope": "macOS Foundation only",
                    "device_started": False, "scenarios": 0, "passed": 0, "failed": 0}
        started = time.monotonic()
        scenarios = []
        # Archive in finally: neither compiler errors nor failed assertions may
        # silently discard evidence. Preserve full native output before parsing.
        (report / "scenarios.json").write_text("[]\n", encoding="utf-8")
        (report / "native.log").write_text("", encoding="utf-8")
        try:
            with tempfile.TemporaryDirectory(prefix="peregrine-recovery-ledger-") as temporary:
                build = pathlib.Path(temporary)
                replay = pathlib.Path(os.environ.get("PEREGRINE_RECOVERY_REPLAY_FIXTURE", str(DEFAULT_REPLAY))).resolve()
                self.assertTrue(replay.is_file(), f"Missing ordered replay fixture: {replay}")
                manifest["replay_fixture"] = str(replay)
                manifest["replay_fixture_sha256"] = hashlib.sha256(replay.read_bytes()).hexdigest()
                manifest["replay_scope"] = "Ordered event bookkeeping only; original semantic trees/fresh observations absent; not full UI replay"
                command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                           f"-fmodules-cache-path={build / 'modules'}", "-framework", "Foundation",
                           "-I", str(RECORD), str(RECORD / "PGRecoveryLedger.m"),
                           str(RECORD / "PGAnomalyTrail.m"), str(NATIVE), "-o", str(build / "scenarios")]
                manifest["compile_command"] = command
                (report / "compile-command.txt").write_text(shlex.join(command) + "\n", encoding="utf-8")
                compile_start = time.monotonic()
                try:
                    compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
                except subprocess.TimeoutExpired as error:
                    (report / "compile.log").write_text(str(error), encoding="utf-8")
                    raise
                manifest["compile_seconds"] = time.monotonic() - compile_start
                manifest["compile_exit_code"] = compiled.returncode
                (report / "compile.log").write_text(compiled.stdout + compiled.stderr, encoding="utf-8")
                self.assertEqual(compiled.returncode, 0, f"{report / 'compile.log'}\n{compiled.stderr[-12000:]}")
                native_start = time.monotonic()
                native_env = dict(os.environ, PEREGRINE_RECOVERY_REPLAY_FIXTURE=str(replay))
                result = subprocess.run([str(build / "scenarios")], env=native_env, capture_output=True, text=True, timeout=30)
                manifest["native_seconds"] = time.monotonic() - native_start
                manifest["native_exit_code"] = result.returncode
                (report / "native.log").write_text(result.stderr, encoding="utf-8")
                (report / "native.stdout").write_text(result.stdout, encoding="utf-8")
                scenarios = json.loads(result.stdout)
                (report / "scenarios.json").write_text(
                    json.dumps(scenarios, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                manifest.update(scenarios=len(scenarios), passed=sum(item["passed"] for item in scenarios),
                                failed=sum(not item["passed"] for item in scenarios))
                fixture_result = next(item for item in scenarios if item["name"] == "ordered_real_run_events_without_ui_trees")
                (report / "replay.json").write_text(
                    json.dumps(fixture_result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                self.assertGreaterEqual(len(scenarios), 40, "scenario runner lost required coverage")
                for scenario in scenarios:
                    with self.subTest(scenario=scenario["name"]):
                        failures = [check for check in scenario["checks"] if not check["passed"]]
                        self.assertTrue(scenario["passed"], json.dumps(failures, ensure_ascii=False))
                # A failing scenario already has its own subTest failure. Reserve
                # the exit-code assertion for crashes or an inconsistent runner.
                if all(item["passed"] for item in scenarios):
                    self.assertEqual(result.returncode, 0, f"Native runner failed: {report / 'native.log'}")
                else:
                    self.assertEqual(result.returncode, 1, "failed scenarios must make the native runner exit 1")
        finally:
            manifest["elapsed_seconds"] = time.monotonic() - started
            manifest["source_hashes_after"] = source_hashes()
            manifest["sources_changed_during_test"] = manifest["production_sources"] != manifest["source_hashes_after"]
            if "replay_fixture" in manifest:
                manifest["replay_fixture_unchanged"] = hashlib.sha256(
                    pathlib.Path(manifest["replay_fixture"]).read_bytes()).hexdigest() == manifest["replay_fixture_sha256"]
            (report / "manifest.json").write_text(
                json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            failures = [{"name": item["name"], "checks": [check for check in item["checks"] if not check["passed"]]}
                        for item in scenarios if not item["passed"]]
            (report / "failures.json").write_text(
                json.dumps(failures, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
            print(f"\nRecovery ledger: {manifest['passed']}/{manifest['scenarios']} scenarios passed; "
                  f"{manifest['elapsed_seconds']:.3f}s; evidence: {report}", flush=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
