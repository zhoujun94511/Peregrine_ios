"""No-build transport/adversarial tests; optional EXISTING semantic consumer.

These execute the Python reading tool, not newly compiled Objective-C. Native
writer/reader scenarios are in observation_trace_scenarios.m and must be run by
the parent when builds are allowed. Never label these as native writer green.
"""
import copy
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("trace_transport", Path(__file__).parents[1] / "observation_trace.py")
trace = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trace)


def record(kind, payload, sequence):
    return dict(trace_version=1, task_id="same-task", sequence=sequence, kind=kind, uptime=100, payload=payload)


def fixture():
    value = {"complete": True, "observationID": "generation-a", "nodes": ["evidence" * 250]}
    return [record("trace_header", {"trace_version": 1, "taskID": "same-task"}, 1),
            record("frame", {"frame": value, "stage": "capture_end"}, 2),
            record("startup_input", {"frame": value}, 3),
            record("gate_input", {"frame": value, "call_id": "new-call"}, 4),
            record("trace_end", {"trace_version": 1, "complete": True, "rejected_records": 0}, 5)]


def compact(rows):
    sources, result = {}, []
    for row in rows:
        wire, pending = trace.compact_record(row, sources, "run-a")
        result.append(wire)
        sources.update(pending)  # successful write only
    return result


def decode(rows):
    decoder = trace.Decoder()
    return [decoder.decode(row) for row in rows]


