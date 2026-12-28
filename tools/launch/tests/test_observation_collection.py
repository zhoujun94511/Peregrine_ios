"""Offline collection boundaries and result integrity; never builds or contacts a device."""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import types
import unittest
from unittest import mock

LAUNCH = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(LAUNCH))
spec = importlib.util.spec_from_file_location("collection_core", LAUNCH / "core.py")
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)
FIRST = "peregrine-observations.jsonl"
SECOND = "peregrine-observations-0002.jsonl"
MANIFEST = "peregrine-observations.manifest.json"
TRACE_ENV = "PEREGRINE_OBSERVATION_TRACE"
SIMULATOR = "11111111-1111-1111-1111-111111111111"


def write_trace(root, *, multipart=True, complete=True, gap=False, segment_count=2):
    def row(sequence, kind, payload):
        return dict(sequence=sequence, trace_version=2, task_id="task", run_id="run", kind=kind,
                    uptime=sequence, payload=payload)
    header = dict(trace_version=2, taskID="task", payload_codec="previous_payload_v1")
    if multipart:
        header.update(storage_version=1, segment_manifest=MANIFEST)
    total = max(4, segment_count + 1) if multipart else 4
    rows = [row(1, "trace_header", header)]
    rows.extend(row(index, "gap" if gap and index == 3 else "clock", {"site": "fixture"})
                for index in range(2, total))
    rows.append(row(total, "trace_end", dict(trace_version=2, complete=complete, rejected_records=0)))
    names = [FIRST] + ["peregrine-observations-%04d.jsonl" % index for index in range(2, segment_count + 1)]
    parts = [(name, rows[index * total // segment_count:(index + 1) * total // segment_count])
             for index, name in enumerate(names)] if multipart else [(FIRST, rows)]
    segments = []
    for name, records in parts:
        data = b"".join((json.dumps(record) + "\n").encode() for record in records)
        (root / name).write_bytes(data)
        segments.append(dict(name=name, bytes=len(data), records=len(records),
                             first_sequence=records[0]["sequence"], last_sequence=records[-1]["sequence"],
                             sha256=hashlib.sha256(data).hexdigest()))
    manifest = dict(trace_storage_version=1, task_id="task", run_id="run", complete=complete,
                    records=len(rows), segments=segments)
    if multipart:
        (root / MANIFEST).write_text(json.dumps(manifest))
    return manifest


class CollectionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.container = self.root / "container"
        self.data = self.container / "tmp"
        self.data.mkdir(parents=True)
        self.out = self.root / "out"
        self.calls = []
        self.fetch_errors = {}
        # Any unexpected process boundary fails immediately.
        self.stack = contextlib.ExitStack()
        self.addCleanup(self.stack.close)
        self.stack.enter_context(mock.patch("subprocess.run", side_effect=AssertionError("real process")))
        self.stack.enter_context(mock.patch("subprocess.Popen", side_effect=AssertionError("real process")))

    def pull(self, backend, *, previous=False, requested=False):
        def remote(source, destination, directory=False):
            self.assertTrue(source.startswith("tmp/"), source)
            relative = source.removeprefix("tmp/")
            self.calls.append(relative)
            origin = self.data / relative
            if not origin.is_file():
                return False
            target = Path(destination)
            if directory:
                target = target / origin.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(origin, target)
            return True

        def command(args, timeout, **kwargs):
            if "simctl" in args:
                return 0, str(self.container), ""
            self.assertIn("devicectl", args)
            source = args[args.index("--source") + 1]
            # Directory-wide pulls violate manifest-first bounded acquisition.
            self.assertNotEqual(source, "tmp")
            if source.removeprefix("tmp/") in self.fetch_errors:
                return 1, "", self.fetch_errors[source.removeprefix("tmp/")]
            ok = remote(source, args[args.index("--destination") + 1])
            return (0, "", "") if ok else (1, "", "not found")

        def go(args, timeout, udid):
            source = next(item.split("=", 1)[1] for item in args if item.startswith("--srcPath="))
            target = next(item.split("=", 1)[1] for item in args if item.startswith("--dstPath="))
            if source.removeprefix("/tmp/") in self.fetch_errors:
                raise RuntimeError(self.fetch_errors[source.removeprefix("/tmp/")])
            if not remote(source.lstrip("/"), target, True):
                raise RuntimeError("not found")
            return ""

        with mock.patch.object(core, "is_simulator", return_value=backend == "simulator"), \
             mock.patch.object(core, "backend", return_value=backend), \
             mock.patch.object(core, "run_command", side_effect=command), \
             mock.patch.object(core, "go_ios_run", side_effect=go):
            kwargs = dict(trace_requested=True) if requested else {}
            return core.pull_device_files("fixture", "", str(self.out), previous, **kwargs)

    def reset(self, previous=False):
        shutil.rmtree(self.data)
        self.data.mkdir()
        data = self.data / "peregrine-previous" if previous else self.data
        data.mkdir(exist_ok=True)
        (data / "peregrine-events.jsonl").write_text("event\n")
        (data / "peregrine-coverage.txt").write_text("coverage\n")
        self.calls.clear()
        return data

    def test_all_backends_collect_every_declared_segment_and_previous_run(self):
        for backend in ("simulator", "goios", "xcode"):
            for previous in (False, True):
                for count in (2, 8):
                    with self.subTest(backend=backend, previous=previous, segments=count):
                        data = self.reset(previous)
                        manifest = write_trace(data, segment_count=count)
                        (data / "peregrine-observations-0009.jsonl").write_text("unknown")
                        copied, missing = self.pull(backend, previous=previous)
                        self.assertIn(MANIFEST, copied)
                        for segment in manifest["segments"]:
                            self.assertIn(segment["name"], copied)
                            self.assertNotIn(segment["name"], missing)
                            self.assertEqual((self.out / segment["name"]).read_bytes(), (data / segment["name"]).read_bytes())
                        self.assertFalse((self.out / "peregrine-observations-0009.jsonl").exists())
                        if backend != "simulator":
                            prefix = "peregrine-previous/" if previous else ""
                            self.assertEqual(self.calls[0], prefix + MANIFEST)

    def test_missing_tampered_incomplete_gap_and_bad_manifest_are_collection_errors(self):
        for backend in ("simulator", "goios", "xcode"):
            for fault in ("missing", "missing_first", "tampered", "oversized_segment", "incomplete", "gap", "bad_json", "missing_manifest"):
                with self.subTest(backend=backend, fault=fault):
                    data = self.reset()
                    write_trace(data, complete=fault != "incomplete", gap=fault == "gap")
                    if fault == "missing":
                        (data / SECOND).unlink()
                    elif fault == "missing_first":
                        (data / FIRST).unlink()
                    elif fault == "tampered":
                        content = (data / SECOND).read_bytes().replace(b"fixture", b"changed")
                        (data / SECOND).write_bytes(content)
                    elif fault == "oversized_segment":
                        (data / SECOND).write_bytes((data / SECOND).read_bytes() + b"\n")
                    elif fault == "bad_json":
                        (data / MANIFEST).write_text("{")
                    elif fault == "missing_manifest":
                        (data / MANIFEST).unlink()
                    with self.assertRaisesRegex(RuntimeError, "(?i)observation|trace"):
                        self.pull(backend)
                    self.assertTrue((self.out / "peregrine-events.jsonl").is_file())

    def test_unsafe_or_overbudget_metadata_never_fetches_declared_segments(self):
        for backend in ("simulator", "goios", "xcode"):
            for fault in ("../escape", "/absolute", "peregrine-observations-0009.jsonl", "bytes", "count", "manifest_size"):
                with self.subTest(backend=backend, fault=fault):
                    data = self.reset()
                    manifest = write_trace(data)
                    if fault == "bytes":
                        manifest["segments"][0]["bytes"] = 32 * 1024 * 1024 + 1
                    elif fault == "count":
                        manifest["segments"] *= 5
                    elif fault != "manifest_size":
                        manifest["segments"][1]["name"] = fault
                    (data / MANIFEST).write_text(" " * (256 * 1024 + 1) if fault == "manifest_size" else json.dumps(manifest))
                    with self.assertRaisesRegex(RuntimeError, "(?i)observation|trace"):
                        self.pull(backend)
                    self.assertFalse(any(Path(name).name in (FIRST, SECOND) for name in self.calls))

    def test_coredevice_missing_file_node_is_an_absent_optional_trace(self):
        absent = ("ERROR: Failed to retrieve the file node for tmp/%s "
                  "(com.apple.dt.CoreDeviceError error 7000 (0x1B58))")
        for backend in ("xcode", "goios"):
            with self.subTest(backend=backend):
                self.reset()
                self.fetch_errors[MANIFEST] = absent % MANIFEST
                self.fetch_errors[FIRST] = absent % FIRST
                copied, missing = self.pull(backend)
                self.assertIn("peregrine-events.jsonl", copied)
                self.assertNotIn(MANIFEST, copied + missing)
                self.assertNotIn(FIRST, copied + missing)
                self.fetch_errors[MANIFEST] = "ERROR: The device connection was lost (error 7000)"
                with self.assertRaisesRegex(RuntimeError, "connection was lost"):
                    self.pull(backend)

    def test_trace_disabled_missing_requested_and_legacy_behavior(self):
        for backend in ("simulator", "goios", "xcode"):
            with self.subTest(backend=backend):
                data = self.reset()
                copied, missing = self.pull(backend)
                self.assertNotIn(FIRST, copied + missing)
                self.assertNotIn(MANIFEST, copied + missing)
                with self.assertRaisesRegex(RuntimeError, "(?i)missing|缺"):
                    self.pull(backend, requested=True)
                write_trace(data, multipart=False)
                copied, _ = self.pull(backend, requested=True)
                self.assertIn(FIRST, copied)
                # Existing traces are checked even without an explicit request.
                write_trace(data, multipart=False, gap=True)
                with self.assertRaises(RuntimeError):
                    self.pull(backend)

    def test_previous_destination_files_cannot_mask_missing_source_segments(self):
        for backend in ("simulator", "goios", "xcode"):
            with self.subTest(backend=backend):
                data = self.reset()
                write_trace(data)
                self.pull(backend)
                unknown = self.out / "peregrine-observations-0009.jsonl"
                unknown.write_text("unowned evidence")
                (data / SECOND).unlink()
                with self.assertRaises(RuntimeError):
                    self.pull(backend)
                self.assertFalse((self.out / SECOND).exists())
                self.assertEqual(unknown.read_text(), "unowned evidence")

    def test_complete_validation_stream_is_consumed_once(self):
        import observation_trace
        for multipart in (False, True):
            data = self.reset()
            write_trace(data, multipart=multipart)
            with mock.patch.object(observation_trace, "read_records", wraps=observation_trace.read_records) as read:
                self.pull("simulator")
            self.assertEqual(read.call_count, 1)

    def test_manifest_access_failure_cannot_fall_back_to_legacy(self):
        for backend in ("goios", "xcode"):
            with self.subTest(backend=backend):
                data = self.reset()
                write_trace(data, multipart=False)
                self.fetch_errors[MANIFEST] = "permission denied"
                with self.assertRaisesRegex(RuntimeError, "permission denied"):
                    self.pull(backend)

    def test_symlinked_trace_files_are_collection_errors(self):
        for name in (MANIFEST, FIRST, SECOND):
            with self.subTest(name=name):
                data = self.reset()
                write_trace(data)
                saved = data / "untrusted"
                (data / name).rename(saved)
                (data / name).symlink_to(saved)
                with self.assertRaisesRegex(RuntimeError, "symlink"):
                    self.pull("simulator")


# Reuse the existing fully isolated entry-point setup, without inheriting its tests.
spec = importlib.util.spec_from_file_location("collection_lifecycle", LAUNCH / "tests/test_launch_lifecycle.py")
lifecycle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lifecycle)


class EntryPointTests(unittest.TestCase):
    setUp = lifecycle.LaunchLifecycleTests.setUp
    manifest = lifecycle.LaunchLifecycleTests.manifest

    def prepare_trace(self, **kwargs):
        data = self.directory / "container/tmp"
        data.mkdir(parents=True)
        (data / "peregrine-events.jsonl").write_text("event\n")
        (data / "peregrine-coverage.txt").write_text("coverage\n")
        write_trace(data, multipart=False, **kwargs)
        self.core.run_command = mock.Mock(return_value=(0, str(data.parent), ""))

    def run_cli(self, env):
        args = self.cli.build_parser().parse_args(["run", "--udid", SIMULATOR, "--bundle-id", "example.test",
                                                   "--no-stub-check", *env])
        def stream(command, environment, *args):
            self.launched_environment = dict(environment)
            return 0

        with mock.patch.object(self.cli, "check_installed"), mock.patch.object(self.cli, "signing_team", return_value=""), \
             mock.patch.object(self.cli, "new_stamp", return_value=lifecycle.STAMP), \
             mock.patch.object(self.cli, "test_command", return_value=["offline-test"]), \
             mock.patch.object(self.cli, "stream", side_effect=stream), contextlib.redirect_stdout(io.StringIO()):
            return self.cli.cmd_run(args)

    def test_cli_xctest_zero_plus_incomplete_trace_is_evidence_error(self):
        self.prepare_trace(complete=False)
        self.assertEqual(self.run_cli([]), self.core.EVIDENCE_INCOMPLETE_EXIT)
        status = self.manifest()
        self.assertEqual(status["test_exit_code"], 0)
        self.assertEqual(status["outcome"], "incomplete")
        self.assertIn("trace", " ".join(status["errors"]).lower())

    def test_cli_freezes_effective_trace_request_from_extra_and_shell_environment(self):
        for shell, extra, expected in (("0", ["--env", TRACE_ENV + "=1"], True),
                                       ("1", ["--env", TRACE_ENV + "=0"], False), ("1", [], True)):
            with self.subTest(shell=shell, extra=extra), mock.patch.dict(os.environ, {TRACE_ENV: shell}), \
                 mock.patch.object(self.cli, "pull_device_files", return_value=(lifecycle.DEVICE_RESULTS, [])) as pull:
                self.run_cli(extra)
                self.assertEqual(pull.call_args.kwargs.get("trace_requested", False), expected)
                self.assertEqual(self.launched_environment["TEST_RUNNER_" + TRACE_ENV], "1" if expected else "0")

    def test_cli_requested_but_absent_trace_is_evidence_error(self):
        self.prepare_trace()
        (self.directory / "container/tmp" / FIRST).unlink()
        self.assertEqual(self.run_cli(["--env", TRACE_ENV + "=1"]), self.core.EVIDENCE_INCOMPLETE_EXIT)
        self.assertEqual(self.manifest()["test_exit_code"], 0)

    def test_server_normal_and_resume_collection_keep_xctest_exit_separate(self):
        self.prepare_trace(complete=False)
        session = self.session
        crash = dict(udid=SIMULATOR, bundleId="example.test", since="100", until="101",
                     out=self.paths["crash"], deviceOut=self.paths["device"], traceRequested=True)
        for resume in (False, True):
            with self.subTest(resume=resume):
                session.prefs = dict(udid=SIMULATOR, bundleId="example.test", stamp=lifecycle.STAMP, test="explore",
                                     collected=False, shots="off", since="100", until="101", logPath=str(self.log),
                                     testExitCode=0, outcome="passed", traceRequested=True)
                session.exit_code = 0
                if resume:
                    session._collect_when_done(None, str(self.log), crash)
                else:
                    with mock.patch.object(self.server.os, "read", return_value=b""), mock.patch.object(self.server.os, "close"):
                        session._read_output(123, str(self.log), None, crash, "offline test\n")
                self.assertEqual(session.status()["exitCode"], self.core.EVIDENCE_INCOMPLETE_EXIT)
                self.assertEqual(self.manifest()["test_exit_code"], 0)
                self.assertEqual(session.status()["testExitCode"], 0)

    def test_server_spawn_and_resume_persist_trace_request(self):
        session = self.session
        proc = types.SimpleNamespace(pid=123456789)
        with mock.patch.dict(os.environ, {TRACE_ENV: "1"}), \
             mock.patch.object(self.server, "test_command", return_value=["offline-test"]), \
             mock.patch.object(self.server, "spawn_output", return_value=(proc, 123)), \
             mock.patch.object(self.server.threading, "Thread"):
            session._spawn(SIMULATOR, "example.test", 1, 300, 0, "", "explore", 0, "", "off")
        self.assertIs(session.prefs.get("traceRequested"), True)
        self.assertIs(self.server.load_state().get("traceRequested"), True)
        session._collect_when_done = mock.Mock()
        with mock.patch.object(self.server.threading, "Thread", side_effect=lambda target, **kw: types.SimpleNamespace(start=target)):
            session._start_collect_thread(None)
        self.assertIs(session._collect_when_done.call_args.args[2].get("traceRequested"), True)


if __name__ == "__main__":
    unittest.main()
