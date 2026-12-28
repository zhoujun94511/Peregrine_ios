"""Host whitebox of actual PGStubHitTest.m and stub.m with fake UIKit boundaries.

Run independently: python3 -B -m unittest discover -s tools/launch/tests -p test_stub_hit_test.py -v
PEREGRINE_WHITEBOX_REPORT_DIR selects the evidence root; every run gets a new
subdirectory. No device, Simulator, AE, network, or third-party package is used.
PEREGRINE_STUB_SOURCE_ROOT can select the frozen production archive beneath ROOT.
This is NOT validation of real UIKit routing. See stub_native/README.md.
"""
import hashlib
import json
import os
from pathlib import Path
import platform
import shlex
import shutil
import subprocess
import tempfile
import time
import traceback
import unittest


ROOT = Path(__file__).resolve().parents[3]
NATIVE = Path(__file__).resolve().parent / "stub_native"
SOURCE_ROOT = Path(os.environ.get("PEREGRINE_STUB_SOURCE_ROOT", ROOT)).resolve()
STUB = SOURCE_ROOT / "Peregrine/peregrine-stub"
PRODUCTION = STUB / "screen"
TRANSPORT = STUB / "transport"
REFERENCES = (
    ROOT / "tools/launch/tests/fixtures/hit_test_fixture.m",
)
SCOPE = "macOS host; fake UIKit boundaries; actual PGStubHitTest.m; not real UIKit validation"
REQUIRED = {
    "single_visible_attached_self_hit", "descendant_hit", "deep_descendant_hit",
    "other_sibling_hit_is_false", "ancestor_hit_is_false", "detached_other_hit_is_false", "nil_hit_is_known_false",
    "window_itself_is_attached", "detached_target_unknown", "different_window_attachment_unknown",
    "no_windows_unknown", "multiple_visible_windows_unknown", "disabled_second_window_still_ambiguous",
    "duplicate_window_identity_deduplicated", "duplicates_do_not_hide_other_window",
    "hidden_second_window_ignored", "transparent_second_window_ignored", "hidden_only_window_unknown",
    "single_window_alpha_above_threshold", "single_window_alpha_rejected_0",
    "single_window_alpha_rejected_0.01", "single_window_alpha_rejected_-1", "selected_window_becomes_hidden",
    "selected_window_becomes_alpha", "selected_window_becomes_disabled",
    "limit_zero", "limit_one", "limit_128", "limit_above_128_clamped", "budget_shared_across_views",
    "helpers_have_independent_budgets", "hit_exception_consumes_budget", "conversion_exception_consumes_budget",
    "ancestry_exception_consumes_budget", "outside_bounds_consumes_budget",
    "nil_hit_consumes_budget", "other_hit_consumes_budget", "minimum_one_by_one_frame",
    "fractional_midpoint_preserved", "finite_midpoint_overflow_unknown",
    "invalid_frame_cgrect_null", "invalid_frame_cgrect_infinite",
    "bounds_min_edge_included", "bounds_just_inside_max_edge", "window_translation_conversion",
    "window_scaled_conversion", "conversion_can_move_point_outside", "nonzero_window_bounds_origin",
    "window_screen_space_differs_from_main", "detached_rejection_does_not_spend_budget",
    "off_main_initialization_unknown_on_main", "off_main_probe_unknown_without_spending_budget",
    "off_main_initialization_and_probe_unknown",
}
REQUIRED.update(f"invalid_frame_{name}" for name in (
    "zero_width", "zero_height", "negative_width", "negative_height", "subpixel_width", "subpixel_height"))
REQUIRED.update(f"nonfinite_{field}_{value}" for field in ("x", "y", "width", "height")
                for value in ("nan", "positive_infinity", "negative_infinity"))
REQUIRED.update(f"outside_bounds_{edge}" for edge in ("left", "top", "right_edge", "bottom_edge"))
REQUIRED.update({"diagnostics_" + name for name in (
    "empty_snapshot", "target_and_blocked", "nil_hit_blocked", "budget_128_129",
    "limit_clamped", "outside_window", "hit_exception", "conversion_exception", "ancestry_exception",
    "no_visible_window", "multiple_windows", "off_main", "context_unavailable", "guard_order",
    "detached", "window_unavailable", "invalid_geometry", "snapshot_immutable", "concurrent_snapshots",
    "tree_first_root_only", "tree_nested_known", "tree_empty", "tree_filtered_empty", "tree_zero_requests", "app_capabilities",
    "snapshot_no_uikit", "zero_budget", "guard_exception")})