class TraceReferenceTests(unittest.TestCase):
    def rejects(self, rows):
        with self.assertRaises((trace.TraceError, ValueError, TypeError)):
            trace.require_complete(decode(rows))

    def test_legacy_and_compact_are_exactly_equal(self):
        rows = fixture()
        self.assertEqual(decode(rows), rows)
        wire = compact(rows)
        self.assertEqual(decode(wire), rows)
        self.assertEqual(len(wire), len(rows))
        self.assertEqual(wire[2]["payload_references"]["frame"], {"run_id": "run-a", "sequence": 2})
        self.assertLess(sum(map(len, map(trace.encoded, wire))), sum(map(len, map(trace.encoded, rows))))

    def test_each_provenance_and_optional_field_prevents_false_reuse(self):
        for key, value in (("observationID", "generation-b"), ("source", "snapshot"),
                           ("enabled", False), ("enabled", None), ("captureStartedAt", 100.1),
                           ("nodes", []), ("visibility", {"complete": True}),
                           ("ownership", {"confidence": 0}), ("treeIntegrity", {"valid": False})):
            with self.subTest(key=key, value=value):
                rows = fixture()
                rows[2]["payload"]["frame"] = copy.deepcopy(rows[1]["payload"]["frame"])
                rows[2]["payload"]["frame"][key] = value
                wire = compact(rows)
                self.assertNotIn("payload_references", wire[2])
                self.assertEqual(decode(wire), rows)

    def test_boolean_number_and_null_are_distinct(self):
        rows = fixture()
        for index, value in ((1, True), (2, 1), (3, None)):
            rows[index]["payload"]["frame"] = copy.deepcopy(rows[index]["payload"]["frame"])
            rows[index]["payload"]["frame"]["evidence"] = value
        wire = compact(rows)
        self.assertTrue(all("payload_references" not in row for row in wire))
        self.assertEqual(decode(wire), rows)

    def test_frame_snapshot_slots_and_snapshot_source_generations_are_independent(self):
        rows = fixture()
        frame = rows[1]["payload"]["frame"]
        snapshot = dict(frame, sourceObservationID="generation-a", elapsedMillis=12)
        rows[1]["payload"]["snapshot"] = snapshot
        rows[2]["payload"]["snapshot"] = snapshot
        rows[3]["payload"]["snapshot"] = dict(snapshot, sourceObservationID="generation-b")
        wire = compact(rows)
        self.assertEqual(set(wire[2]["payload_references"]), {"frame", "snapshot"})
        self.assertEqual(set(wire[3]["payload_references"]), {"frame"})
        self.assertEqual(decode(wire), rows)

    def test_mutating_returned_record_does_not_mutate_cached_source(self):
        wire = compact(fixture())
        decoder = trace.Decoder()
        decoder.decode(wire[0])
        source = decoder.decode(wire[1])
        source["payload"]["frame"]["nodes"][0] = "mutated"
        self.assertEqual(decoder.decode(wire[2])["payload"]["frame"]["nodes"], fixture()[1]["payload"]["frame"]["nodes"])

    def test_missing_cross_run_unwritten_forward_and_reference_chain_rejected(self):
        for change in (lambda row: row["payload_references"]["frame"].update(run_id="other-run"),
                       lambda row: row["payload_references"]["frame"].update(sequence=1),
                       lambda row: row["payload_references"]["frame"].update(sequence=3),
                       lambda row: row["payload_references"]["frame"].update(sequence=9),
                       lambda row: row["payload_references"]["frame"].update(sequence=True),
                       lambda row: row["payload_references"]["frame"].update(sequence=2.0),
                       lambda row: row["payload_references"].update(snapshot=row["payload_references"].pop("frame"))):
            wire = compact(fixture())
            change(wire[2])
            self.rejects(wire)
        wire = compact(fixture())
        wire[3]["payload_references"]["frame"]["sequence"] = 3
        self.rejects(wire)  # record 3 is itself a reference
        wire = compact(fixture())
        del wire[1]
        for i, row in enumerate(wire, 1):
            row["sequence"] = i
        self.rejects(wire)  # even when an attacker closes the sequence gap

    def test_overwritten_source_and_mixed_run_same_task_rejected(self):
        wire = compact(fixture())
        wire[2]["payload"]["frame"] = copy.deepcopy(fixture()[1]["payload"]["frame"])
        wire[2]["payload"]["frame"]["observationID"] = "new-generation"
        wire[2].pop("payload_references")
        self.rejects(wire)  # reference 4 still addresses overwritten source 2
        wire = compact(fixture())
        wire[2]["run_id"] = "run-b"
        self.rejects(wire)
        wire = compact(fixture())
        wire[2]["task_id"] = "other-task"
        self.rejects(wire)

    def test_failed_write_does_not_publish_pending_source(self):
        sources = {}
        _, pending = trace.compact_record(fixture()[1], sources, "run-a")
        self.assertIn("frame", pending)
        # Simulated short/failed write: discard pending, as native append does.
        wire, _ = trace.compact_record(fixture()[2], sources, "run-a")
        self.assertNotIn("payload_references", wire)

    def test_incomplete_small_or_rejected_sources_never_qualify(self):
        for value in ({"complete": False, "reason": "budget"},
                      {"complete": True, "tiny": "x"},
                      {"complete": True, "nodes": ["x" * 2000], "nested": {"complete": False, "reason": "missing"}}):
            self.assertIsNone(trace.reusable(value))

    def test_reference_envelope_cannot_override_inline_or_hide_unknown_fields(self):
        for mutation in (lambda row: row["payload"].update(frame={"complete": True}),
                         lambda row: row.update(payload_references={}),
                         lambda row: row.update(payload_references=[]),
                         lambda row: row.update(unrecognized_transport_field=True),
                         lambda row: row.update(trace_version=1),
                         lambda row: row["payload_references"]["frame"].update(extra="x")):
            wire = compact(fixture())
            mutation(wire[2])
            self.rejects(wire)

    def test_header_footer_gap_and_partial_file_remain_strict(self):
        for mutation in (lambda rows: rows.pop(),
                         lambda rows: rows[-1]["payload"].update(complete=False),
                         lambda rows: rows[-1]["payload"].update(rejected_records=1),
                         lambda rows: rows[-1]["payload"].update(rejected_records=True),
                         lambda rows: rows[-1]["payload"].pop("trace_version"),
                         lambda rows: rows[0]["payload"].update(payload_codec="future"),
                         lambda rows: rows[1].update(kind="gap")):
            rows = compact(fixture())
            mutation(rows)
            with self.subTest(mutation=mutation):
                with tempfile.TemporaryDirectory() as tmp:
                    path = Path(tmp) / "trace.jsonl"
                    path.write_bytes(b"".join(trace.encoded(r) + b"\n" for r in rows))
                    with self.assertRaises(trace.TraceError):
                        trace.require_complete(trace.read_records(path))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "trace.jsonl"
            path.write_bytes(b"".join(trace.encoded(r) + b"\n" for r in compact(fixture())).rstrip())
            with self.assertRaises(trace.TraceError):
                list(trace.read_records(path))

    def test_duplicate_json_keys_and_poisoned_decoder_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "trace.jsonl"
            path.write_bytes(b'{"sequence":1,"sequence":2}\n')
            with self.assertRaisesRegex(trace.TraceError, "duplicate_json_key"):
                list(trace.read_records(path))
        decoder = trace.Decoder()
        decoder.decode(compact(fixture())[0])
        with self.assertRaises(trace.TraceError):
            decoder.decode(compact(fixture())[2])
        with self.assertRaises(trace.TraceError):
            decoder.decode(compact(fixture())[1])

    def test_two_mebibyte_full_original_not_bypassed_by_reference(self):
        value = {"complete": True, "nodes": ["x" * 32768] * 65}
        row = record("frame", {"frame": value}, 2)
        with self.assertRaisesRegex(trace.TraceError, "record_size_budget"):
            trace.compact_record(row, {"frame": (1, trace.encoded(value))}, "run-a")
        wire = compact(fixture())
        wire[2]["payload"]["padding"] = ["x" * 32768] * 64
        with self.assertRaises(trace.TraceError):
            decode(wire)

    def test_fixed_slots_preserve_all_records_under_old_capacity_workload(self):
        value = {"complete": True, "nodes": ["x" * 32700] * 30}
        sources, decoder = {}, trace.Decoder()
        rows = [fixture()[0]] + [record("frame", {"frame": value}, i + 2) for i in range(38)]
        rows += [record("trace_end", {"trace_version": 1, "complete": True, "rejected_records": 0}, 40)]
        original_bytes = compact_bytes = count = 0
        for row in rows:
            original_bytes += len(trace.encoded(row)) + 1
            wire, pending = trace.compact_record(row, sources, "run-a")
            compact_bytes += len(trace.encoded(wire)) + 1
            sources.update(pending)
            self.assertEqual(decoder.decode(wire), row)
            self.assertLessEqual(len(sources), 2)
            self.assertLessEqual(sum(len(s[1]) for s in sources.values()), 2 * trace.RECORD_LIMIT)
            count += 1
        self.assertGreater(original_bytes, trace.FILE_LIMIT)
        self.assertLess(compact_bytes, trace.RECORD_LIMIT)
        self.assertEqual(count, 40)
        self.assertTrue(decoder.ended)

    def test_failed_cli_leaves_no_success_looking_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            path, output = Path(tmp) / "bad.jsonl", Path(tmp) / "expanded.jsonl"
            rows = compact(fixture())
            rows[-1]["payload"]["complete"] = False
            path.write_bytes(b"".join(trace.encoded(r) + b"\n" for r in rows))
            result = subprocess.run([sys.executable, str(SPEC.origin), str(path), "--output", str(output)], capture_output=True)
            self.assertEqual(result.returncode, 1)
            self.assertFalse(output.exists())

    @unittest.skipUnless(os.environ.get("PEREGRINE_EXISTING_REPLAY_BINARY") and os.environ.get("PEREGRINE_EXISTING_REPLAY_FIXTURES"),
                         "requires an existing binary and its fixtures; never compile in this suite")
    def test_existing_real_gate_ledger_consumer_reads_expanded_references(self):
        report = json.loads(Path(os.environ["PEREGRINE_EXISTING_REPLAY_FIXTURES"]).read_text())
        binary = os.environ["PEREGRINE_EXISTING_REPLAY_BINARY"]
        for name, rows in report["fixture_traces"].items():
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                legacy, compact_path, expanded = (Path(tmp) / n for n in ("legacy.jsonl", "v2.jsonl", "expanded.jsonl"))
                legacy.write_bytes(b"".join(trace.encoded(r) + b"\n" for r in rows))
                compact_path.write_bytes(b"".join(trace.encoded(r) + b"\n" for r in compact(rows)))
                result = subprocess.run([sys.executable, str(SPEC.origin), str(compact_path), "--output", str(expanded)], capture_output=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stdout)
                # Two hand-written old Ledger fixtures omit the optional inner
                # footer version. v2 explicitly declares it; semantic replay
                # must still produce byte-for-byte equal JSON reports below.
                self.assertEqual(list(trace.read_records(legacy)), rows)
                canonical = copy.deepcopy(rows)
                canonical[-1]["payload"].setdefault("trace_version", 1)
                self.assertEqual(list(trace.read_records(expanded)), canonical)
                outputs = []
                for path in (legacy, expanded):
                    result = subprocess.run([binary, "--replay", str(path)], capture_output=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stdout[-2000:])
                    outputs.append(json.loads(result.stdout))
                self.assertEqual(outputs[0], outputs[1])
                self.assertTrue(outputs[1]["passed"])


if __name__ == "__main__":
    unittest.main()
