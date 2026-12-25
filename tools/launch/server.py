#!/usr/bin/env python3
"""Local page that fills the bundle id, duration, and throttle, then runs the test on the phone."""

from collections import deque
import hmac
import html
import json
import os
import pathlib
import re
import selectors
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

sys.dont_write_bytecode = True

from core import (  # noqa: E402
    BUNDLE_RE,
    COLLECT_TIMEOUT,
    DURATION_MAX,
    IOS_DIR,
    RUN_DIR,
    SHOTS_MODES,
    STAMP_RE,
    TESTS,
    THROTTLE_MAX,
    UNKNOWN_EXIT,
    WATCHDOG_TIMEOUT_EXIT,
    FieldError,
    HostWatchdog,
    backend,
    check_paths,
    collect_command,
    diagnose_run_log,
    is_simulator,
    is_target,
    keep_runs_count,
    list_apps,
    list_devices,
    new_stamp,
    observation_trace_requested,
    probe_stub,
    prune_runs,
    pull_device_files,
    pull_report,
    read_task_end,
    result_file_errors,
    result_status,
    run_artifacts,
    run_command,
    run_paths,
    signing_team,
    RunOutput,
    spawn_output,
    stub_preflight,
    test_command,
    test_environment,
    tool_path,
    whole_number,
    write_export,
    write_run_status,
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


def listen_address():
    host = os.environ.get("PEREGRINE_LAUNCH_HOST") or DEFAULT_HOST
    text = os.environ.get("PEREGRINE_LAUNCH_PORT") or str(DEFAULT_PORT)
    try:
        port = int(text)
    except ValueError:
        raise SystemExit("PEREGRINE_LAUNCH_PORT 不是整数：%s" % text)
    if port < 1 or port > 65535:
        raise SystemExit("PEREGRINE_LAUNCH_PORT 超出范围：%s" % port)
    return host, port


def lan_address():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("1.1.1.1", 80))
        address = sock.getsockname()[0]
    except OSError:
        return ""
    finally:
        sock.close()
    return "" if address.startswith("127.") else address


def load_state():
    data = {}
    try:
        with open(STATE_PATH, "r", encoding="utf-8") as handle:
            loaded = json.load(handle)
        if isinstance(loaded, dict):
            data = loaded
    except (OSError, json.JSONDecodeError):
        data = {}
    duration = data.get("duration", 1)
    throttle = data.get("throttle", 300)
    dataport = data.get("dataport", 0)
    stamp = str(data.get("stamp") or "")
    if not STAMP_RE.match(stamp):
        match = re.search(r"run-(\d{8}-\d{6})\.log$", str(data.get("logPath") or ""))
        stamp = match.group(1) if match else ""
    return {
        "udid": data.get("udid") if isinstance(data.get("udid"), str) else "",
        "bundleId": data.get("bundleId") if isinstance(data.get("bundleId"), str) else "",
        "duration": duration if isinstance(duration, int) and duration > 0 else 1,
        "throttle": throttle if isinstance(throttle, int) and throttle > 0 else 300,
        "dataport": dataport if isinstance(dataport, int) and 0 <= dataport <= 65535 else 0,
        "pid": data.get("pid") if isinstance(data.get("pid"), int) else 0,
        "logPath": data.get("logPath") if isinstance(data.get("logPath"), str) else "",
        "stamp": stamp,
        "test": data.get("test") if data.get("test") in TESTS else "explore",
        "shots": data.get("shots") if data.get("shots") in SHOTS_MODES else "off",
        "perf": bool(data.get("perf")),
        "traceRequested": data.get("traceRequested") is True,
        # Missing means a state file written before resume-collect. Do not pull again.
        "collected": True if "collected" not in data else bool(data.get("collected")),
        "since": str(data.get("since") or ""),
        "until": str(data.get("until") or ""),
        "exitCode": data.get("exitCode") if type(data.get("exitCode")) is int else None,
        "testExitCode": data.get("testExitCode") if type(data.get("testExitCode")) is int else None,
        "outcome": data.get("outcome") if data.get("outcome") in ("passed", "failed", "incomplete", "unknown", "blocked") else "unknown",
        "task_end_result": data.get("task_end_result") if isinstance(data.get("task_end_result"), str) else None,
        "end_reason": data.get("end_reason") if isinstance(data.get("end_reason"), str) else None,
        "evidence": data.get("evidence") if data.get("evidence") in ("complete", "incomplete", "skipped") else "unknown",
        "evidenceErrors": [item for item in data.get("evidenceErrors", []) if isinstance(item, str)]
        if isinstance(data.get("evidenceErrors", []), list) else [],
        "diagnostics": data.get("diagnostics") if isinstance(data.get("diagnostics"), dict) else None,
        "stubCheck": data.get("stubCheck") if isinstance(data.get("stubCheck"), dict) else None,
    }


