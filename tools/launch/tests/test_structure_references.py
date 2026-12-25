"""Bounded structural transport tests; no claim of device/UI execution.

Independent wire fixtures keep decoder red evidence separate from the encoder.
Native writer/reader interoperability is verified by test_observation_trace.
"""
import copy
import importlib.util
import os
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location("structure_transport", os.environ.get(
    "PEREGRINE_TRACE_MODULE", str(Path(__file__).parents[1] / "observation_trace.py")))
trace = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trace)


def structure(generation="a", size=24):
    def node(path, parent, count):
        return dict(path=path, parent=parent, elementType=1, frame=[0, 0, 390, 844], enabled=True, childCount=count)
    return dict(version=1, basis="public_snapshot", generation=generation, status="complete", reasons=[],
                nodes=[node("0", None, size)] + [node(f"0/{i}", "0", 0) for i in range(size)])


def records():
    a, b = structure(), structure("b")
    values = [dict(complete=True, variant=n, snapshotStructure=context)
              for n, context in ((2, a), (3, a), (4, a), (3, a), (6, b), (7, b))]
    rows = [dict(trace_version=1, task_id="structure-task", sequence=1, kind="trace_header", uptime=100,
                 payload=dict(trace_version=1, taskID="structure-task"))]
    for index, value in enumerate(values, 2):
        field = "snapshot" if index in (4, 7) else "frame"
        rows.append(dict(trace_version=1, task_id="structure-task", sequence=index, kind="fact", uptime=100,
                         payload={field: value}))
    rows.append(dict(trace_version=1, task_id="structure-task", sequence=8, kind="trace_end", uptime=100,
                     payload=dict(trace_version=1, complete=True, rejected_records=0)))
    return rows


def independent_wire():
    rows = copy.deepcopy(records())
    for row in rows:
        row.update(trace_version=2, run_id="structure-run")
        if row["kind"] in ("trace_header", "trace_end"):
            row["payload"]["trace_version"] = 2
    rows[0]["payload"].update(payload_codec="previous_payload_v1", structure_payload_version=1)
    for index, field, source in ((2, "frame", 2), (3, "snapshot", 2), (6, "snapshot", 6)):
        del rows[index]["payload"][field]["snapshotStructure"]
        rows[index]["structure_references"] = {field: dict(run_id="structure-run", sequence=source, field="frame")}
    rows[4]["payload"] = {}
    rows[4]["payload_references"] = {"frame": dict(run_id="structure-run", sequence=3)}
    return rows


def decode(rows):
    decoder = trace.Decoder()
    return [decoder.decode(row) for row in rows], decoder


def compact(rows):
    sources, wire = {}, []
    for row in rows:
        item, pending = trace.compact_record(row, sources, "structure-run", structure_payloads=True)
        wire.append(item)
        sources.update(pending)
    return wire


