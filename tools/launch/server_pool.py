"""Process lifecycle helpers and multi-device SessionPool extracted from tools/launch/server.py."""
import os
import signal
import json
import re
import socket
import subprocess
import threading
import time

from core import STAMP_RE, UNKNOWN_EXIT


_SERVER_MOD = None


class _NsProxy:
    def __init__(self, ns):
        self._ns = ns

    def __getattr__(self, name):
        try:
            return self._ns[name]
        except KeyError as exc:
            raise AttributeError(name) from exc


def bind_server(ns, mod_name="server"):
    global _SERVER_MOD
    if mod_name == "server" or _SERVER_MOD is None:
        _SERVER_MOD = _NsProxy(ns)


def _server():
    if _SERVER_MOD is not None:
        return _SERVER_MOD
    import server
    return server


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
        if _server()._wait_until(proc, 2):
            break



class SessionPool:
    """Multi-device session pool that preserves the default RUNNER for single-device callers."""

    def __init__(self, default_session):
        self._lock = threading.Lock()
        self._default_source = default_session
        self._by_udid = {}

    @property
    def _default(self):
        return self._default_source() if callable(self._default_source) else self._default_source

    def for_udid(self, udid="", create=True):
        default_sess = self._default
        key = (udid or "").strip()
        if not key:
            return default_sess
        with self._lock:
            default_lock = getattr(default_sess, "lock", None)
            if default_lock is not None:
                with default_lock:
                    default_udid = (default_sess.prefs.get("udid") or "").strip()
                    default_busy = bool(getattr(default_sess, "preparing", False) or getattr(default_sess, "proc", None) is not None)
                    if not default_udid and not default_busy:
                        if create:
                            default_sess.prefs["udid"] = key
                        return default_sess
            else:
                default_udid = (default_sess.prefs.get("udid") or "").strip()
                if not default_udid:
                    return default_sess
            if default_udid == key:
                return default_sess
            session = self._by_udid.get(key)
            if session is not None:
                return session
            if not create:
                # Read/stop paths must never resolve to another device's session.
                return None
        # Create secondary Session outside pool lock to avoid disk I/O under _lock.
        created = _server().Session(adopt=False)
        created.prefs["udid"] = key
        with self._lock:
            return self._by_udid.setdefault(key, created)

    def summaries(self):
        default_sess = self._default
        with self._lock:
            secondary = list(self._by_udid.items())
        items = []
        default_status = default_sess.status()
        items.append({
            "udid": default_status.get("udid") or "",
            "default": True,
            "running": bool(default_status.get("running")),
            "bundleId": default_status.get("bundleId") or "",
            "outcome": default_status.get("outcome") or "",
        })
        for udid, sess in secondary:
            st = sess.status()
            items.append({
                "udid": udid,
                "default": False,
                "running": bool(st.get("running")),
                "bundleId": st.get("bundleId") or "",
                "outcome": st.get("outcome") or "",
            })
        return items




def listen_address():
    host = os.environ.get("PEREGRINE_LAUNCH_HOST") or _server().DEFAULT_HOST
    text = os.environ.get("PEREGRINE_LAUNCH_PORT") or str(_server().DEFAULT_PORT)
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
        with open(_server().STATE_PATH, "r", encoding="utf-8") as handle:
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
        "test": data.get("test") if data.get("test") in _server().TESTS else "explore",
        "shots": data.get("shots") if data.get("shots") in _server().SHOTS_MODES else "off",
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
    import fsutil
    fsutil.atomic_write_text(_server().STATE_PATH, json.dumps(state, ensure_ascii=False, indent=2))


def process_command(pid):
    if pid <= 0 or os.name == "nt":
        return ""
    try:
        code, output, _ = _server().run_command(["ps", "-p", str(pid), "-o", "command="], 5)
    except OSError:
        return ""
    if code != 0:
        return ""
    return output.strip()