def save_state(state):
    os.makedirs(os.path.dirname(STATE_PATH), exist_ok=True)
    temporary = STATE_PATH + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(state, handle, ensure_ascii=False, indent=2)
    os.replace(temporary, STATE_PATH)


def process_command(pid):
    if pid <= 0 or os.name == "nt":
        return ""
    try:
        code, output, _ = run_command(["ps", "-p", str(pid), "-o", "command="], 5)
    except OSError:
        return ""
    if code != 0:
        return ""
    return output.strip()


class Session:
    def __init__(self):
        self.lock = threading.Lock()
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
        self.prefs = load_state()
        self.exit_code = self.prefs.get("exitCode")
        self._adopt()

    @property
    def log(self):
        return "".join(self._log_chunks)

    @log.setter
    def log(self, value):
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
            if host_perf is not None:
                try:
                    host_perf.start(paths["device"])
                    perf_note += "perf host start %s\n" % host_perf.name
                    perf_started = True
                except (OSError, ValueError) as exc:
                    _stop_perf(host_perf)
                    host_perf = None
                    perf_note += "perf host skipped: %s\n" % exc
            with self.lock:
                if self.cancel_preparation:
                    if perf_started and host_perf is not None:
                        _stop_perf(host_perf)
                    raise RuntimeError("启动已取消")
                self._prepared_spawn = (stamp, paths, perf_started)
                try:
                    self._spawn(udid, bundle_id, duration, throttle, dataport, team, test, port, preface, shots, perf, host_perf, perf_note)
                finally:
                    self._prepared_spawn = None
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
            save_state(self.prefs)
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
                    save_state(self.prefs)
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
            save_state(self.prefs)

    def _finish_locked(self):
        if self.proc is not None and self.exit_code is None:
            self.exit_code = self.proc.poll()
            unknown = isinstance(self.proc, _AdoptedProcess)
            self.prefs.update(exitCode=self.exit_code, testExitCode=None if unknown else self.exit_code,
                              outcome="unknown" if unknown else "passed" if self.exit_code == 0 else "failed")
            if self.exit_code is not None and not self.prefs.get("until"):
                self.prefs["until"] = str(time.time())
        self.prefs["pid"] = 0
        save_state(self.prefs)


def _stop_perf(sampler):
    if sampler is not None:
        sampler.stop()


class _AdoptedProcess:
    """A test process still running after the launch page itself restarted."""

    def __init__(self, pid):
        self.pid = pid
        self.returncode = None

    def poll(self):
        if self.returncode is not None:
            return self.returncode
        try:
            os.kill(self.pid, 0)
        except ProcessLookupError:
            self.returncode = UNKNOWN_EXIT
            return self.returncode
        except PermissionError:
            return None
        return None

    def send_signal(self, sig):
        os.kill(self.pid, sig)

    def terminate(self):
        self.send_signal(signal.SIGTERM)

    def kill(self):
        self.send_signal(signal.SIGKILL)

    def wait(self, timeout=None):
        limit = None if timeout is None else float(timeout)
        deadline = None if limit is None else time.time() + limit
        while self.poll() is None:
            if deadline is not None and limit is not None and time.time() >= deadline:
                raise subprocess.TimeoutExpired("xcodebuild", limit)
            time.sleep(0.2)
        code = self.poll()
        return UNKNOWN_EXIT if code is None else code


def _wait_until(proc, seconds):
    try:
        proc.wait(timeout=seconds)
        return True
    except subprocess.TimeoutExpired:
        return False


