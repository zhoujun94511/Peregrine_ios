"""Offline white-box tests for bounded multipart transport; never build or use a device."""
import contextlib
import copy
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "segmented_trace", Path(__file__).resolve().parents[1] / "observation_trace.py")
trace = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trace)

FIRST = "peregrine-observations.jsonl"
MANIFEST = "peregrine-observations.manifest.json"


def name(index):
    return FIRST if index == 1 else f"peregrine-observations-{index:04d}.jsonl"


def record(kind, payload, sequence):
    return dict(trace_version=1, task_id="task-a", sequence=sequence,
                kind=kind, uptime=100, payload=payload)


def fixture(complete=True):
    frame = {"complete": True, "observationID": "frame-a", "nodes": ["tree" * 500]}
    snapshot = dict(frame, observationID="snapshot-a", sourceObservationID="frame-a")
    payloads = [
        ("trace_header", {"trace_version": 1, "taskID": "task-a"}),
        ("frame", {"frame": frame, "snapshot": snapshot}),
        ("gate_input", {"frame": frame, "snapshot": snapshot, "call_id": "gate-1"}),
        ("gate_output", {"call_id": "gate-1", "decision": {"action": 1, "operate": {"act": "BACK"}}}),
        ("execution_input", {"frame": frame, "snapshot": snapshot, "execution_id": "exec-1",
                             "call_id": "gate-1", "protected": True, "operate": {"act": "BACK"}}),
        ("execution_snapshot", {"snapshot": snapshot, "execution_id": "exec-1", "optional": None}),
        ("execution_result", {"execution_id": "exec-1", "result": 0, "result_name": "success"}),
        ("trace_end", {"trace_version": 1, "complete": complete, "rejected_records": 0}),
    ]
    return [record(kind, payload, i) for i, (kind, payload) in enumerate(payloads, 1)]


def compact(rows, storage=True):
    sources, result = {}, []
    for row in rows:
        wire, pending = trace.compact_record(row, sources, "run-a")
        sources.update(pending)
        result.append(wire)
    if storage:
        result[0]["payload"].update(storage_version=1, segment_manifest=MANIFEST)
    return result


def publish(directory, groups, complete=True):
    """Produce independently hashed wire bytes, with no production writer involved."""
    segments = []
    for index, rows in enumerate(groups, 1):
        data = b"".join(trace.encoded(row) + b"\n" for row in rows)
        (directory / name(index)).write_bytes(data)
        segments.append(dict(name=name(index), bytes=len(data), records=len(rows),
                             first_sequence=rows[0]["sequence"], last_sequence=rows[-1]["sequence"],
                             sha256=hashlib.sha256(data).hexdigest()))
    manifest = dict(trace_storage_version=1, task_id="task-a", run_id="run-a", complete=complete,
                    records=sum(segment["records"] for segment in segments), segments=segments)
    save_manifest(directory, manifest)
    return manifest


def save_manifest(directory, manifest):
    (directory / MANIFEST).write_bytes(trace.encoded(manifest))


def platform_os_without_flags(missing, opener=None):
    """Simulate optional os constants locally; do not change the host platform."""
    values = dict(O_RDONLY=os.O_RDONLY, open=opener or os.open, fstat=os.fstat,
                  fdopen=os.fdopen, close=os.close)
    for flag in ("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK", "O_BINARY"):
        if flag not in missing and hasattr(os, flag):
            values[flag] = getattr(os, flag)
    return SimpleNamespace(**values)


class TraceSegmentTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.path = self.directory / FIRST
        self.wire = compact(fixture())
        self.groups = [self.wire[:3], self.wire[3:5], self.wire[5:6], self.wire[6:]]
        self.manifest = publish(self.directory, self.groups)

    def reject(self):
        # All structural checks belong to the adapter itself, even without require_complete.
        with self.assertRaises((trace.TraceError, ValueError, OSError)):
            list(trace.read_records(self.path))

    def reject_metadata(self, manifest):
        save_manifest(self.directory, manifest)
        with self.assertRaises(trace.TraceError):
            trace.load_manifest(self.directory / MANIFEST)

    def test_manifest_api_validates_only_metadata_without_requiring_segments(self):
        for descriptor in self.manifest["segments"]:
            (self.directory / descriptor["name"]).unlink()
        self.assertEqual(trace.load_manifest(self.directory / MANIFEST), self.manifest)

    def test_lossless_gate_and_execution_pairs_and_recent_inline_across_boundaries(self):
        self.assertEqual(self.wire[4]["payload_references"],
                         {key: {"run_id": "run-a", "sequence": 2} for key in ("frame", "snapshot")})
        decoded = list(trace.read_records(self.path))
        self.assertEqual(decoded, fixture())
        self.assertEqual(trace.require_complete(iter(decoded)), len(decoded))
        self.assertEqual(set(decoded[0]["payload"]), {"trace_version", "taskID"})

    def test_one_segment_with_manifest_is_valid(self):
        publish(self.directory, [self.wire])
        self.assertEqual(list(trace.read_records(self.path)), fixture())

    def test_latest_inline_overwrites_slot_but_references_do_not(self):
        rows = fixture()
        rows[4]["payload"]["frame"] = dict(rows[1]["payload"]["frame"], observationID="frame-b")
        rows[5]["payload"]["frame"] = rows[4]["payload"]["frame"]
        wire = compact(rows)
        self.assertEqual(wire[5]["payload_references"]["frame"]["sequence"], 5)
        publish(self.directory, [wire[:3], wire[3:5], wire[5:]])
        self.assertEqual(list(trace.read_records(self.path)), rows)
        for source in (2, 3, 6):
            with self.subTest(source=source):
                bad = copy.deepcopy(wire)
                bad[5]["payload_references"]["frame"]["sequence"] = source
                publish(self.directory, [bad[:3], bad[3:5], bad[5:]])
                self.reject()

    def test_false_false_is_structurally_valid_but_never_complete(self):
        wire = compact(fixture(False))
        publish(self.directory, [wire[:4], wire[4:]], complete=False)
        self.assertEqual(list(trace.read_records(self.path)), fixture(False))
        with self.assertRaisesRegex(trace.TraceError, "incomplete_footer"):
            trace.require_complete(trace.read_records(self.path))

    def test_manifest_footer_complete_must_be_identical_booleans(self):
        for manifest_complete, footer_complete in ((False, True), (True, False), (True, 1),
                                                    (False, 0), (False, None), (True, "true")):
            with self.subTest(manifest=manifest_complete, footer=footer_complete):
                wire = copy.deepcopy(self.wire)
                wire[-1]["payload"]["complete"] = footer_complete
                publish(self.directory, [wire[:4], wire[4:]], manifest_complete)
                self.reject()

    def test_missing_manifest_missing_segment_and_truncated_tail_rejected(self):
        (self.directory / MANIFEST).unlink()
        self.reject()
        publish(self.directory, self.groups)
        (self.directory / name(2)).unlink()
        self.reject()
        publish(self.directory, self.groups)
        tail = self.directory / name(4)
        tail.write_bytes(tail.read_bytes()[:-1])
        self.reject()

    def test_rehashed_partial_record_missing_footer_and_record_after_footer_rejected(self):
        for groups in ([self.wire[:4], self.wire[4:-1]], [self.wire, [self.wire[-1]]]):
            publish(self.directory, groups)
            self.reject()
        manifest = publish(self.directory, self.groups)
        tail = self.directory / name(4)
        tail.write_bytes(tail.read_bytes()[:-1])
        manifest["segments"][-1].update(bytes=tail.stat().st_size,
                                        sha256=hashlib.sha256(tail.read_bytes()).hexdigest())
        save_manifest(self.directory, manifest)
        self.reject()

    def test_digest_byte_count_and_actual_record_count_checked_before_exhaustion(self):
        for field, value in (("sha256", "0" * 64), ("bytes", self.manifest["segments"][1]["bytes"] + 1)):
            with self.subTest(field=field):
                manifest = copy.deepcopy(self.manifest)
                manifest["segments"][1][field] = value
                save_manifest(self.directory, manifest)
                self.reject()
        # Metadata is internally consistent; the actual segment has fewer rows.
        manifest = copy.deepcopy(self.manifest)
        segment = self.directory / name(2)
        data = trace.encoded(self.wire[3]) + b"\n"
        segment.write_bytes(data)
        manifest["segments"][1].update(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
        save_manifest(self.directory, manifest)
        self.reject()

    def test_metadata_and_wire_sequence_order_and_identity_must_agree(self):
        mutations = (
            lambda rows: rows[3].update(sequence=3),
            lambda rows: rows[3].update(task_id="other-task"),
            lambda rows: rows[3].update(run_id="other-run"),
            lambda rows: rows[0].update(task_id="other-task"),
            lambda rows: rows[0]["payload"].update(taskID="other-task"),
            lambda rows: rows[0].update(run_id="other-run"),
        )
        for mutate in mutations:
            with self.subTest(mutate=mutate):
                rows = copy.deepcopy(self.wire)
                mutate(rows)
                publish(self.directory, [rows[:3], rows[3:5], rows[5:]])
                self.reject()
        publish(self.directory, [self.wire[:3], self.wire[5:], self.wire[3:5]])
        self.reject()
        for key in ("task_id", "run_id"):
            manifest = copy.deepcopy(self.manifest)
            manifest[key] = "other-identity"
            publish(self.directory, self.groups)
            save_manifest(self.directory, manifest)
            self.reject()

    def test_header_storage_declaration_is_exact_v2_only_and_not_redundant(self):
        mutations = (
            lambda rows: rows[0]["payload"].pop("storage_version"),
            lambda rows: rows[0]["payload"].pop("segment_manifest"),
            lambda rows: rows[0]["payload"].update(storage_version=True),
            lambda rows: rows[0]["payload"].update(storage_version=2),
            lambda rows: rows[0]["payload"].update(segment_manifest="../" + MANIFEST),
            lambda rows: rows[1]["payload"].update(segment_manifest=MANIFEST),
        )
        for mutate in mutations:
            with self.subTest(mutate=mutate):
                rows = copy.deepcopy(self.wire)
                mutate(rows)
                publish(self.directory, [rows])
                self.reject()
        for rows in (fixture(), compact(fixture(), storage=False)):
            publish(self.directory, [rows])  # A manifest alongside an undeclared legacy header is ambiguous.
            self.reject()
        legacy = fixture()
        legacy[0]["payload"].update(storage_version=1, segment_manifest=MANIFEST)
        publish(self.directory, [legacy])
        self.reject()
        (self.directory / MANIFEST).unlink()
        self.reject()

    def test_nonfirst_segment_is_not_an_alternative_entry_point(self):
        with self.assertRaises(trace.TraceError):
            list(trace.read_records(self.directory / name(2)))

    def test_renamed_multipart_header_cannot_bypass_manifest_validation(self):
        renamed = self.directory / "renamed.jsonl"
        renamed.write_bytes(b"".join(trace.encoded(row) + b"\n" for row in self.wire))
        output = self.directory / "renamed-expanded.jsonl"
        # Noncanonical names must not consult a sibling manifest at all. The
        # storage declaration itself must still reject this renamed input.
        with patch.object(trace, "manifest_present", side_effect=AssertionError("unexpected manifest lookup")):
            with self.assertRaisesRegex(trace.TraceError, "missing_or_redundant_manifest"):
                list(trace.read_records(renamed))
            status, report = self.cli(output, input_path=renamed)
        self.assertEqual(status, 1, report)
        self.assertEqual(report["error"], "missing_or_redundant_manifest")
        self.assertFalse(output.exists())

    def test_legacy_v1_v2_without_storage_or_manifest_unchanged(self):
        (self.directory / MANIFEST).unlink()
        for rows in (fixture(), compact(fixture(), storage=False)):
            self.path.write_bytes(b"".join(trace.encoded(row) + b"\n" for row in rows))
            self.assertEqual(list(trace.read_records(self.path)), fixture())

    def test_manifest_and_segment_symlinks_refused_even_with_valid_targets(self):
        manifest_path = self.directory / MANIFEST
        backup = self.directory / "manifest-backup.json"
        manifest_path.rename(backup)
        manifest_path.symlink_to(backup)
        with self.assertRaises((trace.TraceError, OSError)):
            trace.load_manifest(manifest_path)
        self.reject()
        manifest_path.unlink()
        backup.rename(manifest_path)
        for segment in (self.path, self.directory / name(2)):
            with self.subTest(segment=segment.name):
                backup = segment.with_suffix(".backup")
                segment.rename(backup)
                segment.symlink_to(backup)
                self.reject()
                segment.unlink()
                backup.rename(segment)
        # The legacy entry point must enforce the same file-type restriction.
        manifest_path.unlink()
        data = b"".join(trace.encoded(row) + b"\n" for row in fixture())
        backup = self.directory / "legacy.jsonl"
        backup.write_bytes(data)
        self.path.unlink()
        self.path.symlink_to(backup)
        self.reject()

    def test_dangling_manifest_symlink_is_damage_even_for_legacy_header(self):
        manifest_path = self.directory / MANIFEST
        manifest_path.unlink()
        manifest_path.symlink_to(self.directory / "missing-manifest.json")
        self.assertTrue(os.path.lexists(manifest_path))
        self.assertFalse(manifest_path.exists())
        self.path.write_bytes(b"".join(trace.encoded(row) + b"\n" for row in fixture()))
        self.reject()
        with self.assertRaises((trace.TraceError, OSError)):
            trace.load_manifest(manifest_path)
        output = self.directory / "expanded.jsonl"
        status, report = self.cli(output)
        self.assertEqual(status, 1, report)
        self.assertFalse(output.exists())

    def test_manifest_and_segment_directories_refused(self):
        manifest_path = self.directory / MANIFEST
        manifest_path.unlink()
        manifest_path.mkdir()
        with self.assertRaises((trace.TraceError, OSError)):
            trace.load_manifest(manifest_path)
        self.reject()
        manifest_path.rmdir()
        save_manifest(self.directory, self.manifest)
        for segment in (self.path, self.directory / name(2)):
            with self.subTest(segment=segment.name):
                backup = segment.with_suffix(".backup")
                segment.rename(backup)
                segment.mkdir()
                self.reject()
                segment.rmdir()
                backup.rename(segment)
        manifest_path.unlink()
        self.path.unlink()
        self.path.mkdir()
        self.reject()

    @unittest.skipUnless(hasattr(os, "mkfifo"), "requires POSIX FIFOs")
    def test_fifo_manifest_segments_and_legacy_fail_without_blocking(self):
        child = (
            "import importlib.util, pathlib, sys\n"
            "spec = importlib.util.spec_from_file_location('trace', sys.argv[1])\n"
            "trace = importlib.util.module_from_spec(spec); spec.loader.exec_module(trace)\n"
            "try:\n"
            "    if sys.argv[2] == 'manifest': trace.load_manifest(pathlib.Path(sys.argv[3]))\n"
            "    else: list(trace.read_records(pathlib.Path(sys.argv[3])))\n"
            "except (ValueError, OSError): sys.exit(0)\n"
            "sys.exit(7)\n"
        )
        for target_name, mode, legacy in ((MANIFEST, "manifest", False), (MANIFEST, "records", False),
                                          (FIRST, "records", False), (name(2), "records", False),
                                          (FIRST, "records", True)):
            with self.subTest(target=target_name, mode=mode, legacy=legacy), tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp)
                publish(directory, self.groups)
                if legacy:
                    (directory / MANIFEST).unlink()
                target = directory / target_name
                target.unlink()
                os.mkfifo(target)
                # A regression fails this test by timeout instead of hanging the whole suite.
                result = subprocess.run([sys.executable, "-B", "-c", child, SPEC.origin, mode,
                                         str(target if mode == "manifest" else directory / FIRST)],
                                        capture_output=True, timeout=3)
                self.assertEqual(result.returncode, 0, result.stderr.decode())

    @unittest.skipUnless(hasattr(os, "O_NOFOLLOW") and hasattr(os, "O_NONBLOCK"),
                         "requires POSIX no-follow and nonblocking flags")
    def test_no_follow_open_prevents_symlink_swap_after_presence_check(self):
        manifest_path = self.directory / MANIFEST
        backup = self.directory / "manifest-backup.json"
        backup.write_bytes(manifest_path.read_bytes())
        real_open = os.open

        def swap(path, flags, *args, **kwargs):
            self.assertEqual(Path(path), manifest_path)
            self.assertTrue(flags & os.O_NOFOLLOW)
            self.assertTrue(flags & os.O_NONBLOCK)
            manifest_path.unlink()
            manifest_path.symlink_to(backup)
            return real_open(path, flags, *args, **kwargs)

        with patch("os.open", side_effect=swap), self.assertRaises((trace.TraceError, OSError)):
            trace.load_manifest(manifest_path)

    @unittest.skipUnless(hasattr(os, "mkfifo") and hasattr(os, "O_NONBLOCK"),
                         "requires POSIX FIFOs and nonblocking flag")
    def test_descriptor_regular_check_rejects_fifo_swap_without_blocking(self):
        manifest_path = self.directory / MANIFEST
        real_open = os.open

        def swap(path, flags, *args, **kwargs):
            self.assertEqual(Path(path), manifest_path)
            self.assertTrue(flags & os.O_NONBLOCK)  # Assert before opening the FIFO.
            manifest_path.unlink()
            os.mkfifo(manifest_path)
            return real_open(path, flags, *args, **kwargs)

        with patch("os.open", side_effect=swap), self.assertRaises(trace.TraceError):
            trace.load_manifest(manifest_path)

    def test_optional_flags_missing_individually_or_together_still_read_regular_files(self):
        optional = ("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK", "O_BINARY")
        for missing in [(flag,) for flag in optional] + [optional]:
            with self.subTest(missing=missing), patch.object(trace, "os", platform_os_without_flags(missing)):
                self.assertEqual(trace.load_manifest(self.directory / MANIFEST), self.manifest)
                self.assertEqual(list(trace.read_records(self.path)), fixture())
        (self.directory / MANIFEST).unlink()
        self.path.write_bytes(b"".join(trace.encoded(row) + b"\n" for row in fixture()))
        with patch.object(trace, "os", platform_os_without_flags(optional)):
            self.assertEqual(list(trace.read_records(self.path)), fixture())

    def test_optional_flags_binary_mode_is_forwarded_when_available(self):
        binary_flag = 1 << 29  # Strip this simulated Windows flag before calling the host OS.
        calls = []

        def binary_open(path, flags):
            calls.append(flags)
            self.assertTrue(flags & binary_flag)
            return os.open(path, flags & ~binary_flag)

        simulated = platform_os_without_flags(("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK"), binary_open)
        simulated.O_BINARY = binary_flag
        with patch.object(trace, "os", simulated):
            self.assertEqual(trace.load_manifest(self.directory / MANIFEST), self.manifest)
        self.assertEqual(len(calls), 1)

    def test_optional_flags_absent_nonregular_paths_rejected_before_open(self):
        manifest_path = self.directory / MANIFEST
        data = manifest_path.read_bytes()
        backup = self.directory / "manifest-backup.json"
        backup.write_bytes(data)
        kinds = ["symlink", "dangling_symlink", "directory"]
        if hasattr(os, "mkfifo"):
            kinds.append("fifo")
        for kind in kinds:
            with self.subTest(kind=kind):
                manifest_path.unlink()
                if kind == "directory":
                    manifest_path.mkdir()
                elif kind == "fifo":
                    os.mkfifo(manifest_path)
                else:
                    manifest_path.symlink_to(backup if kind == "symlink" else self.directory / "missing.json")

                def forbidden_open(*args, **kwargs):
                    self.fail("nonregular path reached os.open without optional flags")

                simulated = platform_os_without_flags(("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK"), forbidden_open)
                with patch.object(trace, "os", simulated):
                    with self.assertRaises(trace.TraceError):
                        trace.load_manifest(manifest_path)
                    with self.assertRaises(trace.TraceError):
                        list(trace.read_records(self.path))
                if kind == "directory":
                    manifest_path.rmdir()
                else:
                    manifest_path.unlink()
                manifest_path.write_bytes(data)

    def test_optional_flags_absent_fstat_identity_rejects_regular_file_replacement(self):
        manifest_path = self.directory / MANIFEST
        backup = self.directory / "original-manifest.json"
        data = manifest_path.read_bytes()
        descriptors = []

        def swap(path, flags):
            manifest_path.rename(backup)  # Keep the original inode alive.
            manifest_path.write_bytes(data)
            descriptor = os.open(path, flags)
            descriptors.append(descriptor)
            return descriptor

        simulated = platform_os_without_flags(("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK"), swap)
        with patch.object(trace, "os", simulated), self.assertRaisesRegex(trace.TraceError, "identity"):
            trace.load_manifest(manifest_path)
        self.assertEqual(len(descriptors), 1)
        with self.assertRaises(OSError):
            os.fstat(descriptors[0])

    def test_optional_flags_absent_post_open_lstat_rejects_link_to_original_inode(self):
        manifest_path = self.directory / MANIFEST
        backup = self.directory / "original-manifest.json"
        descriptors = []

        def swap(path, flags):
            manifest_path.rename(backup)
            manifest_path.symlink_to(backup)
            descriptor = os.open(path, flags)  # fstat still matches the pre-open inode.
            descriptors.append(descriptor)
            return descriptor

        simulated = platform_os_without_flags(("O_CLOEXEC", "O_NOFOLLOW", "O_NONBLOCK"), swap)
        with patch.object(trace, "os", simulated), self.assertRaises(trace.TraceError):
            trace.load_manifest(manifest_path)
        self.assertEqual(len(descriptors), 1)
        with self.assertRaises(OSError):
            os.fstat(descriptors[0])

    def test_manifest_read_is_bounded_by_descriptor_stat_and_rejects_size_changes(self):
        manifest_path = self.directory / MANIFEST
        data = manifest_path.read_bytes() + b" " * 8
        real_fstat = os.fstat
        for grow in (False, True):
            with self.subTest(grow=grow):
                manifest_path.write_bytes(data)

                def change_after_stat(descriptor):
                    status = real_fstat(descriptor)
                    manifest_path.write_bytes(data + b" " if grow else data[:-1])
                    return status

                with patch("os.fstat", side_effect=change_after_stat), self.assertRaises(trace.TraceError):
                    trace.load_manifest(manifest_path)

    def test_manifest_exact_fields_and_boolean_integer_types(self):
        for level, fields in ((None, list(self.manifest)), (0, list(self.manifest["segments"][0]))):
            for field in fields + ["unexpected"]:
                with self.subTest(level=level, field=field):
                    manifest = copy.deepcopy(self.manifest)
                    target = manifest if level is None else manifest["segments"][level]
                    if field == "unexpected":
                        target[field] = 1
                    else:
                        target.pop(field)
                    self.reject_metadata(manifest)
        for field in ("trace_storage_version", "records", "complete"):
            for value in (None, "1", [], {}, 1.0, -1, True if field != "complete" else 1):
                manifest = copy.deepcopy(self.manifest)
                manifest[field] = value
                self.reject_metadata(manifest)
        for field in ("bytes", "records", "first_sequence", "last_sequence"):
            for value in (None, True, 1.0, -1, 0, 2**63):
                manifest = copy.deepcopy(self.manifest)
                manifest["segments"][0][field] = value
                self.reject_metadata(manifest)

    def test_manifest_task_run_and_sha256_validation(self):
        for field, values in (("task_id", (None, "", 3, "x" * 32769)),
                              ("run_id", (None, "", 3, "x" * 129, "😀" * 65))):
            for value in values:
                manifest = copy.deepcopy(self.manifest)
                manifest[field] = value
                self.reject_metadata(manifest)
        for digest in (None, "", "a" * 63, "a" * 65, "g" * 64, "A" * 64, "a" * 64 + "\n"):
            manifest = copy.deepcopy(self.manifest)
            manifest["segments"][0]["sha256"] = digest
            self.reject_metadata(manifest)

    def test_manifest_fixed_names_order_ranges_and_global_count(self):
        for bad_name in ("../" + FIRST, "/tmp/" + FIRST, "trace.jsonl", name(2), "peregrine-observations-0001.jsonl"):
            manifest = copy.deepcopy(self.manifest)
            manifest["segments"][0]["name"] = bad_name
            self.reject_metadata(manifest)
        mutations = (
            lambda m: m.update(segments=[]), lambda m: m.update(segments={}),
            lambda m: m["segments"].reverse(),
            lambda m: m["segments"][1].update(first_sequence=3),
            lambda m: m["segments"][0].update(last_sequence=2),
            lambda m: m.update(records=m["records"] + 1),
            lambda m: m["segments"][1].update(name=name(3)),
        )
        for mutate in mutations:
            manifest = copy.deepcopy(self.manifest)
            mutate(manifest)
            self.reject_metadata(manifest)

    def test_metadata_allows_exact_eight_segment_total_budgets_and_refuses_overflow(self):
        manifest = copy.deepcopy(self.manifest)
        manifest["segments"] = [dict(name=name(i), bytes=32 * 1024 * 1024, records=20000,
                                     first_sequence=(i - 1) * 20000 + 1, last_sequence=i * 20000,
                                     sha256="a" * 64) for i in range(1, 9)]
        manifest["records"] = 160000
        save_manifest(self.directory, manifest)
        self.assertEqual(trace.load_manifest(self.directory / MANIFEST), manifest)
        for mutate in (lambda m: m["segments"].append(dict(m["segments"][-1], name=name(9))),
                       lambda m: m["segments"][0].update(bytes=32 * 1024 * 1024 + 1),
                       lambda m: m["segments"][0].update(records=20001),
                       lambda m: m.update(records=160001)):
            bad = copy.deepcopy(manifest)
            mutate(bad)
            self.reject_metadata(bad)

    def test_manifest_256kib_and_duplicate_json_keys(self):
        path = self.directory / MANIFEST
        data = trace.encoded(self.manifest)
        path.write_bytes(data + b" " * (256 * 1024 - len(data)))
        self.assertEqual(trace.load_manifest(path), self.manifest)
        with path.open("ab") as stream:
            stream.write(b" ")
        with self.assertRaisesRegex(trace.TraceError, "manifest.*budget"):
            trace.load_manifest(path)
        path.write_bytes(data[:-1] + b',"complete":true}')
        with self.assertRaisesRegex(trace.TraceError, "duplicate_json_key"):
            trace.load_manifest(path)
        for data in (b"[]", b"null", b"{}", b"{", b""):
            path.write_bytes(data)
            with self.assertRaises(ValueError):
                trace.load_manifest(path)

    def test_actual_segment_and_legacy_byte_budgets(self):
        with self.path.open("r+b") as stream:
            stream.truncate(32 * 1024 * 1024 + 1)
        self.reject()
        (self.directory / MANIFEST).unlink()
        self.reject()

    def test_record_limit_and_default_decoder_are_not_relaxed(self):
        decoder = trace.Decoder()
        decoder.decode(self.wire[0])
        decoder.sequence = 20000  # Exercise the normal decoder boundary without 20k repeated calls.
        with self.assertRaisesRegex(trace.TraceError, "sequence_or_count_budget"):
            decoder.decode(dict(self.wire[3], sequence=20001))
        rows = copy.deepcopy(self.wire)
        rows[3]["payload"]["padding"] = ["x" * 32768] * 65
        publish(self.directory, [rows])
        self.reject()

    def test_file_adapter_reads_160000_records_with_independent_20000_segment_limit(self):
        groups = []
        for i in range(8):
            rows = [dict(self.wire[3], sequence=n) for n in range(i * 20000 + 1, (i + 1) * 20000 + 1)]
            groups.append(rows)
        groups[0][0] = self.wire[0]
        groups[-1][-1] = dict(self.wire[-1], sequence=160000)
        publish(self.directory, groups)
        self.assertEqual(trace.require_complete(trace.read_records(self.path)), 160000)
        # Same records in one segment cannot borrow unused capacity from another.
        groups = [groups[0] + [dict(self.wire[-1], sequence=20001)]]
        manifest = publish(self.directory, groups)
        manifest["records"] = 20000
        manifest["segments"][0].update(records=20000, last_sequence=20000)
        save_manifest(self.directory, manifest)
        self.reject()
        # An undeclared single file keeps the old 20k cap even when byte-small.
        (self.directory / MANIFEST).unlink()
        groups[0][0] = compact(fixture(), storage=False)[0]
        self.path.write_bytes(b"".join(trace.encoded(row) + b"\n" for row in groups[0]))
        self.reject()

    def cli(self, output, input_path=None):
        report = io.StringIO()
        input_path = self.path if input_path is None else input_path
        arguments = [SPEC.origin, str(input_path)]
        if output is not None:
            arguments.extend(["--output", str(output)])
        with patch.object(sys, "argv", arguments), contextlib.redirect_stdout(report):
            status = trace.main()
        return status, json.loads(report.getvalue())

    def test_cli_multipart_expands_exactly_and_reports_legacy_output_budgets(self):
        output = self.directory / "expanded.jsonl"
        status, report = self.cli(output)
        self.assertEqual(status, 0, report)
        self.assertEqual([json.loads(line) for line in output.read_bytes().splitlines()], fixture())
        self.assertEqual(report["expanded_output_byte_limit"], 32 * 1024 * 1024)
        self.assertEqual(report["expanded_output_record_limit"], 20000)
        # The expanded legacy file remains usable beside its source manifest.
        self.assertEqual(list(trace.read_records(output)), fixture())
        self.assertEqual(trace.require_complete(trace.read_records(output)), len(self.wire))

    def test_cli_multipart_20000_exportable_but_20001_refused_without_output(self):
        for count in (20000, 20001):
            with self.subTest(count=count):
                rows = [dict(self.wire[3], kind="event", payload={"event_type": "capacity_fixture"}, sequence=n)
                        for n in range(1, count + 1)]
                rows[0] = self.wire[0]
                rows[-1] = dict(self.wire[-1], sequence=count)
                groups = [rows] if count == 20000 else [rows[:20000], rows[20000:]]
                manifest = publish(self.directory, groups)
                self.assertLess(sum(segment["bytes"] for segment in manifest["segments"]), trace.FILE_LIMIT)
                self.assertEqual(trace.require_complete(trace.read_records(self.path)), count)
                output = self.directory / f"expanded-{count}.jsonl"
                status, report = self.cli(output)
                if count == 20000:
                    self.assertEqual(status, 0, report)
                    self.assertEqual(trace.require_complete(trace.read_records(output)), count)
                else:
                    self.assertEqual(status, 1, report)
                    self.assertEqual(report["error"], "expanded_output_count_budget")
                    self.assertIn("native --replay", report["hint"])
                    self.assertFalse(output.exists())
                    # Validation without export retains the multipart count budget.
                    status, report = self.cli(None)
                    self.assertEqual(status, 0, report)
                    self.assertEqual(report["records"], count)

    def test_cli_multipart_expansion_over_32mib_refused_but_original_readable(self):
        value = {"complete": True, "nodes": ["x" * 32700] * 30}
        rows = [fixture()[0]] + [record("frame", {"frame": value}, n) for n in range(2, 38)]
        rows.append(dict(fixture()[-1], sequence=38))
        normalized_bytes = sum(len(trace.encoded(row)) + 1 for row in rows)
        self.assertGreater(normalized_bytes, 32 * 1024 * 1024)
        self.assertLess(normalized_bytes, 256 * 1024 * 1024)
        wire = compact(rows)
        manifest = publish(self.directory, [wire[:20], wire[20:]])
        self.assertLess(sum(segment["bytes"] for segment in manifest["segments"]), trace.FILE_LIMIT)
        self.assertEqual(trace.require_complete(trace.read_records(self.path)), len(rows))
        output = self.directory / "expanded-too-large.jsonl"
        status, report = self.cli(output)
        self.assertEqual(status, 1, report)
        self.assertEqual(report["error"], "expanded_output_size_budget")
        self.assertIn("native --replay", report["hint"])
        self.assertFalse(output.exists())

    def test_nonfixed_legacy_ignores_sibling_manifest_and_keeps_32mib_output_budget(self):
        legacy = self.directory / "legacy.jsonl"
        data = b"".join(trace.encoded(row) + b"\n" for row in compact(fixture(), storage=False))
        legacy.write_bytes(data)
        output = self.directory / "legacy-expanded.jsonl"
        limited_output = self.directory / "legacy-over-budget.jsonl"
        with patch.object(trace, "manifest_present", side_effect=AssertionError("unexpected manifest lookup")):
            self.assertEqual(list(trace.read_records(legacy)), fixture())
            status, report = self.cli(output, input_path=legacy)
            self.assertEqual(status, 0, report)
            self.assertEqual(report["expanded_output_byte_limit"], 32 * 1024 * 1024)
            self.assertEqual(list(trace.read_records(output)), fixture())
            # Wire fits this scaled legacy budget; reference expansion does not.
            with patch.object(trace, "FILE_LIMIT", len(data) + 1):
                status, report = self.cli(limited_output, input_path=legacy)
            self.assertEqual(status, 1, report)
            self.assertEqual(report["error"], "expanded_output_size_budget")
            self.assertFalse(limited_output.exists())

    def test_cli_expansion_budget_and_late_validation_leave_no_output(self):
        output = self.directory / "expanded.jsonl"
        # Model a compression bomb at a small bounded budget: wire fits, expansion does not.
        wire_bytes = sum(segment["bytes"] for segment in self.manifest["segments"])
        with patch.object(trace, "FILE_LIMIT", wire_bytes + 1):
            status, report = self.cli(output)
        self.assertEqual(status, 1, report)
        self.assertIn("expanded", report["error"])
        self.assertFalse(output.exists())
        self.manifest["segments"][-1]["sha256"] = "0" * 64
        save_manifest(self.directory, self.manifest)
        status, report = self.cli(output)
        self.assertEqual(status, 1, report)
        self.assertFalse(output.exists())

    def test_cli_legacy_expansion_keeps_old_output_budget(self):
        (self.directory / MANIFEST).unlink()
        rows = compact(fixture(), storage=False)
        data = b"".join(trace.encoded(row) + b"\n" for row in rows)
        self.path.write_bytes(data)
        output = self.directory / "expanded.jsonl"
        with patch.object(trace, "FILE_LIMIT", len(data) + 1):
            status, report = self.cli(output)
        self.assertEqual(status, 1, report)
        self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
