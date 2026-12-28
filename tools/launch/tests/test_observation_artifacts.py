"""Diagnostic traces survive result collection without making normal runs incomplete."""
import importlib.util
import json
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

LAUNCH = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(LAUNCH))
spec = importlib.util.spec_from_file_location("observation_artifact_core", LAUNCH / "core.py")
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)


def legacy_trace():
    rows = [dict(trace_version=1, task_id="task", sequence=1, kind="trace_header", uptime=0,
                 payload={"trace_version": 1, "taskID": "task"}),
            dict(trace_version=1, task_id="task", sequence=2, kind="trace_end", uptime=1,
                 payload={"trace_version": 1, "complete": True, "rejected_records": 0})]
    return "".join(json.dumps(row) + "\n" for row in rows)


class ObservationArtifactTests(unittest.TestCase):
    def test_simulator_optional_trace_is_copied_when_present(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            data = root / "container/tmp"
            data.mkdir(parents=True)
            (data / "peregrine-events.jsonl").write_text("event\n")
            (data / "peregrine-observations.jsonl").write_text(legacy_trace())
            with mock.patch.object(core, "is_simulator", return_value=True), mock.patch.object(
                core, "run_command", return_value=(0, str(root / "container"), "")
            ):
                copied, missing = core.pull_device_files("fixture", "", str(root / "out"))
            self.assertIn("peregrine-observations.jsonl", copied)
            self.assertNotIn("peregrine-observations.jsonl", missing)
            self.assertEqual((root / "out/peregrine-observations.jsonl").read_text(), legacy_trace())

    def test_normal_run_does_not_warn_about_disabled_trace(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            data = root / "container/tmp"
            data.mkdir(parents=True)
            (data / "peregrine-events.jsonl").write_text("event\n")
            with mock.patch.object(core, "is_simulator", return_value=True), mock.patch.object(
                core, "run_command", return_value=(0, str(root / "container"), "")
            ):
                copied, missing = core.pull_device_files("fixture", "", str(root / "out"))
            self.assertEqual(copied, ["peregrine-events.jsonl"])
            self.assertNotIn("peregrine-observations.jsonl", missing)
            self.assertIn("peregrine-coverage.txt", missing)

    def test_previous_trace_is_collected_from_previous_run(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            data = root / "container/tmp/peregrine-previous"
            data.mkdir(parents=True)
            (data / "peregrine-events.jsonl").write_text("previous\n")
            (data / "peregrine-observations.jsonl").write_text(legacy_trace())
            with mock.patch.object(core, "is_simulator", return_value=True), mock.patch.object(
                core, "run_command", return_value=(0, str(root / "container"), "")
            ):
                copied, missing = core.pull_device_files("fixture", "", str(root / "out"), previous=True)
            self.assertIn("peregrine-observations.jsonl", copied)
            self.assertEqual((root / "out/peregrine-observations.jsonl").read_text(), legacy_trace())
            self.assertNotIn("peregrine-observations.jsonl", missing)

    def test_run_file_archive_uses_exact_trace_whitelist_and_keeps_unknown_previous_files(self):
        source = (LAUNCH.parents[1] / "Peregrine/peregrine-runner/record/PGRunFiles.m").read_text()
        self.assertIn('@"peregrine-observations.manifest.json"', source)
        for index in range(2, 9):
            self.assertIn('@"peregrine-observations-%04d.jsonl"' % index, source)
        self.assertNotIn('removeItemAtPath:previous ', source)
        self.assertNotIn('contentsOfDirectoryAtPath:', source)
