"""Actual PGStepScreen capture/cache decisions; host acquisition and log boundaries.

No device or network. This does not exercise PGTestRun, PGStubWatch, the in-app
Stub, report parsing, image decoding, snapshot conversion or on-disk event I/O.
Set PEREGRINE_NATIVE_PRODUCTION_ROOT to a frozen Peregrine directory for red.
PEREGRINE_WHITEBOX_REPORT_DIR preserves commands, exact inputs and raw outputs
before assertions, including failed contracts. Every invocation gets a new run.
"""
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import shlex
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
NATIVE = Path(__file__).resolve().parent / "native"
SOURCES = (
    "peregrine-runner/screen/PGStepScreen.m",
    "peregrine-runner/screen/PGStepScreen+VisualAugment.m",
    "peregrine-runner/screen/PGScreenOCR.m",
    "peregrine-runner/screen/PGVisualIconDetector.m",
    "peregrine-behavior/screen/PGOverlayRules.m",
    "peregrine-behavior/session/PGLexicon.m",
    "peregrine-runner/record/PGSourceDiagnostics.m",
    "peregrine-behavior/screen/PGElementTree.m",
    "peregrine-behavior/screen/PGElementGeometry.m",
    "peregrine-behavior/screen/PGHitTestEvidence.m",
    "peregrine-behavior/screen/PGVisibilityEvidence.m",
)


