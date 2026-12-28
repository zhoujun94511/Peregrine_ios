"""Suite job manager and run/report/ledger query helpers extracted from tools/launch/server.py."""
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import threading
import time

import core as _core_mod
from regression_report import parse_round

RUN_ID_RE = re.compile(r"^run-[0-9]{8}-[0-9]{6}(?:-[A-Za-z0-9._-]+)?\Z")
REPORT_TEXT_MAX_BYTES = 200_000
# Windows has no SIGKILL; this sentinel asks _signal_group to force-kill the suite process.
_FORCE_KILL = -9


def rounds_root(rounds_dir=None):
    return pathlib.Path(rounds_dir) if rounds_dir is not None else pathlib.Path(_core_mod.ROUNDS_DIR)


_rounds_root = rounds_root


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
            if os.name == "nt":
                self._proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    bufsize=1,
                    env=child_env,
                    creationflags=getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0),
                )
            else:
                self._proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    bufsize=1,
                    env=child_env,
                    start_new_session=True,
                )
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
                    self._signal_group(proc, getattr(signal, "SIGKILL", _FORCE_KILL))

            threading.Thread(target=_escalate, daemon=True).start()
        return self.status()

    @staticmethod
    def _signal_group(proc, sig):
        # The suite runs in its own session on POSIX, so the whole tree (suite workers, cli run, xcodebuild)
        # is signalled together instead of leaving grandchildren attached to the device.
        if os.name == "nt" or not hasattr(os, "killpg"):
            try:
                if sig in (getattr(signal, "SIGKILL", _FORCE_KILL), _FORCE_KILL):
                    proc.kill()
                else:
                    proc.send_signal(getattr(signal, "CTRL_BREAK_EVENT", signal.SIGTERM))
            except (OSError, ValueError):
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


REPRO_LOCK = threading.Lock()
_REPRO_LOCK = REPRO_LOCK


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
