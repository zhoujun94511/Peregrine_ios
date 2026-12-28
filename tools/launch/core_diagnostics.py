"""Run log diagnostics, HostWatchdog, and task_end / run-status helpers extracted from tools/launch/core.py."""
from datetime import datetime
import json
import math
import os
import sys
import time

LAUNCH_DIR = os.path.dirname(os.path.abspath(__file__))
BLOCKED_END_REASONS = frozenset(("paywall_exit_exhausted", "paywall_exit_unverified", "image_preview_exhausted", "form_exit_exhausted"))
EVIDENCE_INCOMPLETE_EXIT = 74
UNKNOWN_EXIT = 70
WATCHDOG_TIMEOUT_EXIT = 124
HOST_WATCHDOG_GRACE_DEFAULT = 300.0
HOST_WATCHDOG_STALL_DEFAULT = 180.0
HOST_WATCHDOG_PULSE_GRACE = 30.0

def read_task_end(path, bundle_id, since, until):
    """Return terminal fields only for one unambiguous task in this host run.

    Call only after this collection acquired the event file. Paths and orphan
    task_end records cannot establish identity; missing/ambiguous old logs add
    no terminal fields and retain the existing process/evidence interpretation.
    """
    try:
        lower, upper = float(since), float(until)
    except (TypeError, ValueError, OverflowError):
        return {}
    if not bundle_id or not math.isfinite(lower) or not math.isfinite(upper) or lower > upper:
        return {}

    def moment(event):
        try:
            value = datetime.fromisoformat(event["timestamp"].replace("Z", "+00:00"))
            return value.timestamp() if value.tzinfo is not None else None
        except (KeyError, TypeError, AttributeError, ValueError, OverflowError, OSError):
            return None

    def unique_keys(pairs):
        value = {}
        for key, item in pairs:
            if key in value:
                raise ValueError("duplicate event key")
            value[key] = item
        return value

    starts, ends = {}, {}
    try:
        with open(path, encoding="utf-8") as handle:
            for number, raw in enumerate(handle):
                if not raw.strip():
                    continue
                event = json.loads(raw, object_pairs_hook=unique_keys)
                if not isinstance(event, dict):
                    return {}
                kind = event.get("event_type")
                if kind not in ("task_start", "task_end"):
                    continue
                task = event.get("task_id")
                if not isinstance(task, str) or not task.strip():
                    return {}
                (starts if kind == "task_start" else ends).setdefault(task, []).append((number, event))
    except (OSError, ValueError, UnicodeError, RecursionError):
        return {}
    matches = [(task, number, event) for task, rows in starts.items() for number, event in rows
               if event.get("result") == bundle_id and moment(event) is not None
               and lower <= moment(event) <= upper]
    if len(matches) != 1:
        return {}
    task, start_line, start = matches[0]
    terminal = ends.get(task, [])
    if len(starts[task]) != 1 or len(terminal) != 1:
        return {}
    end_line, end = terminal[0]
    ended = moment(end)
    if end_line <= start_line or ended is None or not moment(start) <= ended <= upper:
        return {}
    fields = {"task_end_result": end.get("result"), "end_reason": end.get("end_reason")}
    if any(value is not None and (not isinstance(value, str) or not value.strip()) for value in fields.values()):
        return {}
    if (all(value is not None for value in fields.values()) and fields["task_end_result"] != fields["end_reason"]
            and any(value in BLOCKED_END_REASONS for value in fields.values())):
        return {}
    return fields if any(value is not None for value in fields.values()) else {}


AUTOMATION_GATE_PATTERNS = (
    "timed out while enabling automation mode",
    "failed to enable automation mode",
    "developer mode disabled",
    "enable developer mode",
)


