"""Offline macOS production Gate/Ledger replay; no device or network access.

The native fixtures are host-constructed normalized inputs, not historical
accessibility captures. The executable intentionally excludes exploration's main.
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

ROOT = Path(__file__).resolve().parents[3]
NATIVE = Path(__file__).parent / "native"
PRODUCTION_ROOT = Path(os.environ.get("PEREGRINE_NATIVE_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()


def production_sources():
    spec = importlib.util.spec_from_file_location(
        "observation_trace_native_sources", Path(__file__).with_name("test_native_exploration.py")
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    sources = [PRODUCTION_ROOT / source for source in module.SOURCES]
    integrity = PRODUCTION_ROOT / "peregrine-behavior/screen/PGTreeIntegrity.m"
    if integrity.exists() and integrity not in sources:
        sources.append(integrity)
    return sources


@unittest.skipUnless(platform.system() == "Darwin", "native replay requires macOS and Xcode")
class ObservationTraceTests(unittest.TestCase):
    def test_native_whitebox_and_offline_replay(self):
        archive_root = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        # Archive before asserting, and in finally on compiler errors, timeouts,
        # invalid JSON, assertion failures, or crashes. Preserve complete streams.
        archive = Path(archive_root) / "observation-trace" if archive_root else None
        artifacts = {}
        manifest = {"fixture_provenance": "host constructed normalized trees and events; no historical device observations"}

        def run(command, label, timeout, environment=None):
            try:
                result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, env=environment)
                artifacts[f"{label}.stdout"] = result.stdout
                artifacts[f"{label}.stderr"] = result.stderr
                manifest[label] = {"command": list(map(str, command)), "returncode": result.returncode}
                return result
            except subprocess.TimeoutExpired as exc:
                artifacts[f"{label}.stdout"] = (exc.stdout or b"").decode(errors="replace") if isinstance(exc.stdout, bytes) else exc.stdout or ""
                artifacts[f"{label}.stderr"] = (exc.stderr or b"").decode(errors="replace") if isinstance(exc.stderr, bytes) else exc.stderr or ""
                manifest[label] = {"command": list(map(str, command)), "timeout": timeout}
                raise

        try:
            sources = production_sources()
            own_source = NATIVE / "observation_trace_scenarios.m"
            boundary = NATIVE / "device_boundary.m"
            source_paths = [*sources, own_source, boundary, Path(__file__), Path(__file__).with_name("test_native_exploration.py")]
            source_paths += sorted(PRODUCTION_ROOT.glob("peregrine-*/*/*.h"))
            source_paths += sorted((NATIVE / "XCTest").glob("*.h"))
            source_paths += [NATIVE / "visibility_trace_scenarios.h", NATIVE / "tree_integrity_trace_scenarios.h", NATIVE / "structure_reference_scenarios.h"]
            source_paths += [NATIVE.parent / "fixtures/source-integrity-quarantine.json"]
            source_paths += [NATIVE.parent.parent / "observation_trace.py"]
            source_paths += [NATIVE / "trace_storage_faults.c"]
            manifest["sourcehash"] = {
                str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else "MISSING"
                for path in source_paths
            }
            artifacts["sourcehash.json"] = json.dumps(manifest["sourcehash"], indent=2)
            with tempfile.TemporaryDirectory(prefix="peregrine-observation-trace-") as directory:
                build = Path(directory)
                binary = Path(os.environ["PEREGRINE_REPLAY_BINARY"]).expanduser().absolute() if os.environ.get("PEREGRINE_REPLAY_BINARY") else build / "observation-trace"
                binary.parent.mkdir(parents=True, exist_ok=True)
                prefix = build / "prefix.h"
                prefix.write_text(
                    "#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n"
                    "@class UIImage;\n@interface NSValue (PGHostCGPoint)\n"
                    "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
                    "- (CGPoint)CGPointValue;\n@end\n", encoding="utf-8")
                command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                           f"-fmodules-cache-path={build / 'modules'}", "-include", str(prefix),
                           "-I", str(NATIVE), "-framework", "Foundation", "-framework", "CoreGraphics"]
                includes = sorted({path.parent for path in PRODUCTION_ROOT.glob("peregrine-*/*/*.h")})
                for include in [*includes, PRODUCTION_ROOT / "peregrine-behavior"]:
                    command.extend(["-I", str(include)])
                command.extend(map(str, sources))
                command.extend([str(own_source), str(boundary), "-o", str(binary)])
                compiled = run(command, "compile", 180)
                self.assertEqual(compiled.returncode, 0, compiled.stderr[-18000:])
                manifest["binary"] = str(binary)
                mode = os.environ.get("PEREGRINE_TRACE_CODEC_MODE")
                result = run([str(binary), mode] if mode else [str(binary)], "whitebox", 120)
                report = json.loads(result.stdout)
                artifacts["scenarios.json"] = json.dumps(report, ensure_ascii=False, indent=2)
                scenarios = report["scenarios"]
                if not os.environ.get("PEREGRINE_TRACE_CODEC_MODE"):
                    transport_spec = importlib.util.spec_from_file_location("native_structure_transport", NATIVE.parent.parent / "observation_trace.py")
                    transport_module = importlib.util.module_from_spec(transport_spec)
                    transport_spec.loader.exec_module(transport_module)
                    decoder = transport_module.Decoder()
                    wire = report["structure_transport_wire"]
                    self.assertTrue(wire, "native structural writer fixture missing")
                    self.assertEqual([decoder.decode(row) for row in wire], report["structure_transport_logical"])
                    boundary_result = run([str(binary), "--structure-boundary-fixture"], "structure-boundaries", 30)
                    self.assertEqual(boundary_result.returncode, 0, boundary_result.stdout[-2000:])
                    boundaries = json.loads(boundary_result.stdout)
                    self.assertTrue(boundaries["passed"])
                    self.assertEqual(len(boundaries["cases"]), 24)
                    decoder = transport_module.Decoder()
                    whole_boundary = boundaries["whole_boundary"]
                    self.assertEqual([decoder.decode(row) for row in whole_boundary["wire"]], whole_boundary["logical"])
                    # Native uses escaped slashes (>1KiB), Python does not.
                    # Source qualification must remain identical after restore.
                    self.assertLess(len(transport_module.encoded(whole_boundary["logical"][2]["payload"]["snapshot"])), 1024)
                    for case in boundaries["cases"]:
                        decoder = transport_module.Decoder()
                        self.assertEqual([decoder.decode(row) for row in case["wire"]], case["logical"], case["name"])
                        raw = case["wire"][1]["payload"]["frame"]["snapshotStructure"]
                        cost = transport_module.structure_cost(raw)
                        self.assertEqual(cost, case["logical_cost"] if case["expected_eligible"] or
                                         case["logical_cost"] < transport_module.REUSE_MINIMUM else None, case["name"])
                    manifest["structure-boundaries"]["actual_native_writer_cases"] = 24
                self.assertGreaterEqual(len(scenarios), 72 if mode else 123)
                failed = [scenario for scenario in scenarios if not scenario["passed"]]
                self.assertFalse(failed, json.dumps(failed, ensure_ascii=False, indent=2))
                self.assertEqual(result.returncode, 0, result.stderr[-10000:])
                self.assertTrue(report["passed"])
                self.assertIn("host constructed", report["fixture_provenance"])
                if mode:
                    print(f"Trace codec: {len(scenarios)} scenarios passed")
                    return

                # Cross-language contract: consume the ACTUAL native writer's
                # multi-file output, not a Python-constructed imitation.
                codec_spec = importlib.util.spec_from_file_location("native_trace_interop", NATIVE.parent.parent / "observation_trace.py")
                codec = importlib.util.module_from_spec(codec_spec)
                codec_spec.loader.exec_module(codec)
                for boundary_kind in ("gate_input", "execution_input"):
                    segment_dir = build / ("segmented-" + boundary_kind)
                    segment_dir.mkdir()
                    actual = run([str(binary), "--segmented-fixture", str(segment_dir), boundary_kind], "interop-" + boundary_kind, 30)
                    native = json.loads(actual.stdout)
                    self.assertEqual(actual.returncode, 0, actual.stderr)
                    self.assertTrue(native["passed"], native["errors"])
                    manifest_data = codec.load_manifest(segment_dir / codec.MANIFEST_NAME)
                    count = codec.require_complete(codec.read_records(segment_dir / codec.FIRST_FILE_NAME))
                    self.assertEqual(count, manifest_data["records"])
                    self.assertGreater(count, codec.COUNT_LIMIT)
                    self.assertEqual(len(manifest_data["segments"]), 2)
                    # An aggregate above the legacy count limit cannot be
                    # exported as a pass-looking, unreadable legacy file.
                    expanded = segment_dir / "expanded.jsonl"
                    cli_result = run(["python3", str(NATIVE.parent.parent / "observation_trace.py"),
                        str(segment_dir / codec.FIRST_FILE_NAME), "--output", str(expanded)], "expand-" + boundary_kind, 30)
                    self.assertEqual(cli_result.returncode, 1, cli_result.stdout)
                    self.assertFalse(expanded.exists())
                    small = [row for row in codec.read_records(segment_dir / codec.FIRST_FILE_NAME)
                        if row["kind"] != "event" or row["payload"].get("event_type") != "trace_capacity_probe"]
                    for index, row in enumerate(small, 1):
                        row["sequence"] = index
                    derivative = segment_dir / "legacy-small.jsonl"
                    derivative.write_bytes(b"".join(codec.encoded(row) + b"\n" for row in small))
                    self.assertEqual(codec.require_complete(codec.read_records(derivative)), len(small))
                    derivative_result = run([str(binary), "--replay", str(derivative)], "derivative-" + boundary_kind, 30)
                    self.assertEqual(derivative_result.returncode, 0, derivative_result.stdout)
                    manifest["interop-" + boundary_kind].update(records=count, segments=2,
                        native_gate_pairs=native["gate_calls_replayed"], native_execution_pairs=native["execution_results_validated"])

                faults = build / "trace_storage_faults.dylib"
                compiled_faults = run(["xcrun", "clang", "-dynamiclib", str(NATIVE / "trace_storage_faults.c"), "-o", str(faults)], "compile-storage-faults", 30)
                self.assertEqual(compiled_faults.returncode, 0, compiled_faults.stderr)
                for fault in ("final_close", "rotate_close", "manifest_close", "final_sync", "partial_write"):
                    with self.subTest(storage_fault=fault):
                        fault_dir = build / ("fault-" + fault)
                        fault_dir.mkdir()
                        environment = dict(os.environ, DYLD_INSERT_LIBRARIES=str(faults),
                            PEREGRINE_TRACE_FAULT=fault, PEREGRINE_TRACE_FAULT_DIR=str(fault_dir.resolve()))
                        actual = run([str(binary), "--segmented-fixture", str(fault_dir), "gate_input"], "storage-fault-" + fault, 30, environment)
                        self.assertIn("PG_TRACE_STORAGE_FAULT_INJECTED", actual.stderr)
                        payload = json.loads(actual.stdout)
                        self.assertEqual(actual.returncode, 1, payload)
                        self.assertFalse(payload["passed"])
                        stored_manifest = codec.load_manifest(fault_dir / codec.MANIFEST_NAME)
                        self.assertFalse(stored_manifest["complete"])
                        with self.assertRaises((ValueError, OSError)):
                            codec.require_complete(codec.read_records(fault_dir / codec.FIRST_FILE_NAME))
                        artifacts["storage-fault-" + fault + ".manifest.json"] = json.dumps(stored_manifest, indent=2)

                def replay(records, label, expected):
                    replay_content = "".join(json.dumps(rec, ensure_ascii=False) + "\n" for rec in records)
                    replay_path = build / f"{label}.jsonl"
                    replay_path.write_text(replay_content, encoding="utf-8")
                    artifacts[f"{label}.jsonl"] = replay_content
                    replay_proc = run([str(binary), "--replay", str(replay_path)], label, 30)
                    replay_payload = json.loads(replay_proc.stdout)
                    self.assertEqual(replay_payload["passed"], expected, replay_payload)
                    self.assertEqual(replay_payload["complete"], expected, replay_payload)
                    self.assertEqual(replay_proc.returncode, 0 if expected else 1, replay_payload)
                    return replay_payload

                for name, records in report["fixture_traces"].items():
                    payload = replay(records, f"replay-{name}", True)
                    if name in ("structure_frame", "structure_refresh"):
                        sources, structural_wire = {}, []
                        for row in records:
                            item, pending = codec.compact_record(row, sources, "python-structure-fixture", structure_payloads=True)
                            structural_wire.append(item)
                            sources.update(pending)
                        self.assertTrue(any("structure_references" in row for row in structural_wire),
                                        "cross-language fixture must actually exercise structural references")
                        structural_result = replay(structural_wire, f"python-structure-replay-{name}", True)
                        self.assertEqual(structural_result["gate_calls_replayed"], payload["gate_calls_replayed"])
                    if name == "image":
                        # The actual device contract needs these records too;
                        # a completed XCTest alone must never validate its trace.
                        missing_policy = json.loads(json.dumps(records))
                        for row in missing_policy:
                            if row["kind"] == "event" and row["payload"].get("event_type") == "task_start":
                                row["payload"].pop("allows_restart", None)
                        rejected = replay(missing_policy, "anonymous-device-missing-policy", False)
                        self.assertIn("invalid_task_start_policy", json.dumps(rejected))
                        missing_steps = json.loads(json.dumps([row for row in records if row["kind"] != "step"]))
                        for index, row in enumerate(missing_steps, 1):
                            row["sequence"] = index
                        rejected = replay(missing_steps, "anonymous-device-missing-steps", False)
                        self.assertIn("gate_without_step_or_nested_gate", json.dumps(rejected))
                    self.assertIn("startup", payload["not_recomputed"])
                    self.assertIn("execution_result", payload["fact_only_component_types"])
                    self.assertIn("execution_snapshot", payload["fact_only_component_types"])
                    self.assertEqual(payload["execution_inputs_validated"], payload["execution_results_validated"])
                    self.assertEqual(payload["form_unmatched_outputs"], 0)
                    self.assertEqual(payload["transition_unmatched_outputs"], 0)
                    self.assertNotIn("form_recovery", payload["fact_only_event_types"])
                    self.assertNotIn("transition_readiness", payload["fact_only_event_types"])
                    self.assertNotIn("transition", payload["fact_only_component_types"])
                    self.assertNotIn("transition_interrupt", payload["fact_only_component_types"])
                    self.assertNotIn("transition", payload["not_recomputed"])
                    self.assertTrue(all(row["passed"] for row in payload["gate_results"]))
                    if name == "mixed_transition_cover_return":
                        self.assertEqual(payload["gate_calls_replayed"], 4)
                        self.assertEqual(payload["transition_executions_bound"], 4)
                        self.assertEqual(payload["transition_interrupts_replayed"], 1)
                        self.assertEqual(payload["cover_returns_replayed"], 1)
                        self.assertEqual(payload["execution_results_validated"], 5)
                        self.assertTrue(all(row["passed"] for row in payload["cover_return_results"]))
                        self.assertTrue(all(row["passed"] for row in payload["transition_event_results"]))
                        continue
                    if name in ("share_swipe", "share_close"):
                        self.assertEqual(payload["outside_gate_executions_bound"], 1)
                        self.assertEqual(payload["gate_calls_replayed"], 1)
                        self.assertEqual(payload["cover_returns_replayed"], 0)
                        self.assertEqual(payload["execution_inputs_validated"], 1)
                        continue
                    if name.startswith("transition_"):
                        self.assertEqual(payload["gate_calls_replayed"], sum(row["kind"] == "gate_input" for row in records))
                        self.assertEqual(payload["transition_executions_bound"], payload["execution_inputs_validated"])
                        self.assertEqual(payload["transition_interrupts_replayed"], sum(row["kind"] == "transition_interrupt" for row in records))
                        self.assertTrue(all(row["passed"] for row in payload["transition_event_results"]))
                        self.assertTrue(all("observation_limit" not in row["actual"] for row in payload["transition_event_results"]))
                        if name.startswith("transition_unproven_"):
                            self.assertEqual(payload["transition_interrupts_replayed"], 0)
                            self.assertEqual(sum(row["actual"]["operate"].get("act") == "BACK" for row in payload["gate_results"]), 1)
                            self.assertTrue(any(
                                row["gate"] in ("image", "overlay") and row["actual"]["action"] == 1 and row["actual"]["outcomeScene"] is None
                                for row in payload["gate_results"]
                            ))
                        if name == "transition_elapsed":
                            self.assertEqual(
                                [row["actual"]["operate"].get("act", "NONE") for row in payload["gate_results"]],
                                ["WAIT", "WAIT", "BACK", "WAIT", "WAIT", "WAIT", "WAIT", "NONE", "WAIT", "BACK", "WAIT"],
                            )
                        continue
                    if name == "form":
                        self.assertGreater(len(payload["form_event_results"]), 0)
                        self.assertTrue(all(row["passed"] for row in payload["form_event_results"]))
                        self.assertTrue(any(row["actual"].get("recovered") is True for row in payload["form_event_results"]))
                    if name.startswith("execution_snapshot"):
                        self.assertEqual(payload["execution_snapshots_validated"], 1)
                        self.assertEqual(payload["execution_snapshot_read_phases"], 1)
                    if name == "cover_return":
                        self.assertEqual(payload["cover_returns_replayed"], 1)
                        self.assertTrue(all(row["passed"] for row in payload["cover_return_results"]))
                    elif name.startswith("ledger_"):
                        self.assertGreaterEqual(len(payload["ledger_episode_results"]), 4)
                        self.assertTrue(all(row["passed"] for row in payload["ledger_episode_results"]))
                    else:
                        self.assertEqual(payload["gate_calls_replayed"], 5)
                        self.assertTrue(all(row["passed"] for row in payload["gate_results"]))
                quarantine_fixture = NATIVE.parent / "fixtures/source-integrity-quarantine.json"
                quarantine = json.loads(quarantine_fixture.read_text())["records"]
                replay(quarantine, "integrity-quarantine-capture", True)
                for mutation in ("success", "valid_claim", "missing_task_policy", "unprotected_claim"):
                    bad = json.loads(json.dumps(quarantine))
                    if mutation == "success":
                        output = next(r["payload"] for r in bad if r["kind"] == "execution_result")
                        output.update(result=0, result_name="success")
                    elif mutation == "valid_claim":
                        value = next(r["payload"] for r in bad if r["kind"] == "execution_input")["frame"]["treeIntegrity"]
                        value.update(status="valid", rejected_subtrees=0, reasons={})
                    elif mutation == "missing_task_policy":
                        next(r["payload"] for r in bad if r["kind"] == "event").pop("allows_restart")
                    else:
                        next(r["payload"] for r in bad if r["kind"] == "execution_input")["protected"] = False
                    replay(bad, "reject-integrity-quarantine-" + mutation, False)
                base = report["fixture_traces"]["image"]
                replay(base[:-1], "reject-truncated", False)
                for kind in ("future_unknown_kind", "gap", "capture_failure"):
                    bad = json.loads(json.dumps(base))
                    next(row for row in bad if row["kind"] == "frame")["kind"] = kind
                    replay(bad, f"reject-{kind}", False)
                def remove_first(records, predicate):
                    filtered_records = json.loads(json.dumps(records))
                    del filtered_records[next(idx for idx, item in enumerate(filtered_records) if predicate(item))]
                    for idx, item in enumerate(filtered_records, 1):
                        item["sequence"] = idx
                    return filtered_records

                snapshot_base = report["fixture_traces"]["execution_snapshot"]
                for label, predicate, reason in (
                    ("snapshot-deleted", lambda row: row["kind"] == "execution_snapshot", "missing_required_execution_snapshot"),
                    ("snapshot-without-read", lambda row: row["kind"] == "event" and row["payload"].get("phase") == "resolve_snapshot", "execution_snapshot_without_read_phase"),
                ):
                    payload = replay(remove_first(snapshot_base, predicate), f"reject-{label}", False)
                    self.assertEqual(payload["errors"][0]["reason"], reason)
                form_base = report["fixture_traces"]["form"]
                replay(remove_first(form_base, lambda row: row["payload"].get("event_type") == "form_recovery"), "reject-form-missing", False)
                bad = json.loads(json.dumps(form_base))
                form_event = next(row["payload"] for row in bad if row["payload"].get("event_type") == "form_recovery" and "recovered" in row["payload"])
                form_event["recovered"] = not form_event["recovered"]
                replay(bad, "reject-form-recovered", False)
                bad = json.loads(json.dumps(base))
                next(row for row in bad if row["kind"] == "execution_result")["payload"]["result_name"] = "skipped"
                payload = replay(bad, "reject-execution-result-name", False)
                self.assertEqual(payload["errors"][0]["reason"], "invalid_execution_result_enum_or_name")

                mixed = report["fixture_traces"]["mixed_transition_cover_return"]
                for scene in ("ordinary", "navigation_transition", "overlay"):
                    bad = json.loads(json.dumps(mixed))
                    request = next(row["payload"] for row in bad if row["kind"] == "execution_input" and row["payload"]["execution_id"] == "host-cover-4")
                    request["scene"] = scene
                    payload = replay(bad, f"reject-mixed-cover-scene-{scene}", False)
                    self.assertEqual(payload["errors"][0]["reason"], "cover_return_scene_mismatch")
                cover_operate = next(row["payload"]["operate"] for row in mixed if row["kind"] == "execution_input" and row["payload"]["execution_id"] == "host-cover-4")
                for identifier in ("host-transition-1", "host-transition-5"):
                    bad = json.loads(json.dumps(mixed))
                    changed = 0
                    for row in bad:
                        if row["kind"] in ("execution_input", "execution_result") and row["payload"]["execution_id"] == identifier:
                            row["payload"]["operate"] = json.loads(json.dumps(cover_operate))
                            if row["kind"] == "execution_input":
                                row["payload"]["scene"] = "outside"
                            changed += 1
                    self.assertEqual(changed, 2)
                    payload = replay(bad, f"reject-mixed-paired-forged-cover-{identifier}", False)
                    self.assertEqual(payload["errors"][0]["reason"], "cover_return_without_current_protected_capture")
                bad = json.loads(json.dumps(mixed))
                current_snapshot = next(row["payload"]["snapshot"] for row in bad if row["kind"] == "snapshot" and row["payload"]["observation_id"] == "host-frame-4")
                current_snapshot["sourceObservationID"] = "host-frame-3"
                payload = replay(bad, "reject-mixed-cover-previous-poll-snapshot", False)
                self.assertEqual(payload["errors"][0]["reason"], "cover_return_snapshot_source_generation_mismatch")
                for identifier, act, expected_reason in (
                    ("host-cover-4", "BACK", "cover_return_decision_mismatch"),
                    ("host-transition-5", "BACK", "transition_execution_does_not_match_recomputed_gate"),
                ):
                    bad = json.loads(json.dumps(mixed))
                    changed = 0
                    for row in bad:
                        if row["kind"] in ("execution_input", "execution_result") and row["payload"]["execution_id"] == identifier:
                            row["payload"]["operate"]["act"] = act
                            changed += 1
                    self.assertEqual(changed, 2)
                    payload = replay(bad, f"reject-mixed-paired-back-{identifier}", False)
                    self.assertEqual(payload["errors"][0]["reason"], expected_reason)

                transition_base = report["fixture_traces"]["transition_elapsed"]
                for step in (1, 4):
                    bad = json.loads(json.dumps(transition_base))
                    changed = 0
                    for row in bad:
                        if row["kind"] in ("execution_input", "execution_result") and row["payload"]["execution_id"] == f"host-transition-{step}":
                            row["payload"]["operate"]["act"] = "BACK"
                            changed += 1
                    self.assertEqual(changed, 2)
                    payload = replay(bad, f"reject-transition-paired-back-{step}", False)
                    self.assertEqual(payload["errors"][0]["reason"], "transition_execution_does_not_match_recomputed_gate")
                for key in ("structureVersion", "navigationOnly", "sourceObservationID", "bodyAvailable"):
                    bad = json.loads(json.dumps(transition_base))
                    del next(row for row in bad if row["kind"] == "snapshot")["payload"]["snapshot"][key]
                    replay(bad, f"reject-transition-missing-{key}", False)
                for key, value in (("structureVersion", True), ("navigationOnly", 0), ("sourceObservationID", 42), ("bodyAvailable", 1)):
                    bad = json.loads(json.dumps(transition_base))
                    next(row for row in bad if row["kind"] == "snapshot")["payload"]["snapshot"][key] = value
                    replay(bad, f"reject-transition-invalid-{key}", False)
                bad = json.loads(json.dumps(transition_base))
                call = 0
                mutated = set()
                clear_decision = next(
                    row["payload"]["decision"] for row in bad
                    if row["kind"] == "gate_result" and row["payload"]["decision"]["action"] == 0
                )
                for row in bad:
                    if row["kind"] == "gate_input":
                        call += 1
                    if call == 5 and row["kind"] == "snapshot":
                        row["payload"]["snapshot"]["sourceObservationID"] = None
                        mutated.add("input")
                    if call == 5 and row["kind"] == "gate_result":
                        row["payload"]["decision"] = json.loads(json.dumps(clear_decision))
                        mutated.add("result")
                self.assertEqual(mutated, {"input", "result"})
                replay(bad, "reject-transition-paired-unbound-body-release", False)
                for label, predicate in (
                    ("clock", lambda row: row["kind"] == "clock"),
                    ("snapshot", lambda row: row["kind"] == "snapshot"),
                    ("output", lambda row: row["payload"].get("event_type") == "transition_readiness"),
                ):
                    replay(remove_first(transition_base, predicate), f"reject-transition-missing-{label}", False)
                bad = json.loads(json.dumps(transition_base))
                clock = next(i for i, row in enumerate(bad) if row["kind"] == "clock")
                self.assertEqual(bad[clock - 1]["kind"], "snapshot")
                bad[clock - 1], bad[clock] = bad[clock], bad[clock - 1]
                for i, row in enumerate(bad, 1):
                    row["sequence"] = i
                replay(bad, "reject-transition-clock-before-snapshot", False)
                interrupted = report["fixture_traces"]["transition_interrupt_capture_outside"]
                replay(remove_first(interrupted, lambda row: row["kind"] == "transition_interrupt"), "reject-transition-missing-interrupt", False)
                bad = json.loads(json.dumps(interrupted))
                frame = next(row["payload"]["frame"] for row in bad if row["kind"] == "frame" and row["payload"]["stage"] == "capture_end")
                frame.update(outside=False, hierarchyUnread=True)
                payload = replay(bad, "reject-transition-unread-interrupt", False)
                self.assertEqual(payload["errors"][0]["reason"], "transition_interrupt_without_current_known_scene")
                for hold, scene in (("image_slow_hold", "image"), ("overlay_absent_hold", "overlay")):
                    bad = json.loads(json.dumps(report["fixture_traces"][f"transition_unproven_{hold}"]))
                    target = next(i for i, row in enumerate(bad) if row["kind"] == "gate_result" and row["payload"]["gate"] == scene and row["payload"]["decision"]["outcomeScene"] is None)
                    control = json.loads(json.dumps(bad[target]))
                    control.update(kind="transition_interrupt", payload={"scene": scene})
                    bad.insert(target + 1, control)
                    for i, row in enumerate(bad, 1):
                        row["sequence"] = i
                    payload = replay(bad, f"reject-transition-unproven-{scene}-interrupt", False)
                    self.assertEqual(payload["errors"][0]["reason"], "transition_interrupt_without_current_known_scene")
                    self.assertTrue(payload["gate_results"][-1]["passed"])
                    # An asserted outcome cannot replace the actual detector's
                    # missing evidence, even when paired with a forged interrupt.
                    bad[target]["payload"]["decision"]["outcomeScene"] = "image_preview" if scene == "image" else "paywall"
                    payload = replay(bad, f"reject-transition-paired-unproven-{scene}-outcome", False)
                    self.assertEqual(payload["errors"][0]["reason"], "gate_result_mismatch")

                # Legacy traces contain no transition calls and keep their six
                # snapshot fields. No new evidence is inferred for old records.
                legacy_snapshots = [row["payload"]["snapshot"] for row in report["fixture_traces"]["pixel_image"] if row["kind"] == "snapshot"]
                self.assertTrue(legacy_snapshots)
                self.assertTrue(all(
                    len(snapshot) == 6 for snapshot in legacy_snapshots
                ))

                recorded_trace = os.environ.get("PEREGRINE_REPLAY_TRACE")
                if recorded_trace:
                    trace = Path(recorded_trace).expanduser().absolute()
                    manifest["recorded_trace"] = {"path": str(trace), "sha256": hashlib.sha256(trace.read_bytes()).hexdigest(), "bytes": trace.stat().st_size}
                    actual = run([str(binary), "--replay", str(trace)], "recorded-trace", 60)
                    payload = json.loads(actual.stdout)
                    self.assertTrue(payload["passed"], payload["errors"])
                    self.assertTrue(payload["complete"], payload["errors"])
                    self.assertEqual(actual.returncode, 0, actual.stderr)
                    manifest["recorded_trace"].update({key: payload[key] for key in ("gate_calls_replayed", "execution_inputs_validated", "execution_results_validated", "execution_snapshots_validated", "execution_snapshot_read_phases")})
                    print(f"Recorded trace strict replay: {payload['gate_calls_replayed']} Gate calls; {payload['execution_results_validated']} execution results; {len(payload['form_event_results'])} form events")
                # Exercise parser failures, not just the in-memory engine.
                broken = build / "broken.jsonl"
                broken.write_text('{"trace_version":1', encoding="utf-8")
                actual = run([str(binary), "--replay", str(broken)], "reject-malformed-json", 30)
                payload = json.loads(actual.stdout)
                self.assertEqual(actual.returncode, 1)
                self.assertFalse(payload["complete"])
                print(f"\nObservation trace: {len(scenarios)} native scenarios; {len(report['fixture_traces'])} CLI fixture replays passed")
        finally:
            if archive:
                archive.mkdir(parents=True, exist_ok=True)
                for name, content in artifacts.items():
                    (archive / name).write_text(content, encoding="utf-8")
                # Always create a scenarios artifact, even if compilation failed.
                if "scenarios.json" not in artifacts:
                    (archive / "scenarios.json").write_text(json.dumps({"passed": False, "scenarios": [], "reason": "native run did not produce valid scenarios"}, indent=2), encoding="utf-8")
                (archive / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")


if __name__ == "__main__":
    unittest.main(verbosity=2)