class StructureReferenceTests(unittest.TestCase):
    def rejects(self, rows):
        with self.assertRaises((trace.TraceError, ValueError, TypeError)):
            trace.require_complete(decode(rows)[0])

    def test_independent_wire_expands_without_losing_generation(self):
        restored, decoder = decode(independent_wire())
        trace.require_complete(restored)
        self.assertEqual(restored, records())
        self.assertLessEqual(decoder.peak_source_bytes, 2 * trace.RECORD_LIMIT + trace.STRUCTURE_LIMIT)

    def test_encoder_matches_independent_wire_and_reduces_same_input_bytes(self):
        wire = compact(records())
        self.assertEqual(wire, independent_wire())
        self.assertEqual(decode(wire)[0], records())
        old_sources, old = {}, []
        for row in records():
            item, pending = trace.compact_record(row, old_sources, "structure-run")
            old.append(item)
            old_sources.update(pending)
        self.assertLess(sum(len(trace.encoded(r)) for r in wire), sum(len(trace.encoded(r)) for r in old))

    def test_nested_reference_can_seed_full_frame_but_not_structural_source(self):
        wire = independent_wire()
        self.assertEqual(decode(wire)[0], records())  # full frame 5 validly refers to inline container 3
        wire[3]["structure_references"]["snapshot"]["sequence"] = 3
        self.rejects(wire)  # nested ref 3 did not overwrite structural source 2

    def test_mutable_returned_records_cannot_change_either_cached_slot(self):
        wire = independent_wire()
        decoder = trace.Decoder()
        decoder.decode(wire[0])
        row = decoder.decode(wire[1])
        row["payload"]["frame"]["snapshotStructure"]["generation"] = "mutated"
        restored = decoder.decode(wire[2])
        restored["payload"]["frame"]["snapshotStructure"]["generation"] = "again"
        self.assertEqual(decoder.decode(wire[3])["payload"]["snapshot"]["snapshotStructure"]["generation"], "a")
        self.assertEqual(decoder.decode(wire[4])["payload"]["frame"]["snapshotStructure"]["generation"], "a")

    def test_capability_is_required_versioned_and_header_only(self):
        for value in (None, True, 1.0, 2, "1"):
            with self.subTest(value=value):
                wire = independent_wire()
                if value is None:
                    del wire[0]["payload"]["structure_payload_version"]
                else:
                    wire[0]["payload"]["structure_payload_version"] = value
                self.rejects(wire)
        wire = independent_wire()
        wire[2]["payload"]["structure_payload_version"] = 1
        self.rejects(wire)
        legacy = records()
        legacy[0]["payload"]["structure_payload_version"] = 1
        self.rejects(legacy)

    def test_bad_run_sequence_field_and_overwritten_source_are_rejected(self):
        for key, value in (("run_id", "other"), ("sequence", 1), ("sequence", 3), ("sequence", True),
                           ("sequence", 2.0), ("field", "snapshot"), ("field", "unknown"), ("extra", 1)):
            with self.subTest(key=key, value=value):
                wire = independent_wire()
                wire[2]["structure_references"]["frame"][key] = value
                self.rejects(wire)
        wire = independent_wire()
        wire[6]["structure_references"]["snapshot"].update(sequence=2)
        self.rejects(wire)

    def test_conflicting_missing_or_incomplete_parent_is_rejected(self):
        for change in (lambda r: r.update(structure_references={}),
                       lambda r: r.update(structure_references=[]),
                       lambda r: r["structure_references"].update(unknown=r["structure_references"]["frame"]),
                       lambda r: r["payload"].update(frame=None),
                       lambda r: r["payload"]["frame"].update(complete=False),
                       lambda r: r["payload"]["frame"].update(snapshotStructure=structure()),
                       lambda r: r["payload"].pop("frame"),
                       lambda r: r.update(payload_references={"frame": dict(run_id="structure-run", sequence=2)})):
            wire = independent_wire()
            change(wire[2])
            self.rejects(wire)

    def test_header_footer_and_expanded_record_limits_remain_strict(self):
        for index in (0, -1):
            wire = independent_wire()
            wire[index]["structure_references"] = wire[2]["structure_references"]
            self.rejects(wire)
        wire = independent_wire()
        # Still fits on the wire; after restoring structure exceeds original per-record bound.
        wire[2]["payload"]["padding"] = ["x" * 16384] * 127 + ["y" * 14000]
        self.assertLess(len(trace.encoded(wire[2])), trace.RECORD_LIMIT)
        trace.bounded(wire[2])
        with self.assertRaisesRegex(trace.TraceError, "record_size_budget"):
            decode(wire)

    def test_failed_write_does_not_publish_structural_source(self):
        sources = {}
        _, pending = trace.compact_record(records()[1], sources, "structure-run", structure_payloads=True)
        self.assertIn("snapshotStructure", pending)
        # Do not commit pending: native short/failed write follows the same rule.
        wire, _ = trace.compact_record(records()[2], sources, "structure-run", structure_payloads=True)
        self.assertNotIn("structure_references", wire)

    def test_both_inline_sources_use_fixed_frame_then_snapshot_order(self):
        rows = records()
        rows[1]["payload"]["snapshot"] = dict(rows[1]["payload"]["frame"], snapshotStructure=structure("snapshot-last"))
        rows[2]["payload"]["frame"]["snapshotStructure"] = structure("snapshot-last")
        wire = compact(rows)
        self.assertEqual(wire[2]["structure_references"]["frame"],
                         dict(run_id="structure-run", sequence=2, field="snapshot"))
        self.assertEqual(decode(wire)[0], rows)

    def test_unreported_small_or_oversized_structures_are_not_referenced(self):
        for value in (None, {}, dict(opaque=["x" * 16384] * 17)):
            rows = records()
            for row in rows:
                for field in ("frame", "snapshot"):
                    if field in row["payload"]:
                        if value is None:
                            row["payload"][field].pop("snapshotStructure")
                        else:
                            row["payload"][field]["snapshotStructure"] = value
            wire = compact(rows)
            self.assertTrue(all("structure_references" not in r for r in wire))
            self.assertEqual(decode(wire)[0], rows)

    def test_raw_slot_is_independent_of_whole_container_minimum(self):
        rows = records()
        for row in rows[1:4]:
            field = "snapshot" if row["sequence"] == 4 else "frame"
            row["payload"][field]["snapshotStructure"] = dict(numbers=[1.0] * 16)
        self.assertLess(len(trace.encoded(rows[1]["payload"]["frame"])), trace.REUSE_MINIMUM)
        wire = compact(rows)
        self.assertEqual(wire[2]["structure_references"]["frame"]["sequence"], 2)
        self.assertEqual(wire[3]["structure_references"]["snapshot"]["sequence"], 2)
        self.assertEqual(decode(wire)[0], rows)

    def test_capability_caches_small_inline_whole_sources_and_overwrites_them(self):
        rows = records()[:4] + [records()[-1]]
        rows[-1]["sequence"] = 5
        rows[1]["payload"]["frame"] = dict(complete=True, value="tiny-a")
        rows[2]["payload"]["frame"] = dict(complete=True, value="tiny-b")
        wire = compact(rows)
        # Writer keeps small originals inline to avoid wasting bytes on refs.
        self.assertNotIn("payload_references", wire[2])
        wire[3]["payload"] = {}
        wire[3]["payload_references"] = {"frame":dict(run_id="structure-run", sequence=3)}
        restored, _ = decode(wire)
        self.assertEqual(restored[3]["payload"]["frame"], rows[2]["payload"]["frame"])
        wire[3]["payload_references"]["frame"]["sequence"] = 2
        self.rejects(wire)  # small inline values replace the source deterministically

    def test_source_budget_is_rendering_independent_and_bounded(self):
        self.assertEqual(trace.structure_cost(dict(numbers=[1] * 16)),
                         trace.structure_cost(dict(numbers=[1.0] * 16)))
        # The source threshold is a shared logical cost, including worst-case
        # escaping, rather than either language's chosen JSON rendering.
        self.assertEqual(trace.structure_cost(dict(opaque="x" * 1010)), 1023)
        self.assertEqual(trace.structure_cost(dict(opaque="x" * 1011)), 1024)
        self.assertIsNone(trace.reusable_structure(dict(opaque="x" * 1010)))
        self.assertIsNotNone(trace.reusable_structure(dict(opaque="x" * 1011)))
        self.assertEqual(trace.structure_cost(dict(opaque="/" * 1011)), 2035)
        self.assertEqual(trace.structure_cost(dict(opaque="x" * (trace.STRUCTURE_LIMIT - 13))),
                         trace.STRUCTURE_LIMIT)
        self.assertIsNone(trace.structure_cost(dict(opaque="x" * (trace.STRUCTURE_LIMIT - 12))))
        for invalid in (dict(number=2**53), dict(number=float("inf")), dict(text="\ud800")):
            self.assertIsNone(trace.structure_cost(invalid))
        deep = {}
        for _ in range(66):
            deep = dict(child=deep)
        self.assertIsNone(trace.structure_cost(deep))

    def test_new_generation_or_changed_facts_never_reuse_old_structure(self):
        for key, value in (("generation", "new"), ("status", "truncated"), ("basis", "other"),
                           ("reasons", ["node_limit"]), ("version", True)):
            rows = records()
            context = copy.deepcopy(rows[2]["payload"]["frame"]["snapshotStructure"])
            context[key] = value
            rows[2]["payload"]["frame"]["snapshotStructure"] = context
            wire = compact(rows)
            self.assertNotIn("structure_references", wire[2])
            self.assertEqual(decode(wire)[0], rows)


if __name__ == "__main__":
    unittest.main()
