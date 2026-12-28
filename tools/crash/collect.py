#!/usr/bin/env python3
# noinspection SpellCheckingInspection,GrazieInspection
"""Pulls the crash and jetsam reports of the app under test for one run, groups them by
stack signature, and attaches the steps Peregrine logged before each one.

    python3 tools/crash/collect.py --udid <UDID> --bundle-id <bundle id> \
        --since "2026-10-21 16:00:00" [--until ...] [--log run.log] --out <dir>

Needs idevicecrashreport and ideviceinstaller (libimobiledevice) on a Mac Xcode
host, or go-ios on Linux and Windows (the ios command on PATH, GO_IOS, or the
copy downloaded under tools/launch/.local/tools).
"""

import argparse
import bisect
import csv
import importlib.util
import io
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone

_CRASH_DIR = str(pathlib.Path(__file__).resolve().parent)
if _CRASH_DIR not in sys.path:
    sys.path.insert(0, _CRASH_DIR)

_source_report = sys.modules.get("peregrine_source_report")
if _source_report is None:
    _source_spec = importlib.util.spec_from_file_location(
        "peregrine_source_report", pathlib.Path(__file__).with_name("source_report.py"))
    _source_report = importlib.util.module_from_spec(_source_spec)
    sys.modules["peregrine_source_report"] = _source_report
    _source_spec.loader.exec_module(_source_report)
read_source_events = _source_report.read_source_events

ANOMALY_RE = re.compile(r"peregrine anomaly ({.*})\s*$")
STEP_RE = re.compile(r"peregrine anomaly step ({.*})\s*$")
SUMMARY_RE = re.compile(r"anomaly summary ((?:[a-z_]+ \d+ ?)+)\s*$")
CRASH_KINDS = ("suspected_crash", "suspected_crash_restart")
NOISE_IMAGES = {
    "libsystem_kernel.dylib",
    "libsystem_pthread.dylib",
    "libsystem_c.dylib",
    "libc++abi.dylib",
    "libobjc.A.dylib",
}
NOISE_SYMBOLS = ("__exceptionPreprocess", "objc_exception_throw", "abort")
# Swift runtime traps run through _assertionFailure and the closures inside it.
SWIFT_TRAP = "_assertionFailure"
FRAME_LIMIT = 12
SIGNATURE_FRAMES = 3
# Reports are written a few seconds after the exit; one detected at the end of a run can land later.
MATCH_BEFORE = timedelta(seconds=5)
MATCH_AFTER = timedelta(seconds=180)
WATCHDOG_CODE = 0x8BADF00D
HANG_BUG_TYPES = {"202", "225", "288", "295", "308"}