def _load_jsonl_events(path, max_bytes=2 * 1024 * 1024):
    if not path or not os.path.isfile(path):
        return []
    if max_bytes is None or max_bytes <= 0:
        events = []
        try:
            with open(path, "r", encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    line = line.strip()
                    if not line.startswith("{"):
                        continue
                    try:
                        row = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if isinstance(row, dict):
                        events.append(row)
        except OSError:
            return []
        return events
    try:
        size = os.path.getsize(path)
        head_raw = b""
        with open(path, "rb") as handle:
            truncated = False
            if size > max_bytes:
                head_raw = handle.read(16 * 1024)
                handle.seek(size - max_bytes)
                truncated = True
            raw = handle.read()
    except OSError:
        return []
    tail_events = []
    if truncated:
        newline = raw.find(b"\n")
        raw = raw[newline + 1:] if newline >= 0 else b""
    text = raw.decode("utf-8", errors="replace")
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(row, dict):
            tail_events.append(row)
    if not (truncated and head_raw):
        return tail_events
    tail_has_start = any(row.get("event_type") == "task_start" for row in tail_events)
    if tail_has_start:
        return tail_events
    tail_task_ids = {row.get("task_id") for row in tail_events if isinstance(row.get("task_id"), str) and row.get("task_id")}
    head_starts = []
    # Preserve task_start context from the beginning of long-running event logs only when task_id matches.
    for line in head_raw.decode("utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(row, dict) and row.get("event_type") == "task_start":
            tid = row.get("task_id")
            if not tail_task_ids or tid in tail_task_ids:
                head_starts.append(row)
    return (head_starts[-1:] if head_starts else []) + tail_events


def _read_tail_text(path, max_bytes=256 * 1024):
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as handle:
            if max_bytes and size > max_bytes:
                handle.seek(size - max_bytes)
            raw = handle.read()
        return raw.decode("utf-8", errors="replace")
    except OSError:
        return ""


def _parse_nonnegative_float(value, default):
    text = str(value or "").strip()
    if not text:
        return default
    try:
        parsed = float(text)
    except ValueError:
        return default
    return parsed if math.isfinite(parsed) and parsed >= 0 else default


class HostWatchdog:
    """Host-side wall-clock and output-silence/pulse-stall guard for hung XCTest runs."""

    def __init__(
        self,
        *,
        duration_minutes=0,
        grace_seconds=HOST_WATCHDOG_GRACE_DEFAULT,
        stall_seconds=HOST_WATCHDOG_STALL_DEFAULT,
        pulse_stall_grace=HOST_WATCHDOG_PULSE_GRACE,
        started_at=None,
    ):
        now = time.monotonic() if started_at is None else float(started_at)
        self.started_at = now
        self.last_output_at = now
        self.pulse_stalled_at = None
        self.duration_minutes = max(0, int(duration_minutes or 0))
        self.grace_seconds = float(grace_seconds) if grace_seconds is not None else 0.0
        self.stall_seconds = float(stall_seconds) if stall_seconds is not None else 0.0
        self.pulse_stall_grace = float(pulse_stall_grace) if pulse_stall_grace is not None else 0.0
        self.wall_deadline = (
            self.started_at + self.duration_minutes * 60.0 + self.grace_seconds
            if self.duration_minutes > 0 and self.grace_seconds > 0
            else None
        )
        self.triggered_reason = ""

    @classmethod
    def from_environment(cls, environment=None, *, duration_minutes=0, started_at=None):
        env = os.environ if environment is None else environment
        grace = _parse_nonnegative_float(env.get("PEREGRINE_HOST_WATCHDOG_GRACE_SECONDS"), HOST_WATCHDOG_GRACE_DEFAULT)
        stall = _parse_nonnegative_float(env.get("PEREGRINE_HOST_STALL_SECONDS"), HOST_WATCHDOG_STALL_DEFAULT)
        return cls(
            duration_minutes=duration_minutes,
            grace_seconds=grace,
            stall_seconds=stall,
            pulse_stall_grace=HOST_WATCHDOG_PULSE_GRACE,
            started_at=started_at,
        )

    _PULSE_RECOVERY_MARKERS = (
        "ui source ",
        "element ",
        "operate ",
        "return app to foreground",
        "explore score",
        "test case",
        "test succeeded",
        "test failed",
    )

    def note_output(self, text, now=None):
        stamp = time.monotonic() if now is None else float(now)
        if text:
            self.last_output_at = stamp
            lowered = text.lower()
            if "run pulse stalled" in lowered:
                if self.pulse_stalled_at is None:
                    self.pulse_stalled_at = stamp
            elif self.pulse_stalled_at is not None and any(m in lowered for m in self._PULSE_RECOVERY_MARKERS):
                self.pulse_stalled_at = None

    def check(self, now=None):
        if self.triggered_reason:
            return self.triggered_reason
        stamp = time.monotonic() if now is None else float(now)
        if self.wall_deadline is not None and stamp >= self.wall_deadline:
            self.triggered_reason = "wall_clock_deadline"
            return self.triggered_reason
        if (
            self.pulse_stalled_at is not None
            and self.pulse_stall_grace > 0
            and (stamp - self.pulse_stalled_at) >= self.pulse_stall_grace
        ):
            self.triggered_reason = "pulse_stalled"
            return self.triggered_reason
        if self.stall_seconds > 0 and (stamp - self.last_output_at) >= self.stall_seconds:
            self.triggered_reason = "output_silence"
            return self.triggered_reason
        return ""


def diagnose_run_log(log_path, *, events_path=None, test_exit_code=None, budget_seconds=8.0, observed_at=None):
    """Read-only host diagnostics: detect iOS automation-mode blocks, watchdog timeouts, and inflight actions."""
    if LAUNCH_DIR not in sys.path:
        sys.path.insert(0, LAUNCH_DIR)
    from run_health import exploration_yield_summary, inflight_actions

    result = {}
    if log_path and os.path.isfile(log_path):
        tail = _read_tail_text(log_path, 256 * 1024)
        lowered = tail.lower()
        if any(pattern in lowered for pattern in AUTOMATION_GATE_PATTERNS) or (
            test_exit_code == 65 and "automation mode" in lowered
        ):
            result["blocker"] = "system_automation_gate"
            result["blocker_message"] = (
                "真机自动化模式（Automation Mode）授权超时或被系统阻断，"
                "请解锁真机并确认设备已启用 Developer Mode / UI Automation 后重试"
            )
        elif "host watchdog timeout:" in lowered or test_exit_code == WATCHDOG_TIMEOUT_EXIT:
            reason = "unknown"
            for line in reversed(tail.splitlines()):
                low = line.lower()
                marker = "host watchdog timeout:"
                idx = low.find(marker)
                if idx >= 0:
                    reason = line[idx + len(marker):].strip() or reason
                    break
            result["blocker"] = "host_watchdog_timeout"
            result["blocker_reason"] = reason
            result["blocker_message"] = (
                "宿主看门狗检测到 Runner/XCTest 长时间无响应或超出总时长上限（%s），已自动中止并保留现场日志" % reason
            )
    if events_path and os.path.isfile(events_path):
        max_bytes = None if test_exit_code is not None else 2 * 1024 * 1024
        events = _load_jsonl_events(events_path, max_bytes=max_bytes)
        if events:
            inflight = inflight_actions(events, observed_at=observed_at, budget_seconds=budget_seconds)
            if inflight:
                result["inflight_actions"] = inflight
                result["over_budget_actions"] = sum(1 for item in inflight if item.get("over_budget"))
            yield_summary = exploration_yield_summary(events)
            if (
                yield_summary.get("relaunch_yield", {}).get("windows", 0) > 0
                or yield_summary.get("replay_target_work", {}).get("total", 0) > 0
            ):
                result["exploration_yield"] = yield_summary
            stub_obs = 0
            stub_truncated = 0
            hit_requests = 0
            hit_known = 0
            for ev in events:
                if ev.get("event_type") != "observation_source":
                    continue
                if ev.get("source") != "stub":
                    continue
                stub_obs += 1
                probe = ev.get("source_probe") or ev.get("source_diagnostics")
                if isinstance(probe, dict):
                    if probe.get("truncated") is True:
                        stub_truncated += 1
                    reqs = probe.get("requests")
                    known = (probe.get("target") or 0) + (probe.get("blocked") or 0)
                    if isinstance(reqs, int) and reqs > 0:
                        hit_requests += reqs
                        hit_known += int(known)
            if stub_obs > 0:
                result["stub_diagnostics"] = {
                    "observations": stub_obs,
                    "truncated": stub_truncated,
                    "hit_test_requests": hit_requests,
                    "hit_test_known": hit_known,
                    "hit_test_rate": round(hit_known / hit_requests, 3) if hit_requests > 0 else None,
                }
    return result


def result_status(test_exit_code, evidence, errors=(), unknown=False, *, task_end=None, diagnostics=None):
    """A confirmed exploration block changes outcome, never the process exit code.

    Collection errors and unknown/failed test processes retain their own status.
    """
    code = UNKNOWN_EXIT if test_exit_code is None else test_exit_code
    if code == 0 and evidence == "incomplete":
        code = EVIDENCE_INCOMPLETE_EXIT
    terminal = {key: (task_end or {}).get(key) for key in ("task_end_result", "end_reason")}
    blocked = any(value in BLOCKED_END_REASONS for value in terminal.values())
    outcome = ("unknown" if unknown or test_exit_code is None else
               "blocked" if test_exit_code == 0 and blocked else
               "incomplete" if evidence == "incomplete" else "passed" if code == 0 else "failed")
    payload = {"version": 1, "outcome": outcome, "test_exit_code": test_exit_code,
               "exit_code": code, "evidence": evidence, "errors": list(errors),
               **terminal,
               "export_note": "Archive export is not a test pass. Evidence status describes requested collection, not build identity or exploration coverage. Inspect this status and the original log."}
    if diagnostics:
        payload["diagnostics"] = diagnostics
    return payload


def write_run_status(log_path, status):
    path = os.path.join(os.path.dirname(log_path), "run-status.json")
    temporary = path + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(status, handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    os.replace(temporary, path)


load_jsonl_events = _load_jsonl_events
parse_nonnegative_float = _parse_nonnegative_float
read_tail_text = _read_tail_text