def digest(data):
    return hashlib.sha256(data).hexdigest()


def counterfacts(scenario, location, snapshot):
    keys = ("requests", "attempts", "hit_test_calls", "target", "blocked", "unknown", "limit")
    counts = {key: snapshot.get(key) for key in keys}
    reasons = snapshot.get("unknown_reasons")
    valid = all(type(n) is int and n >= 0 for n in counts.values()) and isinstance(reasons, dict)
    valid = valid and all(type(n) is int and n >= 0 for n in reasons.values())
    facts = {key: False for key in ("requests_eq_outcomes", "reasons_eq_unknown", "attempts_le_requests",
                                    "calls_le_attempts", "known_le_calls", "attempts_le_limit_le_128")}
    if valid:
        known = counts["target"] + counts["blocked"]
        facts.update(requests_eq_outcomes=counts["requests"] == known + counts["unknown"],
                     reasons_eq_unknown=sum(reasons.values()) == counts["unknown"],
                     attempts_le_requests=counts["attempts"] <= counts["requests"],
                     calls_le_attempts=counts["hit_test_calls"] <= counts["attempts"],
                     known_le_calls=known <= counts["hit_test_calls"],
                     attempts_le_limit_le_128=counts["attempts"] <= counts["limit"] <= 128)
    return {"scenario": scenario, "location": location, "counts": counts, "unknown_reasons": reasons,
            "facts": facts, "passed": valid and all(facts.values())}