def run(args, timeout, env=None):
    try:
        completed = subprocess.run(
            args,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            env=env,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, "", str(exc)
    return completed.returncode, completed.stdout, completed.stderr


from crash_report_writer import local_text, parse_time  # noqa: E402


def go_ios():
    backend = (os.environ.get("PEREGRINE_BACKEND") or "").strip().lower()
    if backend == "xcode":
        return ""
    # Same default as the launch page: Mac builds with Xcode; Linux and Windows drive go-ios.
    if backend != "goios" and sys.platform == "darwin":
        return ""
    chosen = os.environ.get("GO_IOS", "").strip()
    if chosen:
        return chosen
    names = ("ios.exe", "ios") if os.name == "nt" else ("ios",)
    for folder in os.environ.get("PATH", "").split(os.pathsep):
        if not folder:
            continue
        for name in names:
            candidate = pathlib.Path(folder) / name
            if candidate.is_file():
                return str(candidate)
    local_tools = pathlib.Path(__file__).resolve().parents[1] / "launch" / ".local" / "tools"
    if local_tools.is_dir():
        for name in names:
            matches = sorted(local_tools.glob("go-ios-*/**/" + name), reverse=True)
            for match in matches:
                if match.is_file():
                    return str(match)
    return "ios.exe" if os.name == "nt" else "ios"


def go_ios_tunnel_args():
    port = os.environ.get("PEREGRINE_TUNNEL_INFO_PORT", "28100").strip() or "28100"
    return ["--tunnel-info-port", port]


def go_ios_clean_env():
    env = os.environ.copy()
    env.pop("ENABLE_GO_IOS_AGENT", None)
    return env


def device_flags(udid):
    if go_ios():
        return []
    _, usb, _ = run(["idevice_id", "-l"], 15)
    return [] if udid in usb.split() else ["-n"]


_MARKETING_NAMES_CACHE = None
MAX_REPORT_BYTES = 32 * 1024 * 1024


def product_marketing_name(product_type):
    global _MARKETING_NAMES_CACHE
    key = (product_type or "").strip()
    if not key:
        return ""
    if _MARKETING_NAMES_CACHE is None:
        path = pathlib.Path(__file__).resolve().parents[1] / "launch" / "models.py"
        spec = importlib.util.spec_from_file_location("peregrine_device_models", path)
        names = {}
        if spec is not None and spec.loader is not None:
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            loaded = getattr(module, "MARKETING_NAMES", None)
            if isinstance(loaded, dict):
                names = loaded
        _MARKETING_NAMES_CACHE = names
    found = _MARKETING_NAMES_CACHE.get(key, key)
    return found if isinstance(found, str) else key


def json_value(text, opener):
    line = next((item for item in reversed((text or "").splitlines()) if item.strip().startswith(opener)), "")
    if not line:
        return None
    try:
        return json.loads(line)
    except ValueError:
        return None


def idevice_value(udid, flags, key):
    code, text, _ = run(["ideviceinfo", "-u", udid, *flags, "-k", key], 20)
    if code != 0:
        return ""
    return text.strip()


def device_record(udid, flags):
    """Name, marketing model, and iOS version of the phone this run used."""
    record = {"name": "", "model": "", "system": "", "udid": udid}
    if go_ios():
        code, text, _ = run([go_ios(), "info", "--udid=%s" % udid, *go_ios_tunnel_args()], 30, env=go_ios_clean_env())
        info = json_value(text, "{") if code == 0 else None
        info = info if isinstance(info, dict) else {}
        product = info.get("ProductType") or ""
        record["name"] = info.get("DeviceName") or ""
        record["system"] = info.get("ProductVersion") or ""
        record["model"] = product_marketing_name(product) if product else ""
        return record
    record["name"] = idevice_value(udid, flags, "DeviceName")
    record["system"] = idevice_value(udid, flags, "ProductVersion")
    product = idevice_value(udid, flags, "ProductType")
    record["model"] = product_marketing_name(product) if product else ""
    return record


def app_record(udid, bundle_id, flags):
    """Display name, version, and executable of the app under test."""
    record = {"name": "", "bundle_id": bundle_id, "version": "", "build": "", "executable": ""}
    if go_ios():
        code, text, _ = run([go_ios(), "apps", "--udid=%s" % udid, *go_ios_tunnel_args()], 60, env=go_ios_clean_env())
        apps = json_value(text, "[") if code == 0 else None
        apps = apps if isinstance(apps, list) else []
        item = next((app for app in apps if isinstance(app, dict) and app.get("CFBundleIdentifier") == bundle_id), {})
        record["name"] = item.get("CFBundleDisplayName") or item.get("CFBundleName") or ""
        record["version"] = item.get("CFBundleShortVersionString") or ""
        record["build"] = item.get("CFBundleVersion") or ""
        record["executable"] = item.get("CFBundleExecutable") or ""
        return record
    code, text, _ = run([
        "ideviceinstaller", "-u", udid, *flags, "list", "--user",
        "-a", "CFBundleIdentifier",
        "-a", "CFBundleDisplayName",
        "-a", "CFBundleName",
        "-a", "CFBundleShortVersionString",
        "-a", "CFBundleVersion",
        "-a", "CFBundleExecutable",
    ], 60)
    if code != 0:
        record["executable"] = executable_only(udid, bundle_id, flags)
        return record
    for row in csv.reader(io.StringIO(text.replace(', "', ',"'))):
        cells = [cell.strip().strip('"') for cell in row]
        if len(cells) >= 6 and cells[0] == bundle_id:
            record["name"] = cells[1] or cells[2]
            record["version"] = cells[3]
            record["build"] = cells[4]
            record["executable"] = cells[5]
            return record
    record["executable"] = executable_only(udid, bundle_id, flags)
    return record


def executable_only(udid, bundle_id, flags):
    code, text, _ = run(["ideviceinstaller", "-u", udid, *flags, "list", "--user", "-a", "CFBundleIdentifier", "-a", "CFBundleExecutable"], 60)
    if code != 0:
        return ""
    for row in csv.reader(io.StringIO(text.replace(', "', ',"'))):
        cells = [cell.strip().strip('"') for cell in row]
        if len(cells) >= 2 and cells[0] == bundle_id:
            return cells[1]
    return ""


def executable_name(udid, bundle_id, flags):
    return app_record(udid, bundle_id, flags)["executable"]


def pull_reports(udid, flags, destination):
    if go_ios():
        code, text, error = run([go_ios(), "crash", "cp", "*.ips", destination, "--udid=%s" % udid, *go_ios_tunnel_args()], 300, env=go_ios_clean_env())
        if code != 0:
            raise RuntimeError((error or text or "go-ios crash cp failed").strip().splitlines()[-1])
        return
    code, text, error = run(["idevicecrashreport", "-k", "-u", udid, *flags, destination], 300)
    if code != 0:
        raise RuntimeError((error or text or "idevicecrashreport failed").strip())


def read_report(path):
    try:
        if os.path.getsize(path) > MAX_REPORT_BYTES:
            return None, None
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            raw = handle.read()
    except OSError:
        return None, None
    first, _, rest = raw.partition("\n")
    try:
        header = json.loads(first)
    except json.JSONDecodeError:
        return None, None
    try:
        body = json.loads(rest)
    except json.JSONDecodeError:
        body = None
    return header, body


def build_dsym_index(dsym_path):
    """Map binary names (and lowercase stems) to DWARF binary paths inside .dSYM bundles."""
    index = {}
    if not dsym_path or not os.path.exists(dsym_path):
        return index
    candidates = []
    if dsym_path.endswith(".dSYM") and os.path.isdir(dsym_path):
        candidates.append(dsym_path)
    elif os.path.isdir(dsym_path):
        for root, dirs, _files in os.walk(dsym_path):
            for d in list(dirs):
                if d.endswith(".dSYM"):
                    candidates.append(os.path.join(root, d))
                    dirs.remove(d)
    elif os.path.isfile(dsym_path):
        index[os.path.basename(dsym_path)] = dsym_path
        return index
    for bundle in candidates:
        dwarf_dir = os.path.join(bundle, "Contents", "Resources", "DWARF")
        if not os.path.isdir(dwarf_dir):
            continue
        for name in os.listdir(dwarf_dir):
            full = os.path.join(dwarf_dir, name)
            if os.path.isfile(full):
                index[name] = full
    return index


def symbolicate_frame_with_atos(image, offset, dsym_index, arch="arm64"):
    """Resolve an unsymbolicated frame offset via xcrun atos when matching dSYM is present."""
    if not dsym_index or not isinstance(image, dict):
        return ""
    name = image.get("name") or ""
    dwarf = dsym_index.get(name)
    if not dwarf:
        return ""
    base = image.get("base")
    if not isinstance(base, int) or not isinstance(offset, int):
        return ""
    img_arch = image.get("arch") or arch or "arm64"
    load_hex = hex(base)
    pc_hex = hex(base + offset)
    rc, stdout, _ = run(["xcrun", "atos", "-arch", img_arch, "-o", dwarf, "-l", load_hex, pc_hex], timeout=5)
    if rc == 0:
        line = (stdout or "").strip().splitlines()
        if line and not line[0].startswith("0x"):
            return line[0].strip()
    return ""


def frame_text(frame, images, dsym_index=None):
    image = images[frame["imageIndex"]] if 0 <= frame.get("imageIndex", -1) < len(images) else {}
    if not isinstance(image, dict):
        image = {}
    name = image.get("name") or "?"
    if frame.get("symbol"):
        return name, "%s %s + %s" % (name, frame["symbol"], frame.get("symbolLocation", 0)), frame.get("symbol") or ""
    offset = frame.get("imageOffset", 0)
    resolved = symbolicate_frame_with_atos(image, offset, dsym_index)
    if resolved:
        return name, "%s %s" % (name, resolved), resolved
    return name, "%s +0x%x" % (name, offset), ""


def crash_frames(body, dsym_index=None):
    images = body.get("usedImages") or []
    frames = body.get("lastExceptionBacktrace")
    if not frames:
        threads = body.get("threads") or []
        index = body.get("faultingThread", 0)
        thread = threads[index] if 0 <= index < len(threads) else None
        frames = thread.get("frames", []) if isinstance(thread, dict) else []
    return [frame_text(frame, images, dsym_index=dsym_index) for frame in frames]


def crash_message(body):
    lines = []
    reason = body.get("exceptionReason") or {}
    if reason.get("composed_message"):
        lines.append("%s: %s" % (reason.get("name") or "exception", reason["composed_message"]))
    for values in (body.get("asi") or {}).values():
        lines.extend(value for value in values if isinstance(value, str))
    return " ".join(lines)


def crash_type(body, frames):
    exception = body.get("exception") or {}
    termination = body.get("termination") or {}
    kind = exception.get("type") or ""
    signal = exception.get("signal") or ""
    if termination.get("namespace") == "FRONTBOARD" or termination.get("code") == WATCHDOG_CODE:
        return "看门狗超时（启动或主线程卡住太久，被系统结束）"
    if kind == "EXC_BAD_ACCESS":
        return "非法内存访问（EXC_BAD_ACCESS %s）" % signal
    if kind == "EXC_BREAKPOINT":
        symbols = [symbol for _, _, symbol in frames]
        if any("_checkSubscript" in symbol for symbol in symbols):
            return "Swift 运行时错误：数组越界（EXC_BREAKPOINT）"
        if any(SWIFT_TRAP in symbol for symbol in symbols):
            return "Swift 运行时错误：强制解包 nil、fatalError 或 precondition 等（EXC_BREAKPOINT）"
        return "运行时陷阱（EXC_BREAKPOINT）"
    if kind == "EXC_CRASH" and signal == "SIGABRT":
        if body.get("lastExceptionBacktrace") or "uncaught exception" in crash_message(body):
            return "未捕获的 Objective-C 异常（SIGABRT）"
        return "主动终止（abort 或断言，SIGABRT）"
    if kind == "EXC_RESOURCE":
        return "资源超限（EXC_RESOURCE）"
    if kind == "EXC_GUARD":
        return "受保护资源误用（EXC_GUARD）"
    return ("%s %s" % (kind, signal)).strip() or "未知"


def signature(type_label, frames):
    picked = []
    for image, text, symbol in frames:
        if image in NOISE_IMAGES or SWIFT_TRAP in symbol or any(symbol.startswith(noise) for noise in NOISE_SYMBOLS):
            continue
        # The offset of the first frame tells apart two crash sites in one function.
        picked.append(text if not picked else text.rsplit(" + ", 1)[0])
        if len(picked) == SIGNATURE_FRAMES:
            break
    return type_label + " | " + " > ".join(picked)


def _read_report_header(path):
    try:
        if os.path.getsize(path) > MAX_REPORT_BYTES:
            return None
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            first = handle.readline()
    except OSError:
        return None
    try:
        header = json.loads(first)
    except json.JSONDecodeError:
        return None
    return header if isinstance(header, dict) else None


def _read_report_raw(path):
    try:
        if os.path.getsize(path) > MAX_REPORT_BYTES:
            return None, None, ""
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            raw = handle.read()
    except OSError:
        return None, None, ""
    first, _, rest = raw.partition("\n")
    try:
        header = json.loads(first)
    except json.JSONDecodeError:
        return None, None, ""
    if not isinstance(header, dict):
        return None, None, ""
    try:
        body = json.loads(rest)
    except json.JSONDecodeError:
        body = None
    return header, body, rest


def _hang_matches(header, body, raw_text, bundle_id, executable):
    if bundle_id and header.get("bundleID") == bundle_id:
        return True
    if not executable:
        return False
    if header.get("app_name") == executable:
        return True
    if isinstance(body, dict):
        for key in ("procName", "process", "command", "app_name"):
            if body.get(key) == executable:
                return True
    if raw_text and executable:
        for prefix in ("Command:", "Process:"):
            for line in raw_text.splitlines()[:40]:
                if not line.startswith(prefix):
                    continue
                rest = line[len(prefix):].strip()
                if not rest:
                    continue
                token = os.path.basename(rest.split()[0].strip())
                if token == executable:
                    return True
    return False


def _hang_message(body, raw_text):
    if isinstance(body, dict):
        parts = []
        if body.get("duration") is not None:
            parts.append("持续 %ss" % body["duration"])
        if body.get("cpuUsed") is not None:
            parts.append("CPU %s" % body["cpuUsed"])
        if body.get("actionTaken"):
            parts.append(str(body["actionTaken"]))
        if parts:
            return "，".join(parts)
    if raw_text:
        for line in raw_text.splitlines()[:40]:
            stripped = line.strip()
            if stripped.startswith(("Duration:", "Event:", "Action taken:", "CPU:")):
                return stripped
    return ""


def collect_reports(directory, bundle_id, executable, since, until, dsym_index=None):
    crashes = []
    folder = directory if isinstance(directory, str) else os.fsdecode(directory)
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".ips"):
            continue
        report_path = str(pathlib.Path(folder) / name)
        header = _read_report_header(report_path)
        if header is None:
            continue
        try:
            moment = parse_time(header.get("timestamp"))
        except ValueError:
            continue
        if moment < since or moment > until:
            continue
        bug_type = str(header.get("bug_type") or "")
        if bug_type == "309":
            if header.get("bundleID") != bundle_id:
                continue
        elif bug_type == "298":
            if not executable:
                continue
        elif bug_type not in HANG_BUG_TYPES:
            continue
        header, body, raw_text = _read_report_raw(report_path)
        if header is None:
            continue
        if bug_type == "309" and isinstance(body, dict) and header.get("bundleID") == bundle_id:
            frames = crash_frames(body, dsym_index=dsym_index)
            label = crash_type(body, frames)
            crashes.append({
                "kind": "crash",
                "time": moment,
                "file": name,
                "path": report_path,
                "type": label,
                "exception": body.get("exception") or {},
                "termination": (body.get("termination") or {}).get("indicator", ""),
                "message": crash_message(body),
                "frames": [text for _, text, _ in frames[:FRAME_LIMIT]],
                "signature": signature(label, frames),
            })
        elif bug_type == "298" and isinstance(body, dict) and executable:
            for process in body.get("processes") or []:
                process_name = process.get("name") or ""
                # XNU p_comm (MAXCOMLEN=16) only truncates names >= 15 bytes;
                # require exact match for shorter names so Apple Mail/Music/Maps
                # never false-match MailClient/MusicPro/MapsPlus.
                p_bytes = process_name.encode("utf-8")
                e_bytes = executable.encode("utf-8")
                name_matches = bool(process_name) and (
                    process_name == executable or (len(p_bytes) >= 15 and e_bytes.startswith(p_bytes))
                )
                if name_matches and process.get("reason"):
                    label = "内存超限被系统结束（Jetsam %s）" % process["reason"]
                    crashes.append({
                        "kind": "jetsam",
                        "time": moment,
                        "file": name,
                        "path": report_path,
                        "type": label,
                        "exception": {},
                        "termination": "",
                        "message": "峰值约 %s 页" % process.get("lifetimeMax", "?"),
                        "frames": [],
                        "signature": label,
                    })
        elif bug_type in HANG_BUG_TYPES and _hang_matches(header, body, raw_text, bundle_id, executable):
            label = (
                "CPU 占用异常（CPU Resource %s）" % bug_type
                if bug_type == "202"
                else "主线程卡顿/无响应（Hang/Spindump %s）" % bug_type
            )
            frames = crash_frames(body, dsym_index=dsym_index) if isinstance(body, dict) else []
            crashes.append({
                "kind": "hang",
                "time": moment,
                "file": name,
                "path": report_path,
                "type": label,
                "exception": {},
                "termination": (body.get("actionTaken", "") if isinstance(body, dict) else ""),
                "message": _hang_message(body, raw_text),
                "frames": [text for _, text, _ in frames[:FRAME_LIMIT]],
                "signature": signature(label, frames) if frames else label,
            })
    crashes.sort(key=lambda item: item["time"])
    return crashes