def _terminate_proc(proc):
    if proc is None or proc.poll() is not None:
        return
    if os.name == "nt":
        steps = ((proc.terminate, proc.terminate), (proc.kill, proc.kill))
    else:
        steps = (
            (lambda: os.killpg(proc.pid, signal.SIGINT), lambda: proc.send_signal(signal.SIGINT)),
            (lambda: os.killpg(proc.pid, signal.SIGTERM), proc.terminate),
            (lambda: os.killpg(proc.pid, signal.SIGKILL), proc.kill),
        )
    for primary, fallback in steps:
        try:
            primary()
        except (ProcessLookupError, OSError):
            try:
                fallback()
            except OSError:
                pass
        if _wait_until(proc, 2):
            break


RUNNER = Session()


class SessionPool:
    """Multi-device session pool that preserves the default RUNNER for single-device callers."""

    def __init__(self, default_session):
        self._lock = threading.Lock()
        self._default = default_session
        self._by_udid = {}

    def for_udid(self, udid=""):
        key = (udid or "").strip()
        if not key:
            return self._default
        with self._lock:
            default_udid = (self._default.prefs.get("udid") or "").strip()
            if not default_udid or default_udid == key:
                return self._default
            session = self._by_udid.get(key)
            if session is None:
                session = Session()
                session.prefs["udid"] = key
                self._by_udid[key] = session
            return session

    def summaries(self):
        with self._lock:
            items = []
            default_status = self._default.status()
            items.append({
                "udid": default_status.get("udid") or "",
                "default": True,
                "running": bool(default_status.get("running")),
                "bundleId": default_status.get("bundleId") or "",
                "outcome": default_status.get("outcome") or "",
            })
            for udid, sess in self._by_udid.items():
                st = sess.status()
                items.append({
                    "udid": udid,
                    "default": False,
                    "running": bool(st.get("running")),
                    "bundleId": st.get("bundleId") or "",
                    "outcome": st.get("outcome") or "",
                })
            return items


SESSIONS = SessionPool(RUNNER)


def _rounds_root(rounds_dir=None):
    return pathlib.Path(rounds_dir) if rounds_dir is not None else pathlib.Path(DEFAULT_ROUNDS_DIR)