@unittest.skipUnless(platform.system() == "Darwin", "requires Apple Foundation")
class SourceCaptureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        production = Path(os.environ.get("PEREGRINE_NATIVE_PRODUCTION_ROOT", ROOT / "Peregrine")).resolve()
        sources = SOURCES + (("peregrine-behavior/screen/PGTreeIntegrity.m",) if (production / "peregrine-behavior/screen/PGTreeIntegrity.m").exists() else ())
        if (production / "peregrine-behavior/screen/PGNodeOwnership.m").exists():
            sources += ("peregrine-behavior/screen/PGNodeOwnership.m",)
        if (production / "peregrine-behavior/screen/PGSnapshotStructure.m").exists():
            sources += ("peregrine-behavior/screen/PGSnapshotStructure.m",)
        if (production / "peregrine-runner/run/PGXCTestIdleBudget.m").exists():
            sources += ("peregrine-runner/run/PGXCTestIdleBudget.m",)
        archive = os.environ.get("PEREGRINE_WHITEBOX_REPORT_DIR")
        cls.temporary = None
        if archive:
            Path(archive).mkdir(parents=True, exist_ok=True)
            cls.build = Path(tempfile.mkdtemp(prefix="source-capture-", dir=archive))
        else:
            cls.temporary = tempfile.TemporaryDirectory(prefix="peregrine-source-capture-")
            cls.build = Path(cls.temporary.name)
            cls.addClassCleanup(cls.temporary.cleanup)
        # Build entirely from frozen copies, so a concurrent production fix
        # cannot mix old/new inputs within a compile or change red evidence.
        inputs = cls.build / "inputs"
        hashes = {}
        original = {}
        files = {production / relative for relative in sources}
        files.update(production.glob("peregrine-*/*/*.h"))
        files.add(production / "peregrine-behavior/PGBehavior.h")
        for path in sorted(files):
            relative = Path("Peregrine") / path.relative_to(production)
            original[str(relative)] = path
        for path in (Path(__file__).resolve(), NATIVE / "source_capture_harness.m",
                     NATIVE / "source_capture_prefix.h", NATIVE / "XCTest/XCTest.h"):
            original[str(path.relative_to(ROOT))] = path
        for relative, path in original.items():
            data = path.read_bytes()
            saved = inputs / relative
            saved.parent.mkdir(parents=True, exist_ok=True)
            saved.write_bytes(data)
            hashes[relative] = hashlib.sha256(data).hexdigest()
        (cls.build / "inputs-sha256.json").write_text(json.dumps(hashes, indent=2) + "\n")
        prod = inputs / "Peregrine"
        native = inputs / "tools/launch/tests/native"
        command = ["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fblocks", "-fmodules",
                   f"-fmodules-cache-path={cls.build / 'modules'}", "-Wno-nonnull",
                   "-include", str(native / "source_capture_prefix.h"), "-I", str(native),
                   "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision", "-framework", "CoreML"]
        for include in sorted({p.parent for p in prod.glob("peregrine-*/*/*.h")} | {prod / "peregrine-behavior"}):
            command.extend(["-I", str(include)])
        command.extend(str(prod / relative) for relative in sources)
        command.extend([str(native / "source_capture_harness.m"), "-o", str(cls.build / "capture")])
        (cls.build / "compile-command.json").write_text(json.dumps({"cwd": str(ROOT), "argv": command}, indent=2) + "\n")
        (cls.build / "compile-command.txt").write_text(shlex.join(command) + "\n")
        compiled = subprocess.run(command, capture_output=True, text=True, timeout=90)
        (cls.build / "compile.stdout").write_text(compiled.stdout)
        (cls.build / "compile.stderr").write_text(compiled.stderr)
        (cls.build / "compile-exit-code.txt").write_text(str(compiled.returncode) + "\n")
        if compiled.returncode:
            raise AssertionError(f"native compile failed: {cls.build}\n{compiled.stderr[-8000:]}")
        result = subprocess.run([str(cls.build / "capture")], capture_output=True, text=True, timeout=15)
        (cls.build / "native.stdout.json").write_text(result.stdout)
        (cls.build / "native.stderr").write_text(result.stderr)
        changed = [relative for relative, path in original.items()
                   if hashlib.sha256(path.read_bytes()).hexdigest() != hashes[relative]]
        (cls.build / "execution.json").write_text(json.dumps({
            "production_root": str(production), "native_exit_code": result.returncode,
            "native_zero_means": "harness completed, not regression assertions passed",
            "compile_uses_frozen_inputs": True, "original_inputs_changed_during_execution": changed,
        }, indent=2) + "\n")
        if result.returncode:
            raise AssertionError(f"native harness failed: {result.stderr}")
        rows = json.loads(result.stdout)
        cls.rows = {row["name"]: row["frames"] for row in rows}
        expected = 44 if (production / "peregrine-behavior/screen/PGSnapshotStructure.m").exists() else 38
        if len(cls.rows) != len(rows) or len(rows) != expected:
            raise AssertionError(f"unexpected or duplicate scenario inventory: {len(rows)}")
        print(f"\nActual PGStepScreen capture evidence: {cls.build}")

    def frame(self, name, index=0):
        return self.rows[name][index]

    def test_structure_belongs_to_each_read_and_never_pixel_cache(self):
        first, second = self.rows["structure_same_pixels_fresh"]
        self.assertEqual(first["structure"], first["snapshot_structure"])
        self.assertEqual(second["structure"], second["snapshot_structure"])
        self.assertNotEqual(first["structure"]["generation"], second["structure"]["generation"])
        self.assertTrue(self.source(second)["nodes_reused"], "exercise actual pixel cache reuse")
        for name in ("structure_public_then_stub", "structure_public_then_unreported"):
            before, after = self.rows[name]
            self.assertEqual(before["structure"]["status"], "complete")
            self.assertIsNone(after["structure"], "older public facts cannot become current source evidence")
        before, failed = self.rows["structure_failed_after_complete"]
        self.assertEqual(failed["structure"]["status"], "unavailable")
        self.assertEqual(failed["structure"]["reasons"], ["transport_error"])
        self.assertNotEqual(before["structure"]["generation"], failed["structure"]["generation"])
        outside = self.frame("structure_outside_keeps_raw_context")
        self.assertEqual(outside["node_count"], 0)
        self.assertEqual(outside["structure"]["status"], "complete", "isolating a covering page must retain its structural facts")

    def test_structure_collection_requires_trace_and_clears_after_disable(self):
        off, on, disabled = self.rows["structure_trace_off_on_off"]
        self.assertEqual([f["snapshot_calls"] for f in (off, on, disabled)], [1, 2, 3])
        self.assertEqual([f["structure_requests"] for f in (off, on, disabled)], [0, 1, 1],
                         "disabled diagnostics must not request the raw tree walk")
        self.assertIsNone(off["structure"])
        self.assertEqual(on["structure"]["status"], "complete")
        self.assertIsNone(disabled["structure"], "disabled tracing cannot retain prior raw facts")
        for frame in (off, on, disabled):
            self.assertGreater(frame["node_count"], 0, "normal exploration input must remain available")

    def test_unread_capture_does_not_manufacture_complete_tree(self):
        for mode in ("snapshot", "combined", "screenshot"):
            for kind in ("nil", "empty"):
                with self.subTest(mode=mode, kind=kind):
                    frame = self.frame(f"{mode}_{kind}")
                    self.assertTrue(frame["hierarchy_unread"])
                    self.assertIsNone(frame["tree_integrity"], "unread source cannot release an earlier invalid capture")

    def source(self, frame):
        events = [e["fields"] for e in frame["events"] if e["event_type"] == "observation_source"]
        self.assertEqual(len(events), 1, frame)
        event = events[0]
        self.assertEqual(event["observation_id"], frame["observation_id"])
        self.assertEqual(event["source"], frame["source"], "diagnostics must not rewrite actual source")
        self.assertEqual(event["stage"], "capture_end")
        self.assertEqual(event["diagnostics_version"], 1)
        self.assertTrue(math.isfinite(event["duration_ms"]) and event["duration_ms"] >= 0)
        return event

    def contract(self, frame, attempted, hierarchy, status, reused=False, origin=None):
        event = self.source(frame)
        self.assertEqual(event["read_status"], status)
        self.assertIn("attempted_source", event)
        self.assertEqual(event["attempted_source"], attempted)
        self.assertIn("hierarchy_status", event)
        self.assertEqual(event["hierarchy_status"], hierarchy)
        self.assertIn("nodes_reused", event)
        self.assertIs(type(event["nodes_reused"]), bool)
        self.assertIn("node_origin_observation_id", event)
        self.assertIs(event["nodes_reused"], reused)
        self.assertEqual(event["node_origin_observation_id"], origin)
        hit = [e["fields"] for e in frame["events"] if e["event_type"] == "observation_hit_test"]
        self.assertEqual(len(hit), 1)
        self.assertEqual(bool(hit[0]["readable"]), frame["exception_name"] is None and frame["node_count"] > 0)
        self.assertEqual(event["point_nodes"], hit[0]["counts"])
        if frame["node_count"] == 0:
            self.assertFalse(reused)
            self.assertIsNone(event["node_origin_observation_id"])

    def test_malformed_subtree_is_quarantined_before_other_nodes_are_used(self):
        for reason in ("visibility", "geometry", "hit_test", "children", "elem_info", "node_object", "rect"):
            with self.subTest(reason=reason):
                failed, resumed = self.rows["integrity_" + reason]
                self.assertEqual(self.source(failed)["read_status"], "capture_failed",
                                 "a surviving sibling is not a complete readable source")
                self.assertTrue(failed["hierarchy_unread"])
                self.assertFalse(failed["use_points"])
                integrity = failed["tree_integrity"]
                self.assertIsInstance(integrity, dict)
                self.assertEqual(integrity, {"version": 1, "scope": "parsed_tree", "status": "invalid",
                    "rejected_subtrees": 1, "reasons": {reason: 1}})
                self.assertEqual(self.source(failed)["tree_integrity"], integrity)
                self.assertEqual(failed["segment_calls"], 0)
                self.assertNotEqual(failed["observation_id"], resumed["observation_id"])
                self.assertEqual(self.source(resumed)["read_status"], "available")
                self.assertEqual(resumed["tree_integrity"]["status"], "valid")
                self.assertTrue(resumed["use_points"])

    def test_all_invalid_is_not_merely_an_empty_but_valid_tree(self):
        frame = self.frame("integrity_all_invalid")
        self.assertEqual(self.source(frame)["read_status"], "capture_failed")
        self.assertEqual(frame["tree_integrity"]["status"], "invalid")

    def test_snapshot_exceptions_are_failures_with_attempted_source(self):
        for mode in ("snapshot", "combined", "screenshot"):
            with self.subTest(mode=mode):
                frame = self.frame(f"{mode}_throw")
                self.assertIsNone(frame["exception_name"], "inner snapshot failure remains contained")
                self.assertTrue(frame["snapshot_failure"])
                self.assertTrue(frame["hierarchy_unread"])
                self.assertEqual(frame["node_count"], 0)
                self.contract(frame, mode, "failed", "capture_failed")

    def test_snapshot_nil_and_empty_are_unavailable_not_failed(self):
        for mode in ("snapshot", "combined", "screenshot"):
            for kind in ("nil", "empty"):
                with self.subTest(mode=mode, kind=kind):
                    frame = self.frame(f"{mode}_{kind}")
                    self.assertIsNone(frame["snapshot_failure"])
                    self.assertTrue(frame["snapshot_acquired"])
                    self.assertEqual(frame["node_count"], 0)
                    self.contract(frame, mode, "unavailable", "parsed_empty")

    def test_available_hierarchy_and_fresh_node_origins(self):
        for mode in ("snapshot", "combined", "screenshot"):
            with self.subTest(mode=mode):
                frame = self.frame(f"{mode}_static")
                self.assertGreater(frame["node_count"], 0)
                self.contract(frame, mode, "available", "available", origin=frame["observation_id"])

    def test_outside_empty_nodes_preserve_available_hierarchy(self):
        for mode in ("snapshot", "combined", "screenshot"):
            with self.subTest(mode=mode):
                frame = self.frame(f"{mode}_outside")
                self.assertEqual(frame["source"], "snapshot-outside")
                self.assertGreater(frame["snapshot_node_count"], 0)
                self.assertEqual(frame["node_count"], 0)
                self.contract(frame, mode, "available", "parsed_empty")

    def test_outer_screenshot_exception_rethrows_original_and_logs_empty(self):
        for mode in ("snapshot", "combined", "screenshot"):
            with self.subTest(mode=mode):
                frame = self.frame(f"{mode}_screenshot_throw")
                self.assertEqual(frame["exception_name"], "CaptureScreenshotFailure")
                self.assertTrue(frame["same_injected_exception"])
                # Combined mode reads the AX snapshot first and only takes the (lazy) screenshot when needed,
                # so the snapshot is already acquired when the screenshot throws.
                combined = mode == "combined"
                self.assertEqual(bool(frame["snapshot_acquired"]), combined)
                self.assertEqual(frame["node_count"], 0)
                self.contract(frame, mode, "available" if combined else "not_attempted", "capture_failed")

    def test_stub_nil_empty_unparsable_and_valid(self):
        for kind, status in (("nil", "tree_unavailable"), ("empty", "tree_empty"),
                             ("unparsable", "capture_failed"), ("valid", "available")):
            with self.subTest(kind=kind):
                frame = self.frame(f"stub_{kind}")
                self.assertEqual(frame["tree_calls"], 1)
                self.assertEqual(frame["snapshot_calls"], 0)
                self.assertIsNone(frame["exception_name"])
                origin = frame["observation_id"] if kind == "valid" else None
                self.contract(frame, "stub", "not_attempted", status, origin=origin)

    def test_stub_parse_exception_is_rethrown_and_not_a_readable_tree(self):
        frame = self.frame("stub_parse_throw")
        self.assertIsNotNone(frame["exception_name"])
        self.assertEqual(frame["node_count"], 0)
        self.contract(frame, "stub", "not_attempted", "capture_failed")

    def test_cache_keeps_old_origin_across_new_capture_ids(self):
        frames = self.rows["cache_budget"]
        self.assertEqual(len({f["observation_id"] for f in frames}), len(frames))
        first = frames[0]
        self.assertEqual([f["segment_calls"] for f in frames[:4]], [1, 1, 1, 1])
        for index, frame in enumerate(frames[:4]):
            with self.subTest(capture=index):
                self.contract(frame, "combined", "available", "available", reused=index > 0,
                              origin=first["observation_id"])

    def test_cache_marker_and_origin_are_emitted_by_real_capture(self):
        first, second = self.rows["cache_budget"][:2]
        self.assertNotEqual(first["observation_id"], second["observation_id"])
        self.assertEqual(second["segment_calls"], 1, "second capture actually reused pixels")
        event = self.source(second)
        self.assertIn("nodes_reused", event)
        self.assertIs(event["nodes_reused"], True)
        self.assertIn("node_origin_observation_id", event)
        self.assertEqual(event["node_origin_observation_id"], first["observation_id"])

    def test_fourth_reuse_attempt_resegments_and_starts_new_origin(self):
        frames = self.rows["cache_budget"]
        self.assertEqual([f["segment_calls"] for f in frames], [1, 1, 1, 1, 2, 2])
        self.assertEqual([f["snapshot_calls"] for f in frames], list(range(1, 7)))
        self.contract(frames[4], "combined", "available", "available", origin=frames[4]["observation_id"])
        self.contract(frames[5], "combined", "available", "available", reused=True,
                      origin=frames[4]["observation_id"])

    def test_discard_cache_requires_new_segmentation_and_origin(self):
        first, reused, fresh = self.rows["cache_discard"]
        self.assertEqual([f["segment_calls"] for f in (first, reused, fresh)], [1, 1, 2])
        self.contract(reused, "combined", "available", "available", reused=True, origin=first["observation_id"])
        self.contract(fresh, "combined", "available", "available", origin=fresh["observation_id"])

    def test_reuse_with_unknown_origin_emits_null_not_a_new_origin(self):
        first, second = self.rows["cache_unknown_origin"]
        self.assertNotEqual(first["observation_id"], second["observation_id"])
        self.assertEqual(second["segment_calls"], 1)
        self.assertGreater(second["node_count"], 0)
        self.contract(second, "combined", "available", "available", reused=True, origin=None)

    def test_cache_cannot_mask_failed_or_unavailable_snapshot(self):
        for kind in ("throw", "nil", "empty"):
            with self.subTest(kind=kind):
                first, failed, resumed = self.rows[f"cache_then_{kind}"]
                self.assertEqual([f["segment_calls"] for f in (first, failed, resumed)], [1, 1, 1])
                self.assertEqual(failed["node_count"], 0)
                self.contract(failed, "combined", "failed" if kind == "throw" else "unavailable",
                              "capture_failed" if kind == "throw" else "parsed_empty")
                self.contract(resumed, "combined", "available", "available", reused=True,
                              origin=first["observation_id"])

    def test_screenshot_mode_does_not_inherit_combined_cache_semantics(self):
        first, second = self.rows["screenshot_fresh"]
        self.assertNotEqual(first["observation_id"], second["observation_id"])
        self.assertEqual([first["segment_calls"], second["segment_calls"]], [1, 2])
        for frame in (first, second):
            self.contract(frame, "screenshot", "available", "available", origin=frame["observation_id"])

    def test_existing_actual_source_semantics_are_preserved(self):
        # This control also runs green on the pre-fix candidate. It guards
        # against fixing attribution by rewriting the strategy's actual source.
        for mode in ("snapshot", "combined", "screenshot"):
            for kind in ("throw", "nil", "empty", "screenshot_throw"):
                with self.subTest(mode=mode, kind=kind):
                    self.assertEqual(self.frame(f"{mode}_{kind}")["source"], "unknown")
            self.assertEqual(self.frame(f"{mode}_static")["source"], "snapshot" if mode == "snapshot" else "screenshot")
            self.assertEqual(self.frame(f"{mode}_outside")["source"], "snapshot-outside")
        for kind in ("nil", "empty", "unparsable", "valid", "parse_throw"):
            self.assertEqual(self.frame(f"stub_{kind}")["source"], "stub")


if __name__ == "__main__":
    unittest.main()
