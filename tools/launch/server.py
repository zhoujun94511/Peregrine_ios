#!/usr/bin/env python3
"""Local page that fills the bundle id, duration, and throttle, then runs the test on the phone."""

from collections import deque
import json
import os
import pathlib
import re
import selectors
import signal
import subprocess
import sys
import threading
import time
from http.server import ThreadingHTTPServer  # noqa: F401  (re-exported: tests and embedders build servers from server.Handler)
sys.dont_write_bytecode = True

from core import (  # noqa: E402
    BUNDLE_RE, COLLECT_TIMEOUT, DURATION_MAX, IOS_DIR, RUN_DIR, SHOTS_MODES, STAMP_RE,
    TESTS, THROTTLE_MAX, UNKNOWN_EXIT, WATCHDOG_TIMEOUT_EXIT, FieldError, HostWatchdog,
    RunOutput, backend, check_paths, collect_command, diagnose_run_log, is_simulator,
    is_target, keep_runs_count, list_apps, list_devices, new_stamp,
    observation_trace_requested, probe_stub, prune_runs, pull_device_files, pull_report,
    read_task_end, result_file_errors, result_status, run_artifacts, run_command,
    run_paths, signing_team, spawn_output, stub_preflight, test_command,
    test_environment, tool_path, whole_number, write_export, write_run_status,
)
from perf import HostPerf, installed_pymobiledevice3, perf_report_line, pymobiledevice3  # noqa: E402
from regression_report import DEFAULT_ROUNDS_DIR, parse_round  # noqa: E402
from repro_report import generate_repro_report  # noqa: E402
from trend_report import build_trends, render_trends_html  # noqa: E402

RUN_ID_RE = re.compile(r"^run-[0-9]{8}-[0-9]{6}(?:-[A-Za-z0-9._-]+)?$")
REPORT_TEXT_MAX_BYTES = 200_000

WEB_DIR = str(pathlib.Path(__file__).resolve().parent / "web")
INDEX_PATH = str(pathlib.Path(WEB_DIR) / "index.html")
DEFAULT_HOST = "0.0.0.0"
DEFAULT_PORT = 8765
LOG_LIMIT = 200000
API_LOG_MAX_BYTES = 8 * 1024 * 1024
START_BODY_LIMIT = 65536
LIVE_DIAG_MIN_INTERVAL = float(os.environ.get("PEREGRINE_LIVE_DIAG_INTERVAL") or "2")
_ORIG_SUBPROCESS_RUN = subprocess.run
STATE_PATH = str(pathlib.Path(RUN_DIR) / "launch-state.json")
STATIC_PAGES = {
    "/": (INDEX_PATH, "text/html; charset=utf-8"),
    "/launch.css": (str(pathlib.Path(WEB_DIR) / "launch.css"), "text/css; charset=utf-8"),
    "/launch.js": (str(pathlib.Path(WEB_DIR) / "launch.js"), "text/javascript; charset=utf-8"),
    "/panels.js": (str(pathlib.Path(WEB_DIR) / "panels.js"), "text/javascript; charset=utf-8"),
    "/favicon.svg": (str(pathlib.Path(WEB_DIR) / "pic" / "favicon.svg"), "image/svg+xml"),
    "/favicon-32.png": (str(pathlib.Path(WEB_DIR) / "pic" / "favicon-32.png"), "image/png"),
    "/favicon.ico": (str(pathlib.Path(WEB_DIR) / "pic" / "favicon-32.png"), "image/png"),
    "/apple-touch-icon.png": (str(pathlib.Path(WEB_DIR) / "pic" / "apple-touch-icon.png"), "image/png"),
}


def _load_server_sub(sub_name):
    if __name__ == "server":
        return __import__(sub_name)
    import importlib.util as _ilu
    _spec = _ilu.spec_from_file_location(f"{__name__}__{sub_name}", os.path.join(os.path.dirname(os.path.abspath(__file__)), sub_name + ".py"))
    _mod = _ilu.module_from_spec(_spec)
    _spec.loader.exec_module(_mod)
    return _mod

_server_pool_mod = _load_server_sub("server_pool")
_server_pool_mod.bind_server(globals(), "server")
lan_address, listen_address, load_state, process_command, save_state = (
    _server_pool_mod.lan_address, _server_pool_mod.listen_address,
    _server_pool_mod.load_state, _server_pool_mod.process_command, _server_pool_mod.save_state,
)