class SuiteJobManager:
    """Managed single background suite_runner.py process for Web UI one-click regression."""

    def __init__(self):
        self._lock = threading.Lock()
        self._proc = None
        self._suite_file = ""
        self._started_at = 0.0
        self._exit_code = None
        self._lines = []

    def _suites_dir(self):
        return pathlib.Path(__file__).resolve().parent / "suites"

    def start(self, suite_file, webhook="", all_devices=True, retries=1):
        name = os.path.basename(str(suite_file or "").strip())
        if not name.endswith(".json"):
            raise ValueError("请选择有效的 .json 套件模板")
        cfg_path = self._suites_dir() / name
        if not cfg_path.is_file():
            raise FileNotFoundError(f"找不到套件模板：{name}")
        with self._lock:
            if self._proc is not None and self._proc.poll() is None:
                raise RuntimeError(f"已有套件正在运行：{self._suite_file}")
            cmd = [
                sys.executable,
                str(pathlib.Path(__file__).resolve().parent / "cli.py"),
                "suite",
                "--config", str(cfg_path),
                "--retries", str(max(0, min(int(retries or 0), 3))),
            ]
            if all_devices:
                cmd.append("--all-devices")
            child_env = dict(os.environ)
            if webhook:
                # The webhook URL is never accepted from the request: it would let a caller
                # exfiltrate reports to an arbitrary host. Only the operator-configured one is used,
                # passed via the child's environment so it stays out of `ps` output.
                configured = (os.environ.get("PEREGRINE_SUITE_WEBHOOK") or "").strip()
                if configured:
                    child_env["PEREGRINE_SUITE_WEBHOOK"] = configured
            else:
                child_env.pop("PEREGRINE_SUITE_WEBHOOK", None)
            popen_kwargs = {
                "stdout": subprocess.PIPE,
                "stderr": subprocess.STDOUT,
                "text": True,
                "bufsize": 1,
                "env": child_env,
            }
            if os.name == "nt":
                popen_kwargs["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP
                self._proc = subprocess.Popen(cmd, **popen_kwargs)
            else:
                self._proc = subprocess.Popen(cmd, start_new_session=True, **popen_kwargs)
            self._suite_file = name
            self._started_at = time.time()
            self._exit_code = None
            self._lines = [f"[suite] started {name}"]
            proc = self._proc

        def _pump():
            try:
                if proc.stdout is not None:
                    for raw in proc.stdout:
                        line = raw.rstrip("\r\n")
                        with self._lock:
                            self._lines.append(line)
                            if len(self._lines) > 80:
                                self._lines = self._lines[-80:]
            finally:
                rc = proc.wait()
                with self._lock:
                    if self._proc is proc:
                        self._exit_code = rc

        threading.Thread(target=_pump, daemon=True).start()
        return self.status()

    def stop(self):
        with self._lock:
            proc = self._proc
            running = proc is not None and proc.poll() is None
            if running:
                self._lines.append("[suite] stop requested")
        if running:
            self._signal_group(proc, signal.SIGTERM)

            def _escalate():
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    self._signal_group(proc, signal.SIGKILL)

            threading.Thread(target=_escalate, daemon=True).start()
        return self.status()

    @staticmethod
    def _signal_group(proc, sig):
        # The suite runs in its own session, so the whole tree (suite workers, cli run, xcodebuild)
        # is signalled together instead of leaving grandchildren attached to the device.
        if os.name == "nt":
            try:
                if sig == getattr(signal, "SIGKILL", None):
                    proc.kill()
                else:
                    proc.send_signal(signal.CTRL_BREAK_EVENT)
            except OSError:
                try:
                    proc.terminate()
                except OSError:
                    pass
            return
        try:
            os.killpg(os.getpgid(proc.pid), sig)
        except (ProcessLookupError, PermissionError, OSError):
            try:
                proc.send_signal(sig)
            except OSError:
                pass

    def status(self):
        with self._lock:
            running = self._proc is not None and self._proc.poll() is None
            return {
                "running": running,
                "suite_file": self._suite_file,
                "started_at": self._started_at,
                "exit_code": None if running else self._exit_code,
                "log_tail": list(self._lines[-40:]),
            }


SUITE_JOB = SuiteJobManager()
_REPRO_LOCK = threading.Lock()


def list_suite_templates(suites_dir=None):
    root = pathlib.Path(suites_dir) if suites_dir is not None else (pathlib.Path(__file__).resolve().parent / "suites")
    if not root.is_dir():
        return []
    out = []
    for p in sorted(root.glob("*.json")):
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError):
            continue
        apps = data.get("apps") if isinstance(data, dict) else []
        out.append({
            "name": data.get("name") or p.stem,
            "file": p.name,
            "path": str(p),
            "description": data.get("description") or "",
            "app_count": len(apps) if isinstance(apps, list) else 0,
        })
    return out


def load_defect_ledger(rounds_dir=None):
    path = _rounds_root(rounds_dir) / "defect-ledger.json"
    if not path.is_file():
        return {"total": 0, "items": []}
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        items = list(raw.values()) if isinstance(raw, dict) else []
        from models import resolve_app_name
        for it in items:
            if isinstance(it, dict) and not it.get("app_name"):
                it["app_name"] = resolve_app_name(it.get("bundle_id") or "")
        items.sort(key=lambda x: (str(x.get("last_seen") or ""), int(x.get("seen_count") or 0)), reverse=True)
        return {"total": len(items), "items": items}
    except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError, ImportError):
        return {"total": 0, "items": []}


def list_recent_runs(limit=30, rounds_dir=None):
    root = _rounds_root(rounds_dir)
    if not root.is_dir():
        return []
    dirs = [
        p for p in root.iterdir()
        if p.is_dir() and RUN_ID_RE.match(p.name)
    ]
    dirs.sort(key=lambda p: p.name, reverse=True)
    results = []
    for round_dir in dirs[: max(1, min(int(limit), 200))]:
        try:
            row = parse_round(round_dir)
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
            continue
        results.append(row)
    return results


def load_run_report(run_id, rounds_dir=None):
    if not run_id or not RUN_ID_RE.match(run_id):
        raise ValueError("无效的 run_id")
    round_dir = _rounds_root(rounds_dir) / run_id
    if not round_dir.is_dir():
        raise FileNotFoundError("找不到轮次 %s" % run_id)
    summary = parse_round(round_dir)
    perf_path = round_dir / "device" / "perf-report.txt"
    crash_path = round_dir / "crash" / "crash-report.md"
    perf_text = ""
    crash_text = ""
    if perf_path.is_file():
        perf_text = perf_path.read_text(encoding="utf-8", errors="ignore")[:REPORT_TEXT_MAX_BYTES]
    if crash_path.is_file():
        crash_text = crash_path.read_text(encoding="utf-8", errors="ignore")[:REPORT_TEXT_MAX_BYTES]
    return {
        "summary": summary,
        "perf_report": perf_text,
        "crash_report": crash_text,
    }