def read_runner_log(log_path):
    anomalies = []
    summary = {}
    current_anomaly = None
    if not log_path or not os.path.isfile(log_path):
        return anomalies, summary
    with open(log_path, "r", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            step = STEP_RE.search(line)
            if step:
                if current_anomaly is not None:
                    try:
                        current_anomaly["steps"].append(json.loads(step.group(1)))
                    except json.JSONDecodeError:
                        pass
                continue
            head = ANOMALY_RE.search(line)
            if head:
                try:
                    item = json.loads(head.group(1))
                    item["moment"] = parse_time(item.get("time"))
                except (json.JSONDecodeError, ValueError):
                    current_anomaly = None
                    continue
                item["steps"] = []
                anomalies.append(item)
                current_anomaly = item
                continue
            total = SUMMARY_RE.search(line)
            if total:
                words = total.group(1).split()
                summary = {words[i]: int(words[i + 1]) for i in range(0, len(words) - 1, 2)}
    return anomalies, summary


def match_steps(crashes, anomalies):
    exits = [item for item in anomalies if item.get("kind") in CRASH_KINDS]
    if not exits:
        for crash in crashes:
            crash.setdefault("steps", [])
        return []
    indexed = sorted(enumerate(exits), key=lambda pair: (pair[1]["moment"], pair[0]))
    moments = [pair[1]["moment"] for pair in indexed]
    used = set()
    for crash in crashes:
        lo = bisect.bisect_left(moments, crash["time"] - MATCH_BEFORE)
        hi = bisect.bisect_right(moments, crash["time"] + MATCH_AFTER)
        # Preserve original earliest-anomaly-index preference among unused candidates in window.
        best_pos = None
        for pos in range(lo, hi):
            orig_index = indexed[pos][0]
            if orig_index in used:
                continue
            if best_pos is None or orig_index < indexed[best_pos][0]:
                best_pos = pos
        if best_pos is not None:
            orig_index, item = indexed[best_pos]
            used.add(orig_index)
            crash["steps"] = item["steps"]
        crash.setdefault("steps", [])
    return [item for index, item in enumerate(exits) if index not in used]


def group(crashes):
    groups = {}
    for crash in crashes:
        groups.setdefault(crash["signature"], []).append(crash)
    return sorted(groups.values(), key=lambda items: (-len(items), items[0]["time"]))


from crash_report_writer import (
    ad_exit_rows,
    diagnostic_text,
    exploration_feedback_rows,
    form_recovery_rows,
    milliseconds_text,
    recovery_verification_rows,
    restart_rows,
    steps_rows,
    table_rows,
    timeout_rows,
    version_text,
    write_report,
)


def main():
    parser = argparse.ArgumentParser(description=(__doc__ or "").split("\n\n")[0])
    parser.add_argument("--udid", required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--since", required=True, help="local time 'YYYY-MM-DD HH:MM:SS' or epoch seconds")
    parser.add_argument("--until", default="", help="defaults to now for system reports; source association requires a frozen explicit end")
    parser.add_argument("--log", default="", help="xcodebuild output of the run")
    parser.add_argument("--events", default=None, help="explicit optional JSONL path for source diagnostics; never auto-discovered")
    parser.add_argument("--out", required=True)
    parser.add_argument("--dsym", default="", help="optional .dSYM bundle or directory for atos symbolication")
    parser.add_argument("--settle", type=float, default=5.0, help="seconds to wait for the last report to be written")
    args = parser.parse_args()

    since = parse_time(args.since)
    if args.settle > 0:
        time.sleep(args.settle)
    until = parse_time(args.until) if args.until else datetime.now(timezone.utc)
    # Allow crashes flushed by iOS during the settle window after test exit to be collected.
    report_until = (until + timedelta(seconds=max(args.settle, 0.0))) if args.until else until
    flags = device_flags(args.udid)
    target_app = app_record(args.udid, args.bundle_id, flags)
    target_device = device_record(args.udid, flags)
    executable = target_app["executable"]
    anomalies, summary = read_runner_log(args.log)
    source_diagnostics = read_source_events(args.events, expected_run={
        "bundle_id": args.bundle_id, "since": since.isoformat(), "until": until.isoformat() if args.until else None,
    }) if args.events is not None else None
    os.makedirs(args.out, exist_ok=True)
    pulled = tempfile.mkdtemp(prefix="pull-", dir=args.out)
    try:
        try:
            pull_reports(args.udid, flags, pulled)
        except RuntimeError as exc:
            print("crash collect failed: %s" % exc)
            return 1
        dsym_index = build_dsym_index(args.dsym) if args.dsym else {}
        crashes = collect_reports(pulled, args.bundle_id, executable, since, report_until, dsym_index=dsym_index)
        unmatched = match_steps(crashes, anomalies)
        groups = group(crashes)
        timeouts = [item for item in anomalies if item.get("kind") == "action_timeout"]
        write_report(args.out, args.bundle_id, since, until, crashes, groups, unmatched, summary, timeouts, target_device, target_app,
                     source_diagnostics=source_diagnostics)
    finally:
        shutil.rmtree(pulled, ignore_errors=True)
    crash_count = sum(1 for crash in crashes if crash["kind"] == "crash")
    jetsam_count = sum(1 for crash in crashes if crash["kind"] == "jetsam")
    counted = []
    if isinstance(summary, dict):
        for kind in CRASH_KINDS:
            value = summary.get(kind, 0)
            counted.append(value if isinstance(value, int) else 0)
    runner_exits = sum(counted)
    raw_timeouts = summary.get("action_timeout", 0) if isinstance(summary, dict) else 0
    action_timeouts = raw_timeouts if isinstance(raw_timeouts, int) else 0
    print("crash collect crash %d jetsam %d signatures %d runner_exits %d timeouts %d" % (
        crash_count, jetsam_count, len(groups), runner_exits, action_timeouts))
    for items in groups:
        head = items[0] if items else {}
        stack_text = head.get("signature") if isinstance(head, dict) else ""
        label = head.get("type") if isinstance(head, dict) else ""
        top = stack_text.split(" | ", 1)[-1] if isinstance(stack_text, str) else ""
        print("  %dx %s | %s" % (len(items), label if isinstance(label, str) else "", top))
    print("crash report written %s" % os.path.join(args.out, "crash-report.md"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
