"""Offline lifecycle regressions; also runnable against an immutable source directory.

PEREGRINE_LIFECYCLE_SOURCE selects tools/launch from the frozen before snapshot.
Every device/process/network boundary is blocked unless a test supplies a fake.
"""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import pathlib
import socket
import signal
import subprocess
import sys
import tempfile
import threading
import types
import unittest
import zipfile
from unittest import mock


ROOT = pathlib.Path(__file__).resolve().parents[3]
SOURCE = pathlib.Path(os.environ.get("PEREGRINE_LIFECYCLE_SOURCE", ROOT / "tools/launch"))
UDID = "00000001-0000000000000001"
SIMULATOR = "11111111-1111-1111-1111-111111111111"
BUNDLE = "example.test"
STAMP = "20261102-120000"
DEVICE_RESULTS = ["peregrine-events.jsonl", "peregrine-coverage.txt"]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class LaunchLifecycleTests(unittest.TestCase):
    def setUp(self):
        artifacts = os.environ.get("PEREGRINE_LIFECYCLE_ARTIFACTS")
        if artifacts:
            pathlib.Path(artifacts).mkdir(parents=True, exist_ok=True)
            self.directory = pathlib.Path(tempfile.mkdtemp(prefix=self._testMethodName + "-", dir=artifacts))
        else:
            temporary = tempfile.TemporaryDirectory(prefix="peregrine-lifecycle-")
            self.addCleanup(temporary.cleanup)
            self.directory = pathlib.Path(temporary.name)
        self.stack = contextlib.ExitStack()
        self.addCleanup(self.stack.close)
        for target in ("subprocess.run", "subprocess.Popen", "socket.socket", "os.kill", "os.killpg"):
            if target == "os.killpg" and not hasattr(os, "killpg"):
                continue
            self.stack.enter_context(mock.patch(target, side_effect=AssertionError("external boundary: " + target)))
        models = load("lifecycle_models", SOURCE / "models.py")
        with mock.patch.dict(sys.modules, {"models": models}):
            self.core = load("lifecycle_core", SOURCE / "core.py")
        self.core.RUN_DIR = str(self.directory / "logs")
        self.core.ROUNDS_DIR = str(self.directory / "rounds")
        self.core.run_command = mock.Mock(side_effect=AssertionError("unexpected device command"))
        with mock.patch.dict(sys.modules, {"core": self.core}):
            perf = load("lifecycle_perf", SOURCE / "perf.py")
            with mock.patch.dict(sys.modules, {"perf": perf}):
                self.cli = load("lifecycle_cli", SOURCE / "cli.py")
                self.server = load("lifecycle_server", SOURCE / "server.py")
                self.runtest = load("lifecycle_runtest", SOURCE / "runtest.py")
        self.stack.enter_context(mock.patch.object(self.server, "backend", return_value="xcode"))
        self.session = self.server.RUNNER
        self.paths = self.core.run_paths(STAMP)
        self.log = pathlib.Path(self.paths["log"])
        self.log.write_text("test output\n", encoding="utf-8")

    def report(self, code, status="passed", cases=True):
        output = [json.dumps([{"TestCases": [{"ClassName": "PeregrineRunner", "MethodName": "testPeregrine",
                                              "Status": status, "Duration": 1000000000}]}])] if cases else []
        text = io.StringIO()
        with contextlib.redirect_stdout(text):
            result = self.runtest.report(output, code)
        return result, text.getvalue()

    def test_goios_nonzero_cannot_be_overridden_by_passed_case(self):
        for code in (1, 65):
            with self.subTest(code=code):
                result, output = self.report(code)
                self.assertEqual(result, code)
                self.assertNotIn("TEST SUCCEEDED", output)

    def test_goios_signal_cannot_be_overridden_by_passed_case(self):
        for code in (-2, -15):
            with self.subTest(code=code):
                result, output = self.report(code)
                self.assertEqual(result, 128 - code)
                self.assertIn("TEST INTERRUPTED", output)
                self.assertNotIn("TEST SUCCEEDED", output)

    def test_goios_existing_success_failure_and_empty_defenses(self):
        self.assertEqual(self.report(0)[0], 0)
        self.assertEqual(self.report(0, status="failed")[0], 65)
        self.assertEqual(self.report(0, cases=False)[0], 65)
        self.assertEqual(self.report(-2, cases=False)[0], 130)

    def test_goios_wrapper_signal_is_interrupted_even_if_child_returns_zero(self):
        for signum in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signum=signum):
                handlers = {}
                proc = mock.Mock(returncode=0)
                proc.stdout = io.StringIO(json.dumps([{"TestCases": [{"Status": "passed"}]}]) + "\n")
                proc.poll.side_effect = lambda: (handlers[signum](signum, None), 0)[1]
                with mock.patch.object(self.runtest, "prepare", return_value="offline-go"), \
                     mock.patch.object(self.runtest.subprocess, "Popen", return_value=proc), \
                     mock.patch.object(self.runtest.signal, "signal", side_effect=lambda sig, fn: handlers.update({sig: fn})), \
                     mock.patch.object(sys, "argv", ["runtest.py", "--udid", UDID]), \
                     contextlib.redirect_stdout(io.StringIO()) as output:
                    result = self.runtest.main()
                self.assertEqual(result, 128 + signum)
                self.assertNotIn("TEST SUCCEEDED", output.getvalue())

    def start(self):
        return self.session.start(UDID, BUNDLE, 1, 300, 1234)

    def fake_spawn(self, *_args):
        self.session.proc = mock.Mock(pid=123456789)
        self.session.proc.poll.return_value = None
        self.session.exit_code = None
        self.session.prefs = {"collected": False, "test": "explore", "stamp": STAMP}

    def prepare_start(self):
        self.stack.enter_context(mock.patch.object(self.server, "list_apps", return_value=[{"bundleId": BUNDLE}]))
        self.stack.enter_context(mock.patch.object(self.server, "signing_team", return_value=""))
        return self.stack.enter_context(mock.patch.object(self.session, "_spawn", side_effect=self.fake_spawn))

    def run_blocked_preparation(self, operation, while_blocked):
        entered, release = threading.Event(), threading.Event()
        errors = []

        def block(*_args):
            entered.set()
            if not release.wait(3):
                raise AssertionError("preparation test timed out")
            return (1234, "") if operation == "start" else {"usable": True}

        def run():
            try:
                self.start() if operation == "start" else self.session.check_stub(UDID, BUNDLE, 1234)
            except BaseException as exc:
                errors.append(exc)

        name = "stub_preflight" if operation == "start" else "probe_stub"
        with mock.patch.object(self.server, name, side_effect=block):
            worker = threading.Thread(target=run)
            worker.start()
            try:
                self.assertTrue(entered.wait(3))
                while_blocked()
            finally:
                release.set()
                worker.join(3)
            self.assertFalse(worker.is_alive())
        return errors

    def test_start_reserves_all_preflight_against_start_and_probe(self):
        spawn = self.prepare_start()
        rejected = []

        def second_requests():
            # An attempted second request must be rejected before its device side effects.
            with mock.patch.object(self.server, "stub_preflight", return_value=(1234, "")) as preflight, \
                 mock.patch.object(self.server, "probe_stub", return_value={}) as probe:
                for action in (self.start, lambda: self.session.check_stub(UDID, BUNDLE, 1234)):
                    try:
                        action()
                    except RuntimeError:
                        rejected.append(True)
                    else:
                        rejected.append(False)
                self.assertEqual((preflight.call_count, probe.call_count), (0, 0))

        errors = self.run_blocked_preparation("start", second_requests)
        self.assertEqual(rejected, [True, True])
        self.assertEqual(errors, [])
        self.assertEqual(spawn.call_count, 1)

    def test_probe_reserves_device_against_start(self):
        self.prepare_start()

        def second_request():
            with mock.patch.object(self.server, "stub_preflight", return_value=(1234, "")) as preflight:
                with self.assertRaises(RuntimeError):
                    self.start()
                preflight.assert_not_called()

        self.assertEqual(self.run_blocked_preparation("probe", second_request), [])

    def test_preparing_status_is_busy_and_stop_cancels_spawn(self):
        spawn = self.prepare_start()

        def cancel():
            self.assertTrue(self.session.status()["running"])
            self.session.stop()

        errors = self.run_blocked_preparation("start", cancel)
        self.assertEqual(len(errors), 1)
        self.assertIsInstance(errors[0], RuntimeError)
        spawn.assert_not_called()
        self.assertFalse(self.session.status()["running"])

    def test_preflight_exception_releases_reservation(self):
        spawn = self.prepare_start()
        with mock.patch.object(self.server, "stub_preflight", side_effect=RuntimeError("preflight failed")):
            with self.assertRaisesRegex(RuntimeError, "preflight failed"):
                self.start()
        with mock.patch.object(self.server, "stub_preflight", return_value=(1234, "")):
            self.start()
        self.assertEqual(spawn.call_count, 1)

    def test_stale_collected_flag_without_a_run_does_not_lock_status(self):
        self.session.prefs = {
            "collected": False,
            "test": "explore",
            "stamp": "",
            "udid": "",
            "bundleId": "",
            "logPath": "",
            "pid": 0,
        }
        status = self.session.status()
        self.assertFalse(status["collecting"])
        self.assertFalse(status["running"])
        self.session._ensure_idle_locked()

        self.session.prefs = {
            "udid": UDID,
            "bundleId": BUNDLE,
            "stamp": STAMP,
            "test": "explore",
            "collected": False,
        }
        self.assertTrue(self.session.status()["collecting"])
        with self.assertRaisesRegex(RuntimeError, "收集"):
            self.session._ensure_idle_locked()

    def test_exited_process_still_blocks_until_output_and_collection_finish(self):
        self.prepare_start()
        self.session.proc = mock.Mock()
        self.session.proc.poll.return_value = 0
        self.session.exit_code = None
        self.session.prefs = {"collected": False, "test": "explore", "stamp": STAMP}
        with mock.patch.object(self.server, "stub_preflight", return_value=(1234, "")) as preflight:
            with self.assertRaises(RuntimeError):
                self.start()
            preflight.assert_not_called()

    def write_events(self, events):
        path = pathlib.Path(self.paths["device"]) / "peregrine-events.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(event) + "\n" for event in events), encoding="utf-8")
        return path

    def terminal_events(self, reason="paywall_exit_exhausted"):
        return [dict(event_type="task_start", task_id="current", result=BUNDLE, timestamp="1970-01-01T00:01:40Z"),
                dict(event_type="task_end", task_id="current", result=reason, end_reason=reason, timestamp="1970-01-01T00:01:41Z")]

    def cli_run(self, *, pull=None, collector=0, test_code=0, no_collect=False, shots="off", udid=UDID, events=None):
        args = self.cli.build_parser().parse_args(["run", "--udid", udid, "--bundle-id", BUNDLE,
                                                  "--no-stub-check", "--shots", shots, "--export"] +
                                                 (["--no-collect"] if no_collect else []))
        def stream(*_args):
            self.log.write_text("test exit %s\n" % test_code)
            return test_code
        def collect_command(*_args, **_kwargs):
            return ["offline-collect"]
        def acquire(*_args, **_kwargs):
            if isinstance(pull, BaseException):
                raise pull
            if events is not None:
                self.write_events(events)
            return pull or (DEVICE_RESULTS, [])
        puller = mock.Mock(side_effect=acquire)
        completed = types.SimpleNamespace(returncode=collector, stdout="original collector diagnostic\n")
        with mock.patch.object(self.cli, "resolve_udid", return_value=udid), \
             mock.patch.object(self.cli, "check_installed"), mock.patch.object(self.cli, "signing_team", return_value=""), \
             mock.patch.object(self.cli, "prune_runs", return_value=0), mock.patch.object(self.cli, "new_stamp", return_value=STAMP), \
             mock.patch.object(self.cli, "test_command", return_value=["offline-test"]), \
             mock.patch.object(self.cli, "stream", side_effect=stream), \
             mock.patch.object(self.cli, "pull_device_files", puller), \
             mock.patch.object(self.cli, "collect_command", side_effect=collect_command), \
             mock.patch.object(self.cli.subprocess, "run", side_effect=collector if isinstance(collector, BaseException) else None,
                               return_value=completed) as collect, contextlib.redirect_stdout(io.StringIO()) as output:
            result = self.cli.cmd_run(args)
        return result, output.getvalue(), puller.call_count, collect.call_count

    def manifest(self):
        path = self.log.parent / "run-status.json"
        self.assertTrue(path.is_file(), "run-status.json is missing")
        return json.loads(path.read_text(encoding="utf-8"))

    def test_cli_pull_failure_is_non_success_but_logs_export(self):
        result, output, _, _ = self.cli_run(pull=RuntimeError("original pull failure"))
        self.assertNotEqual(result, 0)
        self.assertIn("original pull failure", self.log.read_text())
        self.assertIn("evidence incomplete", self.log.read_text())
        self.assertIn("export success", output)
        self.assertEqual(self.manifest()["evidence"], "incomplete")

    def test_cli_collector_nonzero_and_timeout_are_incomplete(self):
        for failure in (1, subprocess.TimeoutExpired("collector", 600)):
            with self.subTest(failure=str(failure)):
                result, _, _, _ = self.cli_run(collector=failure)
                self.assertNotEqual(result, 0)
                self.assertIn("evidence incomplete", self.log.read_text())
                self.assertEqual(self.manifest()["evidence"], "incomplete")

    def test_cli_missing_required_result_is_incomplete(self):
        result, _, _, _ = self.cli_run(pull=(["peregrine-coverage.txt"], ["peregrine-events.jsonl"]))
        self.assertNotEqual(result, 0)
        self.assertIn("peregrine-events.jsonl", " ".join(self.manifest()["errors"]))

    def test_cli_optional_results_off_and_shots_fallback(self):
        for shots, copied in (("off", DEVICE_RESULTS), ("all", DEVICE_RESULTS + ["peregrine-shots"])):
            with self.subTest(shots=shots):
                result, _, _, _ = self.cli_run(pull=(copied, ["peregrine-applet.txt", "peregrine-shots.zip"]), shots=shots)
                self.assertEqual(result, 0)

    def test_cli_requested_shots_missing_is_incomplete(self):
        result, _, _, _ = self.cli_run(pull=(DEVICE_RESULTS, ["peregrine-shots.zip"]), shots="all")
        self.assertNotEqual(result, 0)

    def test_cli_preserves_test_failure_when_evidence_also_fails(self):
        result, _, _, _ = self.cli_run(test_code=65, pull=RuntimeError("pull failed"))
        self.assertEqual(result, 65)
        self.assertEqual(self.manifest()["test_exit_code"], 65)
        self.assertEqual(self.manifest()["evidence"], "incomplete")

    def test_cli_no_collect_remains_intentional_and_exports_note(self):
        result, _, pulled, collected = self.cli_run(no_collect=True)
        self.assertEqual((result, pulled, collected), (0, 0, 0))
        self.assertEqual(self.manifest()["evidence"], "skipped")
        self.assertIn("--no-collect", self.log.read_text())

    def test_cli_status_write_failure_preserves_logs_and_export(self):
        with mock.patch.object(self.cli, "write_run_status", side_effect=OSError("status write denied"), create=True):
            result, output, _, _ = self.cli_run()
        self.assertNotEqual(result, 0)
        self.assertIn("status write denied", self.log.read_text())
        self.assertIn("export success", output)

    def test_simulator_does_not_require_system_crash_collection(self):
        result, _, pulled, collected = self.cli_run(udid=SIMULATOR)
        self.assertEqual((result, pulled, collected), (0, 1, 0))

    def web_collect(self, *, resume=False, pull_error=False, collector=0, test_code=0, adopted=False, events=None):
        s = self.session
        s.exit_code = None
        s.prefs = {"udid": UDID, "bundleId": BUNDLE, "stamp": STAMP, "test": "explore", "collected": False,
                   "since": "100", "until": "101", "shots": "off", "logPath": str(self.log)}
        proc = self.server._AdoptedProcess(123456789) if adopted else mock.Mock(pid=123456789)
        if not adopted:
            proc.poll.return_value = proc.wait.return_value = test_code
        s.proc = proc
        crash = dict(udid=UDID, bundleId=BUNDLE, since="100", until="101", out=self.paths["crash"], deviceOut=self.paths["device"])
        def acquire(*_args, **_kwargs):
            if pull_error:
                raise RuntimeError("original web pull failure")
            if events is not None:
                self.write_events(events)
            return DEVICE_RESULTS, []
        with mock.patch.object(self.server.os, "read", return_value=b""), mock.patch.object(self.server.os, "close"), \
             mock.patch.object(self.server.os, "kill", side_effect=ProcessLookupError), \
             mock.patch.object(self.server, "pull_device_files", side_effect=acquire), \
             mock.patch.object(self.server.subprocess, "run", return_value=types.SimpleNamespace(returncode=collector, stdout="original web collector diagnostic\n")):
            if resume:
                s._collect_when_done(proc, str(self.log), crash)
            else:
                s._read_output(123, str(self.log), proc, crash, "test output\n")
            return s.status()

    def test_web_normal_and_resumed_pull_failure_are_incomplete_and_exportable(self):
        for resume in (False, True):
            with self.subTest(resume=resume):
                status = self.web_collect(resume=resume, pull_error=True)
                self.assertNotEqual(status["exitCode"], 0)
                self.assertFalse(status["collecting"])
                self.assertTrue(status["hasExport"])
                self.assertEqual(self.session.export_stamp(), STAMP)
                self.assertIn("original web pull failure", self.session.log_text())
                self.assertEqual(self.manifest()["evidence"], "incomplete")

    def test_web_collector_failure_and_original_test_failure(self):
        status = self.web_collect(collector=1, test_code=65)
        self.assertEqual(status["exitCode"], 65)
        self.assertIn("original web collector diagnostic", self.session.log_text())
        self.assertEqual(self.manifest()["evidence"], "incomplete")

    def test_web_collector_failure_cannot_pass(self):
        self.assertNotEqual(self.web_collect(collector=1)["exitCode"], 0)

    def test_stop_cannot_overwrite_collection_failure_completed_while_waiting(self):
        s = self.session
        proc = mock.Mock(pid=123456789)
        proc.poll.return_value = None
        proc.wait.return_value = 0
        s.proc = proc
        s.prefs = {"udid": UDID, "bundleId": BUNDLE, "stamp": STAMP, "test": "explore", "collected": False,
                   "since": "100", "until": "", "shots": "off", "logPath": str(self.log)}
        crash = dict(udid=UDID, bundleId=BUNDLE, since="100", out=self.paths["crash"], deviceOut=self.paths["device"])

        def finish_during_wait(*_args):
            proc.poll.return_value = 0
            s._collect_when_done(proc, str(self.log), crash)
            return True

        stop_signal = mock.patch.object(self.server.os, "killpg") if hasattr(self.server.os, "killpg") else mock.patch.object(proc, "send_signal")
        with stop_signal, \
             mock.patch.object(self.server, "_wait_until", side_effect=finish_during_wait), \
             mock.patch.object(self.server, "pull_device_files", side_effect=RuntimeError("pull failed during stop")), \
             mock.patch.object(self.server.subprocess, "run", return_value=types.SimpleNamespace(returncode=0, stdout="")):
            status = s.stop()
        self.assertNotEqual(status["exitCode"], 0)
        self.assertEqual(status.get("evidence"), "incomplete")
        self.assertEqual(self.manifest()["test_exit_code"], 0)
        self.assertEqual(self.manifest()["exit_code"], status["exitCode"])

    def test_web_status_write_failure_releases_collection_and_preserves_export(self):
        with mock.patch.object(self.server, "write_run_status", side_effect=OSError("status write denied"), create=True):
            status = self.web_collect()
        self.assertNotEqual(status["exitCode"], 0)
        self.assertFalse(status["collecting"])
        self.assertTrue(status["hasExport"])
        self.assertIn("status write denied", " ".join(status["evidenceErrors"]))

    def test_web_incomplete_state_survives_reload(self):
        status = self.web_collect(collector=1)
        reloaded = self.server.Session().status()
        self.assertNotEqual(reloaded["exitCode"], 0)
        self.assertEqual(reloaded["exitCode"], status["exitCode"])
        self.assertEqual(reloaded.get("evidence"), "incomplete")

    def test_adopted_process_disappearance_is_unknown_not_success(self):
        status = self.web_collect(resume=True, adopted=True)
        self.assertNotEqual(status["exitCode"], 0)
        self.assertIn("unknown", self.session.log_text().lower())
        self.assertEqual(self.manifest()["outcome"], "unknown")

    def test_adopted_poll_and_wait_do_not_fabricate_zero(self):
        with mock.patch.object(self.server.os, "kill", side_effect=ProcessLookupError):
            proc = self.server._AdoptedProcess(123456789)
            self.assertNotEqual(proc.poll(), 0)
            self.assertNotEqual(proc.wait(timeout=0), 0)

    def test_finished_unknown_status_survives_state_reload(self):
        status = self.web_collect(resume=True, adopted=True)
        reloaded = self.server.Session()
        self.assertEqual(reloaded.status()["exitCode"], status["exitCode"])
        self.assertEqual(reloaded.status().get("outcome"), "unknown")

    def test_export_includes_status_explanation_and_failed_log(self):
        self.cli_run(pull=RuntimeError("keep failed logs"))
        buffer = io.BytesIO()
        self.core.write_export(STAMP, buffer)
        with zipfile.ZipFile(buffer) as archive:
            prefix = "peregrine-run-" + STAMP + "/"
            self.assertIn(prefix + "run-status.json", archive.namelist())
            self.assertIn(prefix + "RESULT.txt", archive.namelist())
            self.assertIn("keep failed logs", archive.read(prefix + self.log.name).decode())
            self.assertIn("incomplete", archive.read(prefix + "RESULT.txt").decode())

    def test_legacy_export_is_explicitly_unverified(self):
        buffer = io.BytesIO()
        self.core.write_export(STAMP, buffer)
        with zipfile.ZipFile(buffer) as archive:
            name = "peregrine-run-" + STAMP + "/RESULT.txt"
            self.assertIn(name, archive.namelist())
            self.assertIn("unknown", archive.read(name).decode())

    def test_lan_default_and_existing_routes_are_preserved(self):
        self.assertEqual(self.server.DEFAULT_HOST, "0.0.0.0")
        self.assertIn("/", self.server.STATIC_PAGES)
        self.assertTrue(self.server.STATIC_PAGES["/favicon.svg"][0].endswith(("pic/favicon.svg", "pic\\favicon.svg")))
        self.assertTrue(self.server.STATIC_PAGES["/favicon-32.png"][0].endswith(("pic/favicon-32.png", "pic\\favicon-32.png")))
        self.assertTrue(self.server.STATIC_PAGES["/apple-touch-icon.png"][0].endswith(("pic/apple-touch-icon.png", "pic\\apple-touch-icon.png")))
        self.assertTrue(callable(self.server.Handler._send_export))

    def test_terminal_reader_rejects_orphan_stale_conflicting_and_malformed_records(self):
        start, end = self.terminal_events()
        rejected = [
            [end], [start], [end, start],
            [dict(start, timestamp="1970-01-01T00:01:39Z"), end],
            [dict(start, result="another.app"), end],
            [start, dict(end, task_id="old")],
            [start, dict(end, timestamp="1970-01-01T00:01:42Z")],
            [start, dict(end, timestamp="1970-01-01T00:01:39Z")],
            [start, dict(end, timestamp="1970-01-01T00:01:41")],
            [start, dict(end, end_reason=[])],
            [start, dict(end, result="finished")],
            [start, start, end], [start, end, dict(end, result="finished")],
            [start, dict(start, task_id="second"), end],
            [start, dict(start, result="another.app"), end],
        ]
        for events in rejected:
            with self.subTest(events=events):
                self.assertEqual(self.core.read_task_end(self.write_events(events), BUNDLE, "100", "101"), {})
        path = self.write_events([start, end])
        for tail in ('{"event_type":"task_end"', '{"task_id":"current","task_id":"other"}\n'):
            path = self.write_events([start, end])
            with path.open("a") as handle:
                handle.write(tail)
            self.assertEqual(self.core.read_task_end(path, BUNDLE, "100", "101"), {})
        self.assertEqual(self.core.read_task_end(path, BUNDLE, "nan", "101"), {})

    def test_terminal_reader_ignores_history_and_preserves_legacy_duration_and_exploration(self):
        start, end = self.terminal_events()
        old = [dict(start, task_id="old", timestamp="1970-01-01T00:01:30Z"), dict(end, task_id="old")]
        fields = self.core.read_task_end(self.write_events(old + [start, end]), BUNDLE, "100", "101")
        self.assertEqual(fields, dict(task_end_result="paywall_exit_exhausted", end_reason="paywall_exit_exhausted"))
        for result, reason in (("finished", "duration"), ("exploration_exhausted", "exploration_exhausted"), ("finished", None)):
            terminal = dict(end, result=result)
            terminal.pop("end_reason")
            if reason is not None:
                terminal["end_reason"] = reason
            fields = self.core.read_task_end(self.write_events([start, terminal]), BUNDLE, "100", "101")
            status = self.core.result_status(0, "complete", task_end=fields)
            self.assertEqual((status["outcome"], status["task_end_result"], status["end_reason"]), ("passed", result, reason))

    def test_cli_blocked_terminal_keeps_zero_exit_and_independent_evidence(self):
        for reason in ("paywall_exit_exhausted", "paywall_exit_unverified", "image_preview_exhausted"):
            for collector in (0, 1):
                with self.subTest(reason=reason, collector=collector), mock.patch.object(self.cli, "time", types.SimpleNamespace(time=mock.Mock(side_effect=[100, 101]))):
                    code, output, _, _ = self.cli_run(events=self.terminal_events(reason), collector=collector)
                    status = self.manifest()
                    self.assertEqual((status["outcome"], status["test_exit_code"]), ("blocked", 0))
                    self.assertEqual(code, 0 if collector == 0 else self.core.EVIDENCE_INCOMPLETE_EXIT)
                    self.assertEqual(status["evidence"], "complete" if collector == 0 else "incomplete")
                    self.assertEqual((status["task_end_result"], status["end_reason"]), (reason, reason))
                    self.assertIn("outcome blocked", output)

    def test_web_blocked_terminal_survives_normal_resumed_collection_and_reload(self):
        for resume in (False, True):
            for reason in ("paywall_exit_exhausted", "paywall_exit_unverified", "image_preview_exhausted"):
                with self.subTest(resume=resume, reason=reason):
                    status = self.web_collect(resume=resume, events=self.terminal_events(reason))
                    for saved in (status, self.server.Session().status(), self.manifest()):
                        self.assertEqual(saved["outcome"], "blocked")
                        self.assertEqual((saved["task_end_result"], saved["end_reason"]), (reason, reason))
                    self.assertEqual((status["testExitCode"], status["exitCode"], status["evidence"]), (0, 0, "complete"))
                    self.assertTrue(status["hasExport"])

    def test_stale_destination_is_not_a_terminal_after_missing_failed_or_skipped_pull(self):
        self.write_events(self.terminal_events())
        for options in (dict(pull=RuntimeError("pull failed")), dict(no_collect=True),
                        dict(pull=(["peregrine-coverage.txt"], ["peregrine-events.jsonl"]))):
            with self.subTest(options=options), mock.patch.object(self.cli, "time", types.SimpleNamespace(time=mock.Mock(side_effect=[100, 101]))):
                self.cli_run(**options)
            self.assertIsNone(self.manifest()["task_end_result"])
            self.assertIsNone(self.manifest()["end_reason"])
            self.assertNotEqual(self.manifest()["outcome"], "blocked")
        status = self.web_collect(pull_error=True)
        self.assertIsNone(status["task_end_result"])
        self.assertNotEqual(status["outcome"], "blocked")

    def test_blocked_terminal_does_not_mask_actual_failure_unknown_or_collection_errors(self):
        fields = dict(task_end_result="paywall_exit_exhausted", end_reason="paywall_exit_exhausted")
        for field in fields:
            status = self.core.result_status(0, "complete", task_end={field: fields[field]})
            self.assertEqual(status["outcome"], "blocked")
        for code, unknown, expected in ((65, False, "failed"), (None, False, "unknown"), (0, True, "unknown")):
            status = self.core.result_status(code, "complete", unknown=unknown, task_end=fields)
            self.assertEqual(status["outcome"], expected)
            self.assertEqual(status["test_exit_code"], code)
        status = self.web_collect(events=self.terminal_events(), collector=1)
        self.assertEqual((status["outcome"], status["testExitCode"], status["evidence"]), ("blocked", 0, "incomplete"))
        self.assertEqual(status["exitCode"], self.core.EVIDENCE_INCOMPLETE_EXIT)

    def test_prune_runs_allow_zero_supports_keep_one_while_zero_keeps_all(self):
        with tempfile.TemporaryDirectory() as tmp:
            rounds_dir = pathlib.Path(tmp) / "rounds"
            rounds_dir.mkdir(parents=True, exist_ok=True)
            for stamp in ("20261215-100000", "20261215-110000", "20261215-120000"):
                (rounds_dir / f"run-{stamp}").mkdir()
            with mock.patch.object(self.core, "ROUNDS_DIR", str(rounds_dir)):
                # Direct prune_runs(0) preserves legacy "keep all" behavior
                self.assertEqual(self.core.prune_runs(0), 0)
                self.assertEqual(len(list(rounds_dir.iterdir())), 3)
                # --keep 1 calls prune_runs(0, allow_zero=True) to clear all prior rounds
                self.assertEqual(self.core.prune_runs(0, allow_zero=True), 3)
                self.assertEqual(list(rounds_dir.iterdir()), [])


if __name__ == "__main__":
    print("lifecycle source:", SOURCE.resolve(), flush=True)
    print("source sha256:", json.dumps({name: hashlib.sha256((SOURCE / name).read_bytes()).hexdigest()
                                        for name in ("cli.py", "core.py", "server.py", "runtest.py")}), flush=True)
    unittest.main(verbosity=2)