# noinspection PyPep8Naming
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        route = urlparse(self.path).path
        if route in STATIC_PAGES:
            self._send_file(*STATIC_PAGES[route])
            return
        if route.startswith("/api/") and not self._authorized():
            self._send_json(401, {"error": "缺少或无效的访问令牌"})
            return
        if route == "/api/devices":
            self._send_devices()
            return
        if route == "/api/apps":
            self._send_apps()
            return
        if route == "/api/status":
            self._send_json(200, self._session_from_query().status())
            return
        if route == "/api/sessions":
            self._send_json(200, {"sessions": SESSIONS.summaries()})
            return
        if route == "/api/runs":
            self._send_runs()
            return
        if route == "/api/suites":
            self._send_json(200, {"suites": list_suite_templates()})
            return
        if route == "/api/suite/status":
            self._send_json(200, SUITE_JOB.status())
            return
        if route == "/api/defects":
            self._send_json(200, load_defect_ledger())
            return
        if route == "/api/visual-diff":
            self._send_visual_diff()
            return
        if route.startswith("/api/suite-reports/"):
            name = route[len("/api/suite-reports/"):].strip("/")
            m_repro = re.match(r"^(run-[0-9]{8}-[0-9]{6}(?:-[A-Za-z0-9._-]+)?)/repro-report\.html$", name)
            if m_repro:
                self._send_run_repro(m_repro.group(1))
                return
            self._send_suite_report_html(name)
            return
        if route == "/api/trends":
            self._send_json(200, build_trends(_rounds_root()))
            return
        if route == "/api/trends/html":
            body = render_trends_html(build_trends(_rounds_root())).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(body)
            return
        if route.startswith("/api/runs/") and route.endswith("/report"):
            run_id = route[len("/api/runs/"):-len("/report")].strip("/")
            self._send_run_report(run_id)
            return
        if route.startswith("/api/runs/") and route.endswith("/repro"):
            run_id = route[len("/api/runs/"):-len("/repro")].strip("/")
            self._send_run_repro(run_id)
            return
        if route.startswith("/api/runs/") and route.endswith("/memory"):
            run_id = route[len("/api/runs/"):-len("/memory")].strip("/")
            self._send_run_memory(run_id)
            return
        if route == "/api/log":
            self._send_log()
            return
        if route == "/api/export":
            self._send_export()
            return
        if route == "/api/stub":
            self._send_stub()
            return
        self._send_json(404, {"error": "没有这个地址"})

    def do_POST(self):
        route = urlparse(self.path).path
        if route.startswith("/api/") and not self._authorized():
            self._send_json(401, {"error": "缺少或无效的访问令牌"})
            return
        if route == "/api/start":
            self._start()
            return
        if route == "/api/stop":
            self._send_json(200, self._session_from_query().stop())
            return
        if route == "/api/defects/status":
            self._update_defect_status()
            return
        if route == "/api/login-resume":
            self._send_login_resume()
            return
        if route == "/api/suite/start":
            self._start_suite_job()
            return
        if route == "/api/suite/stop":
            self._send_json(200, SUITE_JOB.stop())
            return
        self._send_json(404, {"error": "没有这个地址"})

    def _session_from_query(self):
        query = parse_qs(urlparse(self.path).query)
        udid = (query.get("udid") or [""])[0]
        return SESSIONS.for_udid(udid)

    def _send_runs(self):
        query = parse_qs(urlparse(self.path).query)
        raw_limit = (query.get("limit") or ["30"])[0]
        try:
            limit = max(1, min(int(raw_limit), 200))
        except ValueError:
            limit = 30
        self._send_json(200, {"runs": list_recent_runs(limit=limit)})

    def _send_run_report(self, run_id):
        try:
            payload = load_run_report(run_id)
        except ValueError as exc:
            self._send_json(400, {"error": str(exc)})
            return
        except FileNotFoundError as exc:
            self._send_json(404, {"error": str(exc)})
            return
        self._send_json(200, payload)

    def _send_suite_report_html(self, name):
        import re
        if not name or not re.fullmatch(r"(?:suite-report-[0-9A-Za-z_-]+|trend-report)\.html", name):
            self._send_json(400, {"error": "非法的报告文件名"})
            return
        target = _rounds_root() / name
        if not target.is_file():
            self._send_json(404, {"error": f"找不到报告：{name}"})
            return
        body = target.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def _send_visual_diff(self):
        query = parse_qs(urlparse(self.path).query)
        before_id = (query.get("before") or [""])[0].strip()
        after_id = (query.get("after") or [""])[0].strip()
        if not before_id or not after_id or "/" in before_id or "/" in after_id or ".." in before_id or ".." in after_id:
            self._send_json(400, {"error": "需要合法的 before 与 after 运行 ID"})
            return
        root = _rounds_root()
        before_dir = root / before_id
        after_dir = root / after_id
        if not before_dir.is_dir() or not after_dir.is_dir():
            self._send_json(404, {"error": "找不到指定的 before 或 after 运行目录"})
            return
        import visual_diff
        res = visual_diff.compare_rounds(before_dir, after_dir)
        body = pathlib.Path(res["html_path"]).read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self):
        """Read a small JSON object body; raises ValueError (mapped to HTTP 400) on any malformed input."""
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except (TypeError, ValueError):
            raise ValueError("Content-Length 不是整数")
        if length < 0:
            raise ValueError("Content-Length 不能为负数")
        if length > START_BODY_LIMIT:
            raise ValueError("请求体过大")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise ValueError("请求不是 JSON")
        if not isinstance(payload, dict):
            raise ValueError("请求必须是 JSON 对象")
        return payload

    def _update_defect_status(self):
        import defect_ledger
        try:
            data = self._read_json_body()
            sig = str(data.get("signature") or "").strip()
            new_status = str(data.get("status") or "").strip()
            updated = defect_ledger.set_defect_status(_rounds_root() / "defect-ledger.json", sig, new_status)
        except (ValueError, KeyError, FileNotFoundError) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        self._send_json(200, {"ok": True, "item": updated})

    def _start_suite_job(self):
        try:
            body = self._read_json_body()
            st = SUITE_JOB.start(
                body.get("suite_file"),
                webhook=bool(body.get("notify")),
                all_devices=bool(body.get("all_devices", True)),
                retries=int(body.get("retries", 1)),
            )
        except (ValueError, TypeError, FileNotFoundError) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        except RuntimeError as exc:
            self._send_json(409, {"error": str(exc)})
            return
        self._send_json(200, st)

    def _send_login_resume(self):
        import urllib.request
        # Port: an explicit `port` in the request wins; otherwise the forward that
        # `cli.py run --pause-for-login` registered for the active run is used.
        port = 0
        try:
            body = self._read_json_body()
            port = int(body.get("port") or 0)
        except (ValueError, TypeError):
            port = 0
        if not port:
            try:
                info = json.loads(pathlib.Path(RUN_DIR, "login-resume.json").read_text(encoding="utf-8"))
                port = int(info["local_port"])
            except (OSError, ValueError, KeyError, TypeError):
                self._send_json(409, {"ok": False, "error": "当前没有处于等待登录的运行（需要 --pause-for-login）"})
                return
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}/command",
            data=json.dumps({"act": "LOGIN_DONE"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=2.0) as resp:
                self._send_json(200, {"ok": True, "status": resp.status, "port": port})
        except (OSError, ValueError) as exc:
            self._send_json(502, {"ok": False, "port": port, "error": "Runner 命令通道不可达：%s" % exc})

    def _send_run_memory(self, run_id):
        if not run_id or not RUN_ID_RE.match(run_id):
            self._send_json(400, {"error": "无效的 run_id"})
            return
        round_dir = _rounds_root() / run_id
        if not round_dir.is_dir():
            self._send_json(404, {"error": "找不到轮次 %s" % run_id})
            return
        import memory_diagnose
        self._send_json(200, memory_diagnose.diagnose_round(round_dir))

    def _send_run_repro(self, run_id):
        if not run_id or not RUN_ID_RE.match(run_id):
            self._send_json(400, {"error": "无效的 run_id"})
            return
        round_dir = _rounds_root() / run_id
        if not round_dir.is_dir():
            self._send_json(404, {"error": "找不到轮次 %s" % run_id})
            return
        try:
            cached = round_dir / "repro-report.html"
            inputs = [p for p in (round_dir / "device" / "peregrine-events.jsonl", round_dir / "device" / "peregrine-shots.zip") if p.is_file()]
            fresh = cached.is_file() and inputs and cached.stat().st_mtime >= max(p.stat().st_mtime for p in inputs)
            if not fresh:
                with _REPRO_LOCK:  # one generation per process at a time; concurrent GETs reuse the result
                    fresh_again = cached.is_file() and cached.stat().st_mtime >= max((p.stat().st_mtime for p in inputs), default=0)
                    if not fresh_again:
                        generate_repro_report(round_dir)
            html_bytes = cached.read_bytes()
        except OSError as exc:
            self._send_json(500, {"error": "生成复现报告失败：%s" % exc})
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(html_bytes)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(html_bytes)

    def _send_devices(self):
        try:
            devices = list_devices()
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(500, {"error": str(exc)})
            return
        body = RUNNER.status()
        body["devices"] = devices
        self._send_json(200, body)

    def _authorized(self):
        expected = os.environ.get("PEREGRINE_LAUNCH_TOKEN") or ""
        if not expected:
            return True
        provided = self.headers.get("X-Peregrine-Token") or ""
        if not provided:
            auth = self.headers.get("Authorization") or ""
            if auth.startswith("Bearer "):
                provided = auth[7:].strip()
        if not provided:
            query = parse_qs(urlparse(self.path).query)
            provided = (query.get("token") or [""])[0]
        return hmac.compare_digest(provided, expected)

    def _send_apps(self):
        query = parse_qs(urlparse(self.path).query)
        udid = (query.get("udid") or [""])[0]
        if not is_target(udid):
            self._send_json(400, {"error": "无效的设备标识" if udid else "先选择一台设备"})
            return
        try:
            apps = list_apps(udid)
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(500, {"error": str(exc)})
            return
        self._send_json(200, {"apps": apps})

    def _start(self):
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except (TypeError, ValueError):
            self._send_json(400, {"error": "Content-Length 不是整数"})
            return
        if length < 0:
            self._send_json(400, {"error": "Content-Length 不能为负数"})
            return
        if length > START_BODY_LIMIT:
            self._send_json(413, {"error": "请求体过大"})
            return
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._send_json(400, {"error": "请求不是 JSON"})
            return
        if not isinstance(payload, dict):
            self._send_json(400, {"error": "请求必须是 JSON 对象"})
            return
        try:
            session = SESSIONS.for_udid(payload.get("udid") or "")
            status = session.start(
                payload.get("udid") or "",
                payload.get("bundleId") or "",
                payload.get("duration"),
                payload.get("throttle"),
                payload.get("dataport"),
                payload.get("test") or "explore",
                payload.get("shots") or "off",
                payload.get("perf") is True,
            )
        except FieldError as exc:
            self._send_json(400, {"error": str(exc), "field": exc.field})
            return
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        self._send_json(200, status)

    def _send_log(self):
        query = parse_qs(urlparse(self.path).query)
        download = (query.get("download") or [""])[0] in ("1", "true", "yes")
        session = self._session_from_query()
        if download:
            log_path = session.log_file_path()
            if log_path:
                headers_sent = False
                try:
                    with open(log_path, "rb") as handle:
                        remaining = os.fstat(handle.fileno()).st_size
                        headers_sent = True
                        self.send_response(200)
                        self.send_header("Content-Type", "text/plain; charset=utf-8")
                        self.send_header("Content-Length", str(remaining))
                        self.send_header("Content-Disposition", 'attachment; filename="peregrine-run.log"')
                        self.end_headers()
                        while remaining > 0:
                            chunk = handle.read(min(65536, remaining))
                            if not chunk:
                                break
                            self.wfile.write(chunk)
                            remaining -= len(chunk)
                    return
                except OSError:
                    if headers_sent:
                        return
        text = session.log_text(max_bytes=0 if download else API_LOG_MAX_BYTES)
        data = text.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        if download:
            self.send_header("Content-Disposition", 'attachment; filename="peregrine-run.log"')
        self.end_headers()
        self.wfile.write(data)

    def _send_stub(self):
        query = parse_qs(urlparse(self.path).query)
        value = lambda key: (query.get(key) or [""])[0]
        try:
            check = RUNNER.check_stub(value("udid"), value("bundleId"), value("dataport"))
        except FieldError as exc:
            self._send_json(400, {"error": str(exc), "field": exc.field})
            return
        except (RuntimeError, subprocess.TimeoutExpired) as exc:
            self._send_json(400, {"error": str(exc)})
            return
        self._send_json(200, check)

    def _send_export(self):
        try:
            stamp = self._session_from_query().export_stamp()
        except RuntimeError as exc:
            self._send_json(409, {"error": str(exc)})
            return
        with tempfile.TemporaryFile() as handle:
            try:
                write_export(stamp, handle)
            except OSError as exc:
                self._send_json(500, {"error": "打包失败：%s" % exc})
                return
            size = handle.tell()
            handle.seek(0)
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", 'attachment; filename="peregrine-run-%s.zip"' % stamp)
            self.end_headers()
            while True:
                block = handle.read(1 << 20)
                if not block:
                    break
                self.wfile.write(block)

    def _send_file(self, path, content_type):
        try:
            with open(path, "rb") as handle:
                data = handle.read()
        except OSError:
            self._send_json(500, {"error": "页面文件打不开"})
            return
        token = os.environ.get("PEREGRINE_LAUNCH_TOKEN") or ""
        client_host = (self.client_address[0] if getattr(self, "client_address", None) else "")
        if token and content_type.startswith("text/html") and client_host in ("127.0.0.1", "::1"):
            meta = ('<meta name="peregrine-token" content="%s">' % html.escape(token, quote=True)).encode("utf-8")
            data = data.replace(b"</head>", meta + b"</head>", 1)
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(data)

    def _send_json(self, status, payload):
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        return


class BoundedHTTPServer(ThreadingHTTPServer):
    """ThreadingHTTPServer with a bounded worker semaphore to prevent thread explosion."""

    daemon_threads = True
    max_concurrent_requests = 32

    def __init__(self, server_address, RequestHandlerClass, bind_and_activate=True):
        self._request_slots = threading.BoundedSemaphore(self.max_concurrent_requests)
        super().__init__(server_address, RequestHandlerClass, bind_and_activate=bind_and_activate)

    def process_request(self, request, client_address):
        if not self._request_slots.acquire(blocking=False):
            try:
                body = b'{"error":"server busy, retry later"}'
                request.sendall(
                    b"HTTP/1.1 503 Service Unavailable\r\n"
                    b"Content-Type: application/json; charset=utf-8\r\n"
                    + ("Content-Length: %d\r\n" % len(body)).encode("ascii")
                    + b"Connection: close\r\n\r\n"
                    + body
                )
            except OSError:
                pass
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except (RuntimeError, OSError):
            self._request_slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._request_slots.release()


def main():
    tool_path()
    os.makedirs(RUN_DIR, exist_ok=True)
    host, port = listen_address()
    # noinspection PyTypeChecker
    server = BoundedHTTPServer((host, port), Handler)
    local = "http://127.0.0.1:%s/" % port
    print("Peregrine 启动页 %s（%s）" % (local, backend()), flush=True)
    if host not in ("127.0.0.1", "::1"):
        lan = lan_address()
        if lan:
            print("局域网 %s" % ("http://%s:%s/" % (lan, port)), flush=True)
        elif host == "0.0.0.0":
            print("局域网 http://<本机局域网地址>:%s/" % port, flush=True)
        else:
            print("局域网 %s" % ("http://%s:%s/" % (host, port)), flush=True)
        if not (os.environ.get("PEREGRINE_LAUNCH_TOKEN") or "").strip():
            print("安全提示：当前监听局域网且未设置 PEREGRINE_LAUNCH_TOKEN，建议设置鉴权口令或使用 PEREGRINE_LAUNCH_HOST=127.0.0.1", flush=True)
    skip_browser = os.environ.get("PEREGRINE_LAUNCH_NO_BROWSER")
    if skip_browser != "1":
        threading.Timer(0.4, lambda: webbrowser.open(local)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n启动页已关闭")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