class Session:
    def __init__(self, adopt=True):
        self.lock = threading.RLock()
        self.log_lock = threading.Lock()
        self._diag_lock = threading.Lock()
        self._diag_cache = None
        self._diag_last_at = 0.0
        self._log_file = None
        self._log_file_path = ""
        self.proc = None
        self.collect_proc = None
        self.master = None
        self._log_chunks = deque()
        self._log_len = 0
        self.exit_code = None
        self.collecting = False
        self.preparing = False
        self._preparing_hides_stale = False
        self.cancel_preparation = False
        self.perf_install = None
        self.perf_install_error = ""
        self._persist_state = bool(adopt)
        self.prefs = load_state()
        if not adopt:
            self.prefs["pid"] = 0
            self.prefs["logPath"] = ""
            self.prefs["stamp"] = ""
            self.prefs["exitCode"] = None
            self.prefs["testExitCode"] = None
            self.prefs["outcome"] = "unknown"
            self.prefs["collected"] = True
            self.prefs["since"] = ""
            self.prefs["until"] = ""
            self.prefs["evidence"] = "unknown"
            self.prefs["evidenceErrors"] = []
            self.prefs["diagnostics"] = None
            self.prefs["stubCheck"] = None
            self.prefs["task_end_result"] = None
            self.prefs["end_reason"] = None
            self.prefs["traceRequested"] = False
        self.exit_code = self.prefs.get("exitCode")
        if adopt:
            self._adopt()

    @property
    def log(self):
        with self.lock:
            return "".join(self._log_chunks)

    @log.setter
    def log(self, value):
        with self.lock:
            text = (value or "")[-LOG_LIMIT:]
            self._log_chunks.clear()
            if text:
                self._log_chunks.append(text)
            self._log_len = len(text)

    def _append_log_buffer_locked(self, text):
        if not text:
            return
        if len(text) >= LOG_LIMIT:
            tail = text[-LOG_LIMIT:]
            self._log_chunks.clear()
            self._log_chunks.append(tail)
            self._log_len = len(tail)
            return
        self._log_chunks.append(text)
        self._log_len += len(text)
        while self._log_len > LOG_LIMIT and self._log_chunks:
            overflow = self._log_len - LOG_LIMIT
            head = self._log_chunks[0]
            if len(head) <= overflow:
                self._log_chunks.popleft()
                self._log_len -= len(head)
            else:
                self._log_chunks[0] = head[overflow:]
                self._log_len -= overflow
                break

    def _log_tail_locked(self, limit):
        if self._log_len == 0 or limit <= 0:
            return ""
        if self._log_len <= limit:
            return "".join(self._log_chunks)
        needed = limit
        parts = []
        for chunk in reversed(self._log_chunks):
            if len(chunk) >= needed:
                parts.append(chunk[-needed:])
                break
            parts.append(chunk)
            needed -= len(chunk)
        parts.reverse()
        return "".join(parts)

    def _close_log_file_unlocked(self):
        if self._log_file is not None:
            try:
                self._log_file.close()
            except OSError:
                pass
            self._log_file = None
            self._log_file_path = ""

    def _begin_log_file(self, log_path, preface):
        with self.log_lock:
            self._close_log_file_unlocked()
            handle = open(log_path, "w", encoding="utf-8", errors="replace", newline="\n")
            if preface:
                handle.write(preface)
                handle.flush()
            self._log_file = handle
            self._log_file_path = log_path

    def _write_log_file(self, log_path, text):
        if not text:
            return
        with self.log_lock:
            if self._log_file is not None and self._log_file_path == log_path:
                self._log_file.write(text)
                self._log_file.flush()
                return
            with open(log_path, "a", encoding="utf-8", errors="replace", newline="\n") as handle:
                handle.write(text)
                handle.flush()

    def _save_state_if_primary(self):
        if getattr(self, "_persist_state", True):
            save_state(self.prefs)

    def _adopt(self):
        raw = self.prefs.get("pid")
        pid = raw if isinstance(raw, int) else 0
        command = process_command(pid)
        alive = ("xcodebuild" in command and "PeregrineRunner" in command) or "runtest.py" in command
        if alive:
            self.exit_code = None
            self.proc = _AdoptedProcess(pid)
        else:
            self.prefs["pid"] = 0
            self.proc = None
            if pid > 0:
                self.exit_code = UNKNOWN_EXIT
                self.prefs.update(exitCode=UNKNOWN_EXIT, testExitCode=None, outcome="unknown")
        log_path = self.prefs.get("logPath") or ""
        if os.path.isfile(log_path):
            with open(log_path, "r", encoding="utf-8", errors="replace") as handle:
                self.log = handle.read()[-LOG_LIMIT:]
        if self._should_collect_locked():
            self.collecting = not alive
            self._start_collect_thread(self.proc)
        elif alive:
            threading.Thread(target=self._collect_when_done, args=(self.proc, log_path, None), daemon=True).start()

    def _should_collect_locked(self):
        prefs = self.prefs
        stamp = prefs.get("stamp") or ""
        return (
            not prefs.get("collected")
            and prefs.get("test") == "explore"
            and bool(STAMP_RE.match(stamp))
            and is_target(prefs.get("udid") or "")
            and BUNDLE_RE.match(prefs.get("bundleId") or "") is not None
        )

    def _start_collect_thread(self, proc):
        paths = run_paths(self.prefs["stamp"])
        crash = {
            "udid": self.prefs["udid"],
            "bundleId": self.prefs["bundleId"],
            "since": self.prefs.get("since") or str(time.time()),
            "until": self.prefs.get("until") or "",
            "out": paths["crash"],
            "deviceOut": paths["device"],
            "hostPerf": None,
            "perf": bool(self.prefs.get("perf")),
            "traceRequested": bool(self.prefs.get("traceRequested")),
        }
        log_path = self.prefs.get("logPath") or paths["log"]

        def collect() -> None:
            self._collect_when_done(proc, log_path, crash)

        threading.Thread(target=collect, daemon=True).start()

    def _collect_when_done(self, proc, log_path, crash):
        if proc is not None:
            proc.wait()
        observed_until = str(time.time()) if proc is not None else ""
        with self.lock:
            if crash is not None and self.prefs.get("collected"):
                return
            self.collecting = crash is not None
            if self.proc is proc:
                self._finish_locked()
            if crash is not None:
                crash["until"] = crash.get("until") or (
                    self.prefs.get("until") if self.proc is proc else "") or observed_until
            outcome_unknown = (
                isinstance(proc, _AdoptedProcess)
                or (self.prefs.get("outcome") == "unknown" and self.exit_code == UNKNOWN_EXIT)
            )
        if outcome_unknown:
            self._append_log(log_path, "\nrun outcome unknown: adopted process exit status unavailable\n")
        if crash is None:
            return
        errors = []
        try:
            self._append_log(log_path, "\nlaunch resumed collect\n")
            if crash.get("perf"):
                self._append_log(log_path, "perf host skipped: 启动页重启后采样进程已经不在\n")
            errors.extend(self._pull_device_files(log_path, crash) or [])
            if crash.get("perf"):
                self._append_log(log_path, perf_report_line(crash["deviceOut"]) + "\n")
            errors.extend(self._collect_crashes(log_path, crash) or [])
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            errors.append("evidence collection failed: %s" % exc)
        finally:
            self._mark_collected(errors, log_path=log_path, task_end=crash.get("task_end"))

    def status(self):
        with self.lock:
            is_preparing = self.preparing
            hide_stale = is_preparing and getattr(self, "_preparing_hides_stale", False)
            running = is_preparing or self._running_locked()
            collecting = self.collecting or (not running and self._should_collect_locked())
            log_path = "" if hide_stale else (self.prefs.get("logPath") or "")
            saved_diag = {} if hide_stale else (self.prefs.get("diagnostics") or {})
            payload = {
                "running": running,
                "collecting": collecting,
                "preparing": is_preparing,
                "exitCode": None if running or collecting else self.exit_code,
                "testExitCode": None if hide_stale else self.prefs.get("testExitCode"),
                "log": "" if hide_stale else self._log_tail_locked(12000),
                "hasLog": False if hide_stale else (self._log_len > 0 or os.path.isfile(log_path)),
                "hasExport": not running and not collecting and self.prefs.get("collected", True) and self._export_stamp_locked() != "",
                "outcome": "unknown" if hide_stale else (self.prefs.get("outcome") or "unknown"),
                "task_end_result": None if hide_stale else self.prefs.get("task_end_result"),
                "end_reason": None if hide_stale else self.prefs.get("end_reason"),
                "evidence": "unknown" if hide_stale else (self.prefs.get("evidence") or "unknown"),
                "evidenceErrors": [] if hide_stale else (self.prefs.get("evidenceErrors") or []),
                "udid": self.prefs.get("udid") or "",
                "bundleId": self.prefs.get("bundleId") or "",
                "duration": self.prefs.get("duration") or 1,
                "throttle": self.prefs.get("throttle") or 300,
                "dataport": self.prefs.get("dataport") or 0,
                "test": self.prefs.get("test") or "explore",
                "shots": self.prefs.get("shots") or "off",
                "perf": bool(self.prefs.get("perf")),
                "stubCheck": self.prefs.get("stubCheck") or "",
                "backend": backend(),
                "simulator": is_simulator(self.prefs.get("udid") or ""),
                "diagnostics": saved_diag,
            }
        # Compute live diagnostics outside self.lock so 1s status polling never stalls
        # output streaming or stop requests during large log/event file reads.
        if not hide_stale and running and log_path and os.path.isfile(log_path):
            events_path = os.path.join(os.path.dirname(log_path), "device", "peregrine-events.jsonl")
            payload["diagnostics"] = self._cached_diagnostics(log_path, events_path)
        return payload

    def _cached_diagnostics(self, log_path, events_path):
        def _stat_sig(path):
            if not path:
                return None
            try:
                st = os.stat(path)
                return (st.st_mtime_ns, st.st_size)
            except OSError:
                return None

        key = (log_path, _stat_sig(log_path), events_path, _stat_sig(events_path))
        with self._diag_lock:
            cached = self._diag_cache
            if cached is not None and cached[0] == key:
                return dict(cached[1])
            now = time.monotonic()
            if (
                cached is not None
                and LIVE_DIAG_MIN_INTERVAL > 0
                and now - self._diag_last_at < LIVE_DIAG_MIN_INTERVAL
            ):
                return dict(cached[1])
            result = diagnose_run_log(log_path, events_path=events_path)
            self._diag_cache = (key, dict(result))
            self._diag_last_at = now
            return result

    def log_file_path(self):
        with self.lock:
            log_path = self.prefs.get("logPath") or ""
        return log_path if log_path and os.path.isfile(log_path) else ""

    def log_text(self, max_bytes=API_LOG_MAX_BYTES):
        with self.lock:
            log_path = self.prefs.get("logPath") or ""
            fallback = self.log
        if not log_path or not os.path.isfile(log_path):
            return fallback
        with self.log_lock:
            try:
                size = os.path.getsize(log_path)
                with open(log_path, "rb") as handle:
                    if max_bytes and size > max_bytes:
                        handle.seek(size - max_bytes)
                        raw = handle.read()
                        newline = raw.find(b"\n")
                        if newline >= 0:
                            raw = raw[newline + 1:]
                        return "... [log truncated to last %d bytes]\n%s" % (max_bytes, raw.decode("utf-8", errors="replace"))
                    return handle.read().decode("utf-8", errors="replace")
            except OSError:
                return fallback

    def _export_stamp_locked(self):
        stamp = self.prefs.get("stamp") or ""
        if not stamp or not any(os.path.exists(path) for path in run_artifacts(stamp)):
            return ""
        return stamp

    def export_stamp(self):
        with self.lock:
            if self.preparing or self._running_locked() or self.collecting or self._should_collect_locked():
                raise RuntimeError("这一轮还没结束，结束并收集完后再导出")
            stamp = self._export_stamp_locked()
        if not stamp:
            raise RuntimeError("还没有可导出的运行结果")
        return stamp

    def start(self, udid, bundle_id, duration, throttle, dataport, test="explore", shots="off", perf=False):
        if test not in TESTS:
            raise RuntimeError("没有这种测试：%s" % test)
        if shots not in SHOTS_MODES:
            raise FieldError("shots", "截图只能是 %s" % "、".join(SHOTS_MODES))
        if not is_target(udid):
            raise FieldError("device", "先选择一台设备")
        # 0 表示不用 stub，Peregrine 走截图切分。
        dataport = whole_number(dataport or 0, "dataport", 0, 65535, "数据端口")
        if test == "explore":
            duration = whole_number(duration, "duration", 1, DURATION_MAX, "duration ")
            throttle = whole_number(throttle, "throttle", 1, THROTTLE_MAX, "throttle ")
        else:
            with self.lock:
                duration = self.prefs.get("duration") or 1
                throttle = self.prefs.get("throttle") or 300
            if dataport == 0:
                bundle_id = ""
        needs_bundle = test == "explore" or dataport > 0
        if needs_bundle and BUNDLE_RE.match(bundle_id or "") is None:
            raise FieldError("bundle", "先选择一个 Bundle ID")
        with self.lock:
            self._ensure_idle_locked()
            self.preparing = True
            self._preparing_hides_stale = True
            self.cancel_preparation = False
        try:
            if needs_bundle:
                try:
                    installed = {app["bundleId"] for app in list_apps(udid)}
                except RuntimeError as exc:
                    raise FieldError("device", "这台设备暂时读不到应用") from exc
                if bundle_id not in installed:
                    raise FieldError("bundle", "这台设备上没有 %s" % bundle_id)
            port, preface = dataport, ""
            if test == "explore":
                port, preface = stub_preflight(udid, bundle_id, dataport)
            perf = bool(perf) and test == "explore"
            host_perf, perf_note = None, ""
            if perf and is_simulator(udid):
                perf_note = "perf host skipped: 模拟器没有 Instruments 通道\n"
            elif perf:
                host_perf, perf_note = self._prepare_host_perf(udid, bundle_id)
            team = signing_team()
            # Perform heavy filesystem pruning and perf subprocess startup OUTSIDE
            # self.lock so /api/status and /api/stop remain responsive.
            os.makedirs(RUN_DIR, exist_ok=True)
            keep = keep_runs_count()
            pruned = prune_runs(keep - 1 if keep > 0 else 0)
            if pruned > 0:
                perf_note += "runs pruned %d keep %d\n" % (pruned, keep)
            stamp = new_stamp(reserve_kind="run" if test == "explore" else "check")
            paths = run_paths(stamp) if test == "explore" else check_paths(stamp)
            perf_started = False
            spawned = False
            if host_perf is not None:
                try:
                    host_perf.start(paths["device"])
                    perf_note += "perf host start %s\n" % host_perf.name
                    perf_started = True
                except (OSError, ValueError) as exc:
                    _stop_perf(host_perf)
                    host_perf = None
                    perf_note += "perf host skipped: %s\n" % exc
            try:
                with self.lock:
                    if self.cancel_preparation:
                        raise RuntimeError("启动已取消")
                    self._prepared_spawn = (stamp, paths, perf_started)
                    try:
                        self._spawn(udid, bundle_id, duration, throttle, dataport, team, test, port, preface, shots, perf, host_perf, perf_note)
                        spawned = True
                    finally:
                        self._prepared_spawn = None
            finally:
                if perf_started and not spawned and host_perf is not None:
                    _stop_perf(host_perf)
        finally:
            with self.lock:
                self.preparing = False
                self._preparing_hides_stale = False
        return self.status()

    def _prepare_host_perf(self, udid, bundle_id):
        """The first install takes minutes, so it runs in the background and this run goes without host sampling."""
        tool = installed_pymobiledevice3()
        if not tool:
            note = "perf host skipped: pymobiledevice3 安装中，完成后下一轮可用\n"
            with self.lock:
                if self.perf_install is None or not self.perf_install.is_alive():
                    if self.perf_install_error:
                        note = "perf host skipped: pymobiledevice3 上次安装失败：%s；已重新开始安装，完成后下一轮可用\n" % self.perf_install_error
                    self.perf_install_error = ""
                    self.perf_install = threading.Thread(target=self._install_perf_tool, daemon=True)
                    self.perf_install.start()
            return None, note
        host_perf = HostPerf(udid, bundle_id, tool)
        try:
            host_perf.prepare()
        except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
            return None, "perf host skipped: %s\n" % exc
        return host_perf, ""

    def _install_perf_tool(self):
        try:
            pymobiledevice3()
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            sys.stderr.write("perf tool install failed: %s\n" % exc)
            with self.lock:
                self.perf_install_error = str(exc) or type(exc).__name__

    def check_stub(self, udid, bundle_id, dataport):
        if not is_target(udid):
            raise FieldError("device", "先选择一台设备")
        if BUNDLE_RE.match(bundle_id or "") is None:
            raise FieldError("bundle", "先选择一个 Bundle ID")
        dataport = whole_number(dataport or 0, "dataport", 1, 65535, "数据端口")
        with self.lock:
            self._ensure_idle_locked()
            self.preparing = True
            self._preparing_hides_stale = True
            self.cancel_preparation = False
        try:
            result = probe_stub(udid, bundle_id, dataport)
            with self.lock:
                if self.cancel_preparation:
                    raise RuntimeError("检测已取消")
            return result
        finally:
            with self.lock:
                self.preparing = False
                self._preparing_hides_stale = False

    def _ensure_idle_locked(self):
        if self.preparing:
            raise RuntimeError("正在准备启动或检测插桩")
        if self._running_locked() or self.proc is not None and self.exit_code is None:
            raise RuntimeError("已有一轮测试在跑")
        if self.collecting or self._should_collect_locked():
            raise RuntimeError("上一轮还在收集崩溃日志")

    def stop(self):
        with self.lock:
            if self.preparing:
                self.cancel_preparation = True
            proc = self.proc
            collect_proc = self.collect_proc
        if collect_proc is not None and collect_proc.poll() is None:
            _terminate_proc(collect_proc)
        if proc is None or proc.poll() is not None:
            return self.status()
        pid = proc.pid
        if os.name == "nt":
            steps = (lambda: proc.send_signal(signal.CTRL_BREAK_EVENT), proc.terminate, proc.kill)
        else:
            steps = tuple((lambda sig=sig: os.killpg(pid, sig)) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGKILL))
        for step in steps:
            try:
                step()
            except (ProcessLookupError, OSError):
                break
            if _wait_until(proc, 3):
                break
        with self.lock:
            if self.proc is proc:
                self._finish_locked()
        return self.status()

    def _running_locked(self):
        return self.proc is not None and self.proc.poll() is None

    def _spawn(self, udid, bundle_id, duration, throttle, dataport, team, test, port, preface, shots, perf=False, host_perf=None, perf_note=""):
        prepared = getattr(self, "_prepared_spawn", None)
        self._prepared_spawn = None
        if prepared is not None:
            stamp, paths, perf_started = prepared
            pruned_done = True
        else:
            stamp, paths, perf_started, pruned_done = None, None, False, False
        os.makedirs(RUN_DIR, exist_ok=True)
        stub_check = preface.strip()
        preface += perf_note
        if not pruned_done:
            keep = keep_runs_count()
            pruned = prune_runs(keep - 1 if keep > 0 else 0)
            if pruned > 0:
                preface += "runs pruned %d keep %d\n" % (pruned, keep)
        if not stamp:
            stamp = new_stamp(reserve_kind="run" if test == "explore" else "check")
        if paths is None:
            paths = run_paths(stamp) if test == "explore" else check_paths(stamp)
        log_path = paths["log"]
        command = test_command(udid, test, paths["xcresult"], team)
        if test == "explore":
            environment = test_environment(bundle_id, duration, throttle, port, None, shots, perf)
        else:
            environment = test_environment(bundle_id, 0, 0, port)
        sampler = host_perf
        if sampler is not None and not perf_started:
            try:
                sampler.start(paths["device"])
                preface += "perf host start %s\n" % sampler.name
            except (OSError, ValueError) as exc:
                _stop_perf(sampler)
                sampler = None
                preface += "perf host skipped: %s\n" % exc
        host_perf = sampler
        since = str(time.time()) if test == "explore" else ""
        try:
            proc, master = spawn_output(command, environment, IOS_DIR, True)
        except BaseException:
            _stop_perf(host_perf)
            raise
        self.proc = proc
        self.master = master
        self.log = preface
        self.exit_code = None
        self.prefs = {
            "udid": udid,
            "bundleId": bundle_id or self.prefs.get("bundleId") or "",
            "duration": duration,
            "throttle": throttle,
            "dataport": dataport,
            "pid": proc.pid,
            "logPath": log_path,
            "stamp": stamp if test == "explore" else "",
            "test": test,
            "shots": shots if test == "explore" else self.prefs.get("shots") or "off",
            "perf": perf if test == "explore" else bool(self.prefs.get("perf")),
            "traceRequested": test == "explore" and observation_trace_requested(environment),
            "collected": test != "explore",
            "since": since,
            "until": "",
            "stubCheck": stub_check,
        }
        try:
            self._save_state_if_primary()
            crash = None
            if test == "explore":
                crash = {
                    "udid": udid,
                    "bundleId": bundle_id,
                    "since": self.prefs["since"],
                    "out": paths["crash"],
                    "deviceOut": paths["device"],
                    "hostPerf": host_perf,
                    "perf": perf,
                    "traceRequested": self.prefs["traceRequested"],
                }
            watchdog = HostWatchdog.from_environment(environment, duration_minutes=duration) if test == "explore" else None
            thread = threading.Thread(target=self._read_output, args=(master, log_path, proc, crash, preface, watchdog), daemon=True)
            thread.start()
        except BaseException:
            try:
                os.close(master)
            except OSError:
                pass
            _terminate_proc(proc)
            _stop_perf(host_perf)
            self.proc = None
            self.prefs["pid"] = 0
            self.prefs["collected"] = True
            raise

    def _append_log(self, log_path, text):
        if not text:
            return
        self._write_log_file(log_path, text)
        with self.lock:
            self._append_log_buffer_locked(text)

    def _pull_device_files(self, log_path, crash):
        errors = []
        crash["task_end"] = {}
        with self.lock:
            default_trace = bool(self.prefs.get("traceRequested"))
            shots_mode = self.prefs.get("shots", "off")
        events_file = os.path.join(crash["deviceOut"], "peregrine-events.jsonl")
        try:
            requested = {"trace_requested": True} if crash.get("traceRequested", default_trace) else {}
            copied, missing = pull_device_files(crash["udid"], crash["bundleId"], crash["deviceOut"], **requested)
            line = pull_report(copied, missing)
            errors.extend(result_file_errors(copied, shots_mode))
            if "peregrine-events.jsonl" in copied:
                crash["task_end"] = read_task_end(events_file, crash["bundleId"], crash.get("since"), crash.get("until"))
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            line = "device files failed: %s\n" % exc
            errors.append(line.strip())
        self._append_log(log_path, "\n" + line)
        return errors

    def _collect_crashes(self, log_path, crash):
        if is_simulator(crash.get("udid") or ""):
            self._append_log(log_path, "\ncrash collect skipped: 模拟器不拉取系统崩溃日志\n")
            return []
        self._append_log(log_path, "\ncrash collect start\n")
        command = collect_command(crash["udid"], crash["bundleId"], crash["since"], log_path, crash["out"],
                                  events_path=os.path.join(crash["deviceOut"], "peregrine-events.jsonl"),
                                  until=crash.get("until") or None)
        errors = []
        try:
            if subprocess.run is not _ORIG_SUBPROCESS_RUN:
                if os.name == "nt":
                    completed = subprocess.run(
                        command,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                        encoding="utf-8",
                        errors="replace",
                        timeout=COLLECT_TIMEOUT,
                        check=False,
                    )
                else:
                    completed = subprocess.run(
                        command,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                        text=True,
                        timeout=COLLECT_TIMEOUT,
                        check=False,
                    )
                output = completed.stdout
                returncode = completed.returncode
            else:
                popen_kwargs = {
                    "stdout": subprocess.PIPE,
                    "stderr": subprocess.STDOUT,
                    "encoding": "utf-8",
                    "errors": "replace",
                }
                if os.name == "nt":
                    popen_kwargs["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP
                else:
                    popen_kwargs["start_new_session"] = True
                proc = subprocess.Popen(command, **popen_kwargs)
                with self.lock:
                    self.collect_proc = proc
                try:
                    output, _ = proc.communicate(timeout=COLLECT_TIMEOUT)
                    returncode = proc.returncode
                except subprocess.TimeoutExpired:
                    _terminate_proc(proc)
                    proc.communicate()
                    raise
                finally:
                    with self.lock:
                        if self.collect_proc is proc:
                            self.collect_proc = None
            if returncode != 0:
                errors.append("crash collect failed: exit %s" % returncode)
        except (OSError, subprocess.TimeoutExpired) as exc:
            output = "crash collect failed: %s\n" % exc
            errors.append(output.strip())
        self._append_log(log_path, output if output.endswith("\n") else output + "\n")
        return errors

    def _read_output(self, master, log_path, proc, crash, preface, watchdog=None):
        output = RunOutput()
        errors = []
        master_state = {"closed": False}
        perf_stopped = False
        try:
            try:
                self._begin_log_file(log_path, preface)
                self._read_output_loop(master, log_path, proc, crash, output, watchdog, master_state)
            except (OSError, RuntimeError, ValueError) as exc:
                errors.append("output reader failed: %s" % exc)
            finally:
                if not master_state["closed"]:
                    master_state["closed"] = True
                    try:
                        os.close(master)
                    except OSError:
                        pass
                with self.log_lock:
                    self._close_log_file_unlocked()
            if crash is None:
                with self.lock:
                    if self.proc is proc:
                        self._finish_locked()
                return
            try:
                sampler = crash.get("hostPerf")
                if sampler is not None:
                    perf_stopped = True
                    _stop_perf(sampler)
                    self._append_log(log_path, sampler.line() + "\n")
                errors.extend(self._pull_device_files(log_path, crash) or [])
                if crash.get("perf"):
                    self._append_log(log_path, perf_report_line(crash["deviceOut"]) + "\n")
                errors.extend(self._collect_crashes(log_path, crash) or [])
            except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
                errors.append("evidence collection failed: %s" % exc)
        finally:
            if crash is not None:
                sampler = crash.get("hostPerf")
                if sampler is not None and not perf_stopped:
                    _stop_perf(sampler)
                with self.lock:
                    if self.proc is proc:
                        self._finish_locked()
                self._mark_collected(errors, log_path=log_path, task_end=crash.get("task_end"))

    def _read_output_loop(self, master, log_path, proc, crash, output, watchdog=None, master_state=None):
        watchdog_reason = ""
        selector = None
        if watchdog is not None and os.name != "nt":
            try:
                selector = selectors.DefaultSelector()
                selector.register(master, selectors.EVENT_READ)
            except (OSError, ValueError):
                if selector is not None:
                    selector.close()
                selector = None
        try:
            while True:
                if selector is not None:
                    try:
                        ready = selector.select(timeout=1.0)
                    except (OSError, ValueError):
                        break
                    if not ready:
                        reason = watchdog.check()
                        if reason:
                            watchdog_reason = reason
                            self._append_log(log_path, "\nhost watchdog timeout: %s\n" % reason)
                            _terminate_proc(proc)
                            break
                        if proc is not None and proc.poll() is not None:
                            break
                        continue
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    break
                if not chunk:
                    break
                text = output.feed(chunk)
                if watchdog is not None:
                    watchdog.note_output(text)
                if text:
                    self._write_log_file(log_path, text)
                    with self.lock:
                        self._append_log_buffer_locked(text)
                if watchdog is not None:
                    reason = watchdog.check()
                    if reason:
                        watchdog_reason = reason
                        self._append_log(log_path, "\nhost watchdog timeout: %s\n" % reason)
                        _terminate_proc(proc)
                        break
        finally:
            if selector is not None:
                try:
                    selector.close()
                except OSError:
                    pass
        text = output.finish()
        if text:
            self._write_log_file(log_path, text)
            with self.lock:
                self._append_log_buffer_locked(text)
        if master_state is None or not master_state["closed"]:
            if master_state is not None:
                master_state["closed"] = True
            try:
                os.close(master)
            except OSError:
                pass
        if proc is not None:
            proc.wait()
        observed_until = str(time.time()) if proc is not None else ""
        with self.lock:
            self.collecting = crash is not None
            if self.proc is proc:
                self._finish_locked()
                if watchdog_reason:
                    self.exit_code = WATCHDOG_TIMEOUT_EXIT
                    self.prefs["testExitCode"] = WATCHDOG_TIMEOUT_EXIT
                    self._save_state_if_primary()
            if crash is not None:
                crash["until"] = crash.get("until") or (
                    self.prefs.get("until") if self.proc is proc else "") or observed_until

    def _mark_collected(self, errors=(), log_path=None, task_end=None):
        with self.lock:
            log_path = log_path or self.prefs.get("logPath") or ""
            unknown = self.prefs.get("outcome") == "unknown"
            test_code = self.prefs.get("testExitCode", self.exit_code)
            bundle_id = str(self.prefs.get("bundleId") or "").strip()
        errors = list(errors)
        evidence = "incomplete" if errors else "complete"
        device_out = os.path.join(os.path.dirname(log_path), "device") if log_path else ""
        events_path = os.path.join(device_out, "peregrine-events.jsonl") if device_out else ""
        diagnostics = diagnose_run_log(log_path, events_path=events_path, test_exit_code=test_code)
        status = result_status(test_code, evidence, errors, unknown=unknown, task_end=task_end, diagnostics=diagnostics)
        if bundle_id:
            status["bundle_id"] = bundle_id
            from models import resolve_app_name
            resolved_name = resolve_app_name(bundle_id)
            if resolved_name:
                status["app_name"] = resolved_name
        try:
            if log_path:
                write_run_status(log_path, status)
        except OSError as exc:
            errors.append("run status write failed: %s" % exc)
            evidence = "incomplete"
            status = result_status(test_code, evidence, errors, unknown=unknown, task_end=task_end, diagnostics=diagnostics)
        if diagnostics.get("blocker"):
            self._append_log(log_path, "\nhost blocker %s: %s\n" % (
                diagnostics["blocker"], diagnostics.get("blocker_message", "")))
        if diagnostics.get("over_budget_actions"):
            self._append_log(log_path, "\nhost inflight actions over budget: %d\n" % diagnostics["over_budget_actions"])
        stub_diag = diagnostics.get("stub_diagnostics")
        if isinstance(stub_diag, dict) and stub_diag.get("observations"):
            rate = "%.0f%%" % (stub_diag["hit_test_rate"] * 100) if stub_diag.get("hit_test_rate") is not None else "n/a"
            self._append_log(log_path, "\nstub diagnostics: observations=%d truncated=%d hit_test_rate=%s\n" % (
                stub_diag["observations"], stub_diag.get("truncated", 0), rate))
        if task_end:
            self._append_log(log_path, "\noutcome %s task_end_result %s end_reason %s\n" % (
                status["outcome"], status["task_end_result"], status["end_reason"]))
        self._append_log(log_path, "\nevidence %s%s\n" % (
            evidence, (": " + "; ".join(errors)) if errors else ""))
        with self.lock:
            self.exit_code = status["exit_code"]
            self.prefs.update(exitCode=self.exit_code, outcome=status["outcome"], evidence=evidence,
                              evidenceErrors=list(errors), diagnostics=diagnostics)
            self.prefs.update(task_end_result=status["task_end_result"], end_reason=status["end_reason"])
            self.collecting = False
            self.prefs["collected"] = True
            self._save_state_if_primary()

    def _finish_locked(self):
        if self.proc is not None and self.exit_code is None:
            self.exit_code = self.proc.poll()
            unknown = isinstance(self.proc, _AdoptedProcess)
            self.prefs.update(exitCode=self.exit_code, testExitCode=None if unknown else self.exit_code,
                              outcome="unknown" if unknown else "passed" if self.exit_code == 0 else "failed")
            if self.exit_code is not None and not self.prefs.get("until"):
                self.prefs["until"] = str(time.time())
        self.prefs["pid"] = 0
        self._save_state_if_primary()



SessionPool, _AdoptedProcess, _stop_perf, _terminate_proc, _wait_until = (
    _server_pool_mod.SessionPool, _server_pool_mod._AdoptedProcess,
    _server_pool_mod._stop_perf, _server_pool_mod._terminate_proc, _server_pool_mod._wait_until,
)
from server_suite import REPRO_LOCK as _REPRO_LOCK, SuiteJobManager, rounds_root as _rounds_root, list_recent_runs, list_suite_templates, load_defect_ledger, load_run_report  # noqa: E402

RUNNER = Session()
SESSIONS = SessionPool(lambda: RUNNER)
SUITE_JOB = SuiteJobManager()

_server_http_mod = _load_server_sub("server_http")
_server_http_mod.bind_server(globals(), "server")
BoundedHTTPServer = _server_http_mod.BoundedHTTPServer
Handler = _server_http_mod.Handler
main = _server_http_mod.run_server


if __name__ == "__main__":
    main()