def inputs():
    # Include the whole small boundary inventory so additions/removals during
    # compilation cannot evade the before/after check. References are archived
    # separately in the manifest and are never compiled into this host binary.
    extra = [p for p in (
        TRANSPORT / "PGStubServer.h",
        STUB / "network" / "PGStubNetWatch.h",
        STUB / "network" / "PGStubNetWatch.m",
        PRODUCTION / "PGStubViewExtractor.h",
        PRODUCTION / "PGStubViewExtractor.m",
        PRODUCTION / "PGStubLeakTracker.h",
        PRODUCTION / "PGStubLeakTracker.m",
        PRODUCTION / "PGStubTreeBuilder.h",
        PRODUCTION / "PGStubTreeBuilder.m",
    ) if p.is_file()]
    return sorted({Path(__file__).resolve(), PRODUCTION / "PGStubHitTest.h",
                   PRODUCTION / "PGStubHitTest.m", STUB / "stub.m", STUB / "stub.h", STUB / "PGStubPerf.h", *extra, *REFERENCES,
                   *(p for p in NATIVE.rglob("*") if p.is_file())})


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS Foundation/CoreGraphics and Apple clang")
class StubHitTestHostTests(unittest.TestCase):
    def test_actual_production_helper(self):
        root = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        evidence_root = Path(root).expanduser().resolve() if root else Path(tempfile.mkdtemp(prefix="peregrine-whitebox-"))
        destination = evidence_root / "stub-hit-test"
        destination.mkdir(parents=True, exist_ok=True)
        report = Path(tempfile.mkdtemp(prefix="run-", dir=destination))
        print(f"\nStub hit-test evidence: {report}", flush=True)
        started = time.monotonic()
        manifest = {"scope": SCOPE, "cwd": str(ROOT), "host": platform.platform(),
                    "production_source_root": str(SOURCE_ROOT),
                    "stub_scope": "actual stub.m elementTree/appInfo; host UIKit and unused HTTP/perf boundaries",
                    "device_started": False, "simulator_started": False, "ae_used": False,
                    "references_only": [str(p.relative_to(ROOT)) for p in REFERENCES],
                    "commands": {}, "input_checkpoints": {}, "scenarios": 0, "passed": 0, "failed": 0}
        before = {}
        payload = None
        facts = []
        execution_error = None

        def save_json(name, value):
            (report / name).write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")

        def checkpoint(label):
            current = {}
            for path in sorted(set(inputs()) | {ROOT / name for name in before}):
                try:
                    current[str(path.relative_to(ROOT))] = digest(path.read_bytes())
                except FileNotFoundError:
                    current[str(path.relative_to(ROOT))] = "MISSING"
            manifest["input_checkpoints"][label] = current
            return current

        def run(command, label, timeout, env=None):
            # Preserve the exact argv and both byte streams even on timeout or
            # launch failure. No assertions happen until all evidence is saved.
            entry = {"argv": list(map(str, command)), "cwd": str(ROOT), "timeout_seconds": timeout}
            manifest["commands"][label] = entry
            save_json(f"{label}-command.json", entry)
            (report / f"{label}-command.txt").write_text(shlex.join(entry["argv"]) + "\n", encoding="utf-8")
            tick = time.monotonic()
            stdout, stderr = b"", b""
            try:
                result = subprocess.run(command, cwd=ROOT, capture_output=True, timeout=timeout, env=env)
                stdout, stderr = result.stdout, result.stderr
                entry["returncode"] = result.returncode
                return result
            except subprocess.TimeoutExpired as error:
                stdout, stderr = error.stdout or b"", error.stderr or b""
                entry["timed_out"] = True
                raise
            except OSError as error:
                entry["launch_error"] = str(error)
                raise
            finally:
                entry["elapsed_seconds"] = time.monotonic() - tick
                (report / f"{label}.stdout").write_bytes(stdout)
                (report / f"{label}.stderr").write_bytes(stderr)
                save_json(f"{label}-result.json", entry)

        save_json("scenarios.json", [])
        try:
            for path in inputs():
                data = path.read_bytes()
                relative = path.relative_to(ROOT)
                before[str(relative)] = digest(data)
                saved = report / "inputs" / relative
                saved.parent.mkdir(parents=True, exist_ok=True)
                saved.write_bytes(data)
            manifest["inputs_sha256"] = before
            manifest["input_set_sha256"] = digest(json.dumps(before, sort_keys=True, separators=(",", ":")).encode())
            save_json("inputs-sha256.json", before)
            with tempfile.TemporaryDirectory(prefix="peregrine-stub-hit-host-", dir="/private/tmp") as temporary:
                build = Path(temporary)
                modules = build / "modules"
                binary = build / "stub-hit-test"
                env = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(modules), MODULE_CACHE_DIR=str(modules))
                # xcrun --sdk chooses macOS explicitly; inherited device SDK
                # settings must not redirect a host-only build.
                env.pop("SDKROOT", None)
                env.pop("MACOSX_DEPLOYMENT_TARGET", None)
                manifest["build_environment"] = {"CLANG_MODULE_CACHE_PATH": str(modules),
                                                 "MODULE_CACHE_DIR": str(modules),
                                                 "SDKROOT": None, "MACOSX_DEPLOYMENT_TARGET": None}
                run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], "sdk", 30, env)
                run(["xcrun", "--sdk", "macosx", "clang", "--version"], "compiler", 30, env)
                extra_sources = [p for p in (
                    PRODUCTION / "PGStubViewExtractor.m",
                    PRODUCTION / "PGStubLeakTracker.m",
                    PRODUCTION / "PGStubTreeBuilder.m",
                    STUB / "network" / "PGStubNetWatch.m",
                ) if p.is_file()]
                command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fblocks", "-fmodules",
                           f"-fmodules-cache-path={modules}", "-Wall", "-Wextra", "-Werror", "-Wno-unused-parameter",
                           "-framework", "Foundation", "-framework", "CoreGraphics",
                           "-I", str(NATIVE), "-I", str(PRODUCTION), "-I", str(TRANSPORT), "-I", str(STUB / "network"), "-I", str(STUB),
                           str(PRODUCTION / "PGStubHitTest.m"), *(str(p) for p in extra_sources), str(NATIVE / "PGFakeUIKit.m"),
                           str(STUB / "stub.m"), str(NATIVE / "PGFakeServices.m"),
                           str(NATIVE / "diagnostics_scenarios.m"),
                           str(NATIVE / "hit_test_scenarios.m"), "-o", str(binary)]
                manifest["compiled_sources"] = [str(p.relative_to(ROOT)) for p in (
                    PRODUCTION / "PGStubHitTest.m", *extra_sources, STUB / "stub.m", NATIVE / "PGFakeUIKit.m",
                    NATIVE / "PGFakeServices.m", NATIVE / "diagnostics_scenarios.m", NATIVE / "hit_test_scenarios.m")]
                checkpoint("before_compile")
                compiled = run(command, "compile", 120, env)
                checkpoint("after_compile")
                if compiled.returncode == 0:
                    shutil.copy2(binary, report / "stub-hit-test")
                    manifest["binary_sha256"] = digest(binary.read_bytes())
                    result = run([str(binary)], "native", 30, env)
                    checkpoint("after_execution")
                    # Raw streams above survive malformed/incomplete JSON too.
                    payload = json.loads(result.stdout)
                    save_json("native-output.json", payload)
                    scenarios = payload["scenarios"]
                    save_json("scenarios.json", scenarios)
                    for row in scenarios:
                        samples = [(f"snapshots[{i}]", sample) for i, sample in enumerate(row.get("snapshots", []))]
                        tree = row.get("tree", [])
                        if tree and "source_diagnostics" in tree[0]:
                            samples.append(("tree[0].source_diagnostics", tree[0]["source_diagnostics"]))
                        facts.extend(counterfacts(row["name"], location, sample) for location, sample in samples)
                    manifest.update(scenarios=len(scenarios), passed=sum(s["passed"] is True for s in scenarios),
                                    failed=sum(s["passed"] is not True for s in scenarios))
        except Exception:
            execution_error = traceback.format_exc()
            (report / "execution-error.txt").write_text(execution_error, encoding="utf-8")
        finally:
            checkpoint("final")
            changed = {label: sorted(name for name in set(before) | set(hashes)
                                     if before.get(name) != hashes.get(name))
                       for label, hashes in manifest["input_checkpoints"].items()}
            manifest["changed_inputs"] = {label: names for label, names in changed.items() if names}
            manifest["inputs_unchanged"] = bool(before) and not manifest["changed_inputs"]
            manifest["execution_error"] = execution_error
            manifest["elapsed_seconds"] = time.monotonic() - started
            rows = payload.get("scenarios", []) if isinstance(payload, dict) else []
            failures = [s for s in rows if isinstance(s, dict) and s.get("passed") is not True] if isinstance(rows, list) else []
            save_json("failures.json", failures)
            save_json("counterfacts.json", facts)
            manifest["counterfacts"] = {"samples": len(facts), "passed": sum(row["passed"] for row in facts),
                                       "failed": sum(not row["passed"] for row in facts)}
            save_json("input-checkpoints.json", manifest["input_checkpoints"])
            manifest["outputs_sha256"] = {str(p.relative_to(report)): digest(p.read_bytes())
                                          for p in sorted(report.rglob("*"))
                                          if p.is_file() and "inputs" not in p.relative_to(report).parts}
            save_json("manifest.json", manifest)
            print(f"Stub hit-test: {manifest['passed']}/{manifest['scenarios']} passed; "
                  f"inputs unchanged={manifest['inputs_unchanged']}; evidence: {report}", flush=True)

        # Archive first, assert second: red production results remain reviewable.
        self.assertTrue(manifest["inputs_unchanged"], f"Inputs changed: {manifest['changed_inputs']}; {report}")
        self.assertIsNone(execution_error, f"{execution_error}\nEvidence: {report}")
        self.assertEqual(manifest["commands"]["compile"].get("returncode"), 0, f"Compiler failed; {report / 'compile.stderr'}")
        self.assertIsInstance(payload, dict, f"Missing native JSON: {report}")
        self.assertEqual(payload["scope"], SCOPE)
        self.assertTrue(all(row["passed"] for row in facts), f"Invalid counterfacts: {report / 'counterfacts.json'}")
        scenarios = payload["scenarios"]
        names = [s["name"] for s in scenarios]
        self.assertEqual(len(names), len(set(names)), "Scenario names must be unique")
        self.assertGreaterEqual(len(scenarios), 75, "Required coverage was lost")
        self.assertFalse(REQUIRED - set(names), f"Missing scenarios: {sorted(REQUIRED - set(names))}")
        self.assertEqual(payload["scenario_count"], manifest["scenarios"])
        self.assertEqual(payload["passed_count"], manifest["passed"])
        self.assertEqual(payload["failed_count"], manifest["failed"])
        for scenario in scenarios:
            with self.subTest(scenario=scenario["name"]):
                self.assertTrue(scenario["checks"], "Scenario has no assertions")
                self.assertTrue(scenario["passed"], json.dumps(
                    [c for c in scenario["checks"] if c["passed"] is not True], ensure_ascii=False))
                self.assertTrue(all(c["passed"] is True for c in scenario["checks"]), scenario)
        self.assertEqual(manifest["commands"]["native"].get("returncode"), 1 if manifest["failed"] else 0,
                         f"Native process exit inconsistent with scenarios; {report}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
