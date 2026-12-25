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

_source_spec = importlib.util.spec_from_file_location(
    "peregrine_source_report", pathlib.Path(__file__).with_name("source_report.py"))
_source_report = importlib.util.module_from_spec(_source_spec)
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


def parse_time(value):
    value = (value or "").strip()
    if re.fullmatch(r"\d+(\.\d+)?", value):
        return datetime.fromtimestamp(float(value), timezone.utc)
    for pattern in ("%Y-%m-%d %H:%M:%S.%f %z", "%Y-%m-%d %H:%M:%S %z", "%Y-%m-%dT%H:%M:%SZ"):
        try:
            parsed = datetime.strptime(value, pattern)
        except ValueError:
            continue
        else:
            return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)
    for pattern in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S"):
        try:
            return datetime.strptime(value, pattern).astimezone()
        except ValueError:
            continue
    try:
        iso_val = value[:-1] + "+00:00" if value.endswith("Z") else value
        parsed = datetime.fromisoformat(iso_val)
        return parsed if parsed.tzinfo else parsed.astimezone()
    except ValueError:
        pass
    raise ValueError("unknown time %r" % value)


def local_text(moment):
    return moment.astimezone().strftime("%Y-%m-%d %H:%M:%S")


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


def steps_rows(steps):
    rows = ["| 时间 | 页面 | 动作 | 目标 |", "| --- | --- | --- | --- |"]
    for step in steps:
        try:
            moment = local_text(parse_time(step.get("time")))
        except ValueError:
            moment = step.get("time", "")
        rows.append("| %s | %s | %s | %s |" % (moment, step.get("activity", ""), step.get("act", ""), (step.get("target") or "").replace("|", "\\|")))
    return rows


def table_rows(pairs):
    rows = ["| 项目 | 内容 |", "| --- | --- |"]
    for label, value in pairs:
        text = value if isinstance(value, str) else ""
        if text:
            rows.append("| %s | %s |" % (label, text.replace("|", "\\|")))
    return rows


def diagnostic_text(value):
    if isinstance(value, str):
        return " ".join(value.splitlines()) or "未记录"
    if type(value) in (int, float) and -float("inf") < value < float("inf"):
        return str(value)
    return "未记录"


def milliseconds_text(value):
    # JSON booleans, negative values, and non-finite values are not durations.
    if type(value) in (int, float) and 0 <= value < float("inf"):
        return "%s ms" % value
    return "未记录"


def timeout_rows(item):
    action = item.get("action")
    action = action if isinstance(action, dict) else {}
    timing = item.get("timing")
    timing = timing if isinstance(timing, dict) else {}
    pairs = [
        ("动作", diagnostic_text(action.get("type"))),
        ("目标", diagnostic_text(action.get("target"))),
        ("结果（日志记录）", diagnostic_text(item.get("result"))),
        ("App 状态（日志记录）", diagnostic_text(item.get("app_state"))),
        ("超预算阈值", milliseconds_text(item.get("timeout_ms"))),
        ("实际动作耗时", milliseconds_text(action.get("duration_ms"))),
        ("最慢观测阶段", diagnostic_text(timing.get("slowest_phase"))),
    ]
    if "failure_phase" in timing:
        pairs.append(("失败观测阶段（日志记录）", diagnostic_text(timing["failure_phase"])))
    if "diagnostic_overhead_ms" in timing:
        pairs.append(("诊断记录开销（不计入动作预算）", milliseconds_text(timing["diagnostic_overhead_ms"])))
    rows = table_rows(pairs)
    phases = timing.get("phases_ms")
    if isinstance(phases, dict) and phases:
        rows += ["", "| 观测阶段 | 耗时 |", "| --- | --- |"]
        for phase, duration in phases.items():
            rows.append("| %s | %s |" % (diagnostic_text(phase).replace("|", "\\|"), milliseconds_text(duration)))
    else:
        rows += ["", "各观测阶段耗时：未记录。"]
    return rows


def version_text(app):
    version = app.get("version") or ""
    build = app.get("build") or ""
    if version and build:
        return "%s (%s)" % (version, build)
    return version or build


def form_recovery_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("form_episodes", "表单恢复轮次"),
        ("form_fill_attempts", "填写尝试"),
        ("form_close_attempts", "关闭尝试"),
        ("form_back_attempts", "返回尝试"),
        ("form_dismiss_attempts", "收起尝试"),
        ("form_restart_attempts", "重启尝试"),
        ("form_action_failures", "动作执行失败"),
        ("form_confirmed_exits", "确认退出（恢复成功）"),
        ("form_unconfirmed_exits", "未确认退出（不计恢复成功）"),
        ("form_exhausted", "恢复耗尽（未解决）"),
    )
    rows = []
    for key, label in metrics:
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        rows.append("| %s | %s |" % (label, count))
    if not rows:
        return []
    return [
        "## 表单恢复计量",
        "",
        "动作执行成功不等于恢复成功；退出由后续页面观察确认；耗尽属于未解决。未确认退出不计恢复成功。",
        "",
        "| 指标 | 次数 |",
        "| --- | --- |",
        *rows,
        "",
    ]


def exploration_feedback_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("back_gesture_prepared", "返回手势准备", "当前窗口生成的拖动请求；不代表已注入或离页"),
        ("back_gesture_commands_returned", "返回手势调用完成", "XCTest 拖动调用已返回；不代表返回成功，离页由后验确认"),
        ("back_gesture_invalid_windows", "返回窗口无效未注入", "窗口不可用于构造手势；不计实际输入或 App 缺陷"),
        ("back_gesture_window_changes", "返回窗口变化未注入", "坐标准备或诊断期间窗口发生变化，放弃本次旧几何输入"),
        ("planning_back_preparation_refusals", "前沿耗尽返回准备被拒绝", "独立当前回执确认未注入；有限换向的请求预算，不增加真实尝试或离页计量"),
        ("visual_input_attempts", "视觉后验未知的普通输入尝试", "真实前台回执确认已尝试；不代表送达成功、页面覆盖或业务成功"),
        ("visual_repeated_input_attempts", "视觉近期区域重复输入尝试", "近期粗网格或手势重复；可能来自不同页面，不据此认定卡死"),
        ("visual_diversion_requests", "视觉探索方向切换请求", "重复输入后轮换上滑、下滑、返回的请求；不等于已执行或恢复成功"),
        ("visual_diversion_attempts", "视觉方向切换注入尝试", "执行回执确认已尝试换方向；恢复结果由后验单独记录"),
        ("visual_diversion_not_injected", "视觉方向切换未注入", "请求被执行边界拒绝或未尝试；不计输入动作或 App 缺陷"),
        ("exploration_novel_targets", "新增成功尝试目标", "首次成功送达此前未尝试目标；不是业务成功或精确点击率"),
        ("exploration_novel_pages", "新增确认页面族", "后验稳定导航到此前未见页面族；不等同业务页面总覆盖率"),
        ("exploration_novel_edges", "新增确认路径", "后验确认此前未见路径；重复旧路径不补充探索预算"),
        ("exploration_cycle_escapes", "遍历停滞方向切换请求", "无可达前沿且连续真实尝试没有新增探索时的有限脱困请求；非成功恢复"),
        ("planning_ineffective_fallback_backs", "前沿耗尽返回未离页观察", "当前没有可执行前沿时返回，后续语义观察仍为原页；触发有限换向的证据，非 App 卡死或恢复成功"),
        ("exploration_cycle_exhausted", "遍历脱困预算耗尽", "无可达前沿且重启禁用或安全拒绝，有限恢复请求耗尽后结束；不代表覆盖了整个应用"),
        ("exploration_cycle_restart_cooldowns", "遍历重启冷却", "真实发起重启后的尝试冷却，不视为新增探索"),
        ("exploration_max_stagnant_attempts", "最长连续无新增探索尝试数", "真实回执推进，等待和零注入不增加；页面间往返不清零"),
        ("planning_deferred_frontier_choices", "仍保留暂缓前沿的决策次数", "当步有待探索目标暂不可执行；保留发现记录，不授权执行，不等于新增覆盖"),
        ("planning_max_deferred_frontier_actions", "单次最多暂缓前沿目标", "当前发现但暂不可执行的未试目标上限；不是累计独立目标数"),
        ("image_preview_exhaustions", "大图专用退出耗尽终止", "专用恢复预算耗尽后提前结束本轮；未跑满时长，不是退出成功或应用缺陷"),
        ("paywall_exit_exhaustions", "付费墙退出受阻终止", "退出请求耗尽后，新鲜观察仍确认付费墙；未跑满时长，不代表恢复成功或应用卡死"),
        ("paywall_exit_unverified_ends", "付费墙退出未确认终止", "退出请求耗尽后，有限观察仍无法确认页面状态；不是恢复成功、覆盖完成或应用缺陷"),
        ("planning_frontier_choices", "共同规划：未尝试分支选择", "同一页面族内优先尚未实际注入的动作；选择不等于执行或覆盖"),
        ("planning_route_choices", "共同规划：已确认路径返回", "当前分支已耗尽，沿已实际执行并确认的转移返回其他未尝试分支"),
        ("planning_exhausted_choices", "共同规划：可达分支耗尽", "当前没有可选未尝试动作或可用返回路径，交给既有有限恢复"),
        ("planning_executed", "共同规划：执行后待观察", "成功返回且有注入尝试的普通动作；不代表业务成功"),
        ("planning_not_injected", "共同规划：未注入", "执行前拒绝，未消耗已尝试分支预算，未建立转移"),
        ("planning_execution_failed", "共同规划：注入尝试失败", "有注入尝试但未成功返回；保留尝试事实，不建立确认转移"),
        ("planning_navigation", "共同规划：确认结构转移", "执行后连续两次稳定观察确认不同页面结构；非业务成功或因果证明"),
        ("planning_value_changes", "共同规划：业务值变化", "同页面族中已知输入或控件值变化；与结构转移分开计量"),
        ("planning_content_changes", "共同规划：内容变化", "同页面族文本或内容变化，不作为新页面或恢复进展"),
        ("planning_unchanged", "共同规划：结构内容值未变", "执行后共同身份与已知内容和值均未变化"),
        ("planning_unknown", "共同规划：结果未确认", "来源或保护边界中断、目的页不稳定或值未知，未授予进展收益"),
        ("planning_route_mismatches", "共同规划：路径目的页不符", "执行已知返回动作后未到达预期页面，有限失败预算阻止反复走坏边"),
        ("planning_replay_work_planned", "路径到达后继续规划路由", "图路由到达目标页后继续沿计划路径推进次数"),
        ("planning_replay_work_new_frontier", "路径到达后触发新前沿动作", "图路由到达目标页后实际选择未尝试前沿分支次数"),
        ("planning_replay_work_repeated", "路径到达后落入重复/耗尽", "图路由到达目标页后无可用新前沿而转入重复或退避次数"),
        ("planning_replay_work_interrupted", "路径到达后归因中断", "图路由到达目标页后在下一步决策前被保护边界或中断打断次数"),
        ("blocked_actions", "执行前安全阻断", "被执行边界拒绝的操作计划数，非注入动作或目标应用缺陷"),
        ("blocked_destructive", "已知破坏性目标阻断", "共享语义规则识别出的破坏性点击计划阻断数"),
        ("blocked_background", "前台归属阻断", "执行起始或最终注入前状态不属于目标前台时阻断的操作数"),
        ("blocked_restart", "全局禁止重启阻断", "共同执行边界拒绝的重启请求数；不是已发生的重启"),
        ("blocked_protected", "保护场景许可阻断", "缺少当前专用动作许可或尝试解析保护控件时拒绝的请求数"),
        ("blocked_missing_policy", "缺少执行许可阻断", "未提供运行级许可而被拒绝的请求数"),
        ("exploration_progress_observations", "后续语义树变化观察",
         "后续有效语义树发生变化的观察次数；不能证明点击因果或业务成功"),
        ("exploration_no_progress", "执行后无进展观察",
         "动作执行成功后，下一有效语义树不变的观察次数"),
        ("exploration_no_progress_reclassified", "外部返回后重分类观察",
         "早期无变化观察在确认外部往返后重新归类的次数；仅校正对应执行的普通避让预算，保留原观察计数，不代表业务进展"),
        ("exploration_outcome_interruptions", "结果归因中断",
         "归因中断事件次数（含非普通动作、执行失败、专用 gate 打断、未知等）"),
        ("exploration_protected_entries", "普通动作关联保护入口",
         "已执行成功的普通动作与随后识别的保护场景关联次数；非保护场景点击次数"),
        ("exploration_protected_returns", "保护场景往返观察",
         "仅在后续 gate 放行后，可读普通观察确认回到原语义页且值状态相同的次数；不代表卡死或恢复成功"),
        ("exploration_protected_transitions", "保护后普通观察变化",
         "后续 gate 放行后，保护场景之后出现不同可读普通观察的次数；不能证明点击因果或业务成功"),
        ("exploration_protected_avoided", "保护入口过滤目标数量",
         "因保护往返退避被 selector 过滤的目标数量；每次普通观察每目标最多计一次，非实际点击次数；已计入过滤目标总数"),
        ("exploration_avoided_targets", "过滤目标数量",
         "被 selector 过滤的目标总数（含保护入口过滤）；每次普通观察每目标最多计一次，非实际点击次数"),
        ("target_readiness_waits", "目标就绪等待观察",
         "等待观察次数，非动作数"),
        ("target_readiness_ready", "目标局部稳定通过",
         "目标连续两次局部稳定通过数，非执行成功数"),
        ("target_readiness_cancelled", "目标就绪取消计划",
         "目标缺失、歧义、遮挡、身份变化、持续位移或超预算等取消的计划数"),
        ("target_readiness_interruptions", "目标就绪计划中断",
         "专用场景、优先动作、来源丢失或运行结束等打断的未执行计划数"),
        ("preparation_cancelled", "准备失败退避计划",
         "未注入的候选准备取消次数；与执行后无进展分开计量，非 App 卡死"),
        ("preparation_scope_cancellations", "候选变化中止等待计划",
         "同一来源的候选范围改变，取消尚未执行计划的次数；非页面覆盖或 App 卡死"),
        ("preparation_delivery_failures", "执行入口确认未尝试输入",
         "当前已准备计划的独立前台回执确认零输入尝试；不含重复、过期或缺失回执，非点击失败率"),
        ("preparation_waits", "候选退避等待观察",
         "候选都在短期退避时的等待记录数，非点击次数或耗时"),
        ("preparation_budget_exits", "准备预算退出请求",
         "连续无法准备候选后请求安全返回的次数；非已执行返回或恢复成功"),
        ("preparation_retry_releases", "候选退避到期记录",
         "退避到期批次记录数，非候选数或成功动作数"),
        ("preparation_execution_resets", "执行反馈结束准备预算",
         "后续执行反馈结束已有准备失败预算的次数；不表示动作成功或页面进展"),
        ("preparation_recovery_retained", "返回后保留准备失败状态",
         "恢复命令成功后仍等待进展确认的记录数；非恢复失败或 App 卡死"),
        ("preparation_recovery_escalations", "准备失败后的有限恢复升级",
         "持续准备失败轮次触发现有恢复阶梯的请求数；不等于已恢复或 App 卡死"),
        ("preparation_progress_resets", "确认进展后结束准备预算",
         "语义进展或关联恢复确认后释放准备失败状态的次数；非命令返回次数"),
        ("candidate_preparation_prioritized", "准备约束参与候选优先选择",
         "同一观察中存在立即拒绝候选时，优先保留其他候选的决策次数；非点击、就绪或覆盖次数"),
        ("candidate_preparation_fallbacks", "候选准备全部拒绝回退",
         "已检查候选均立即拒绝时保留原候选及有限恢复的次数；非恢复成功次数"),
    )
    rows = []
    for key, label, scope in metrics:
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        rows.append("| %s | %s | %s |" % (label, count, scope))
    if not rows:
        return []
    return [
        "## 普通探索反馈计量",
        "",
        "仅展示 summary 中已记录的字段，缺失字段不补零；这些诊断指标不计为 App 缺陷或全局 hang_recovered。",
        "",
        "| 指标 | 计数 | 计量口径 |",
        "| --- | --- | --- |",
        *rows,
        "",
    ]


def recovery_verification_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("recovery_episodes_started", "恢复轮次开始", "发起的恢复轮次数，非目标 App 卡死次数"),
        ("recovery_episodes_recovered", "后验确认离开原状态",
         "后续连续有效观察显示离开原状态的轮次数；不能证明业务成功或动作因果"),
        ("recovery_episodes_not_recovered", "后验未恢复",
         "后验验证记为未恢复的轮次数；不能据此判定目标 App 卡死"),
        ("recovery_episodes_failed", "恢复执行失败", "恢复执行失败的轮次数，非目标 App 崩溃次数"),
        ("recovery_episodes_unknown", "恢复结果未知", "没有足够证据确认恢复结果的轮次数"),
        ("recovery_episodes_interrupted", "恢复验证中断", "后验验证被打断的轮次数，不计为恢复成功"),
        ("recovery_duration_ms", "恢复累计耗时（ms）", "记录的恢复累计耗时，单位为毫秒；非 App 卡死时长"),
        ("recovery_verification_waits", "恢复后验验证等待观察", "验证等待观察次数，非动作数或恢复成功数"),
    )
    rows = []
    for key, label, scope in metrics:
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        rows.append("| %s | %s | %s |" % (label, count, scope))
    if not rows:
        return []
    return [
        "## 恢复后验验证计量",
        "",
        "口径版本 recovery_outcome_version=1。仅展示 summary 中已记录的字段，缺失字段不补零；无效值显示为未记录。",
        "recovered 仅表示后续连续有效观察显示离开原状态；重启 commands_returned 不等于恢复成功。"
        "旧 hang_detected.recovered 或 hang_recovered 不作为后验恢复成功依据；这些计量不代表目标 App hang/crash，也不计为目标 App 缺陷。",
        "",
        "| 指标 | 计量值 | 计量口径 |",
        "| --- | --- | --- |",
        *rows,
        "",
    ]


def ad_exit_rows(summary):
    if not isinstance(summary, dict):
        return []
    metrics = (
        ("ad_exit_close_requests", "广告关闭请求", "包含首次和重试请求，不代表实际注入或广告退出"),
        ("ad_exit_close_retries", "广告关闭重试请求", "关闭请求中的重试子集，不能重复相加"),
        ("ad_exit_visual_probes", "广告视觉关闭识别", "仅在广告专用路径识别截图；观察次数不是广告数或点击数"),
        ("ad_exit_visual_close_requests", "广告视觉关闭请求", "关闭请求中的视觉证据子集，不代表实际执行或广告已退出"),
        ("ad_exit_loading_waits", "广告关闭加载等待", "有界加载窗内的观察次数，不是广告数量"),
        ("ad_exit_disabled_observations", "广告禁用关闭观察", "加载等待中的明确禁用观察子集，不是实际点击或广告数量"),
        ("ad_exit_effect_waits", "广告命令后观察等待", "成功命令后的观察次数，不是恢复成功"),
        ("ad_exit_back_requests", "广告返回请求", "专用返回请求，非确认退出"),
        ("ad_exit_restart_requests", "广告重启请求", "实际重启尝试仍以 restart_attempts 及来源计量为准"),
        ("ad_exit_successful_commands", "广告命令成功回执", "命令返回成功，不代表广告已关闭或业务进展"),
        ("ad_exit_unsuccessful_commands", "广告命令未成功回执", "包含被取消或拒绝的命令，不能全算执行异常或目标 App 缺陷"),
    )
    rows = []
    for key, label, scope in metrics:
        if key in summary:
            value = summary[key]
            count = str(value) if type(value) is int and value >= 0 else "未记录"
            rows.append("| %s | %s | %s |" % (label, count, scope))
    if not rows:
        return []
    return ["## 广告专用退出计量", "", "口径版本 ad_exit_version=1，视觉计量 ad_visual_close_version=1；缺失字段不补零。请求、命令返回和后验恢复分别计量。", "",
            "| 指标 | 计量值 | 计量口径 |", "| --- | --- | --- |", *rows, ""]


def restart_rows(summary):
    if not isinstance(summary, dict):
        return []
    labels = {
        "restart_attempts": "实际重启尝试",
        "restart_commands_returned": "重启命令返回",
        "restart_execution_failures": "重启执行异常",
        "restart_unspecified": "来源未明确的尝试",
        "relaunch_yield_windows": "重启后30s产出观察窗口",
        "relaunch_zero_yield_windows": "重启后30s零新增结构产出窗口",
        "relaunch_yield_novel_pages": "重启窗口内新页面族数",
        "relaunch_yield_novel_edges": "重启窗口内新结构边数",
    }
    rows = []
    for key in (*labels, *sorted(k for k in summary if isinstance(k, str) and k.startswith("restart_source_"))):
        if key not in summary:
            continue
        value = summary[key]
        count = str(value) if type(value) is int and value >= 0 else "未记录"
        label = labels.get(key, "来源：" + key.removeprefix("restart_source_"))
        rows.append("| %s | %s |" % (label, count))
    if not rows:
        return []
    return ["## 重启执行计量", "", "每次进入 terminate→launch 边界计一次；命令返回不代表前台、业务恢复或缺陷。来源行是尝试次数的分项，不能再次相加。旧日志未记录的字段不补零。", "",
            "| 指标 | 计数 |", "| --- | --- |", *rows, ""]


def write_report(out, bundle_id, since, until, crashes, groups, unmatched, summary, timeouts, device, app, source_diagnostics=None):
    reports_dir = os.path.join(out, "reports")
    os.makedirs(reports_dir, exist_ok=True)
    for crash in crashes:
        shutil.copy2(crash["path"], os.path.join(reports_dir, crash["file"]))
    crash_count = sum(1 for crash in crashes if crash["kind"] == "crash")
    jetsam_count = sum(1 for crash in crashes if crash["kind"] == "jetsam")
    hang_count = sum(1 for crash in crashes if crash["kind"] == "hang")
    counted = []
    if isinstance(summary, dict):
        for kind in CRASH_KINDS:
            value = summary.get(kind, 0)
            counted.append(value if isinstance(value, int) else 0)
    runner_exits = sum(counted)
    raw_timeouts = summary.get("action_timeout", 0) if isinstance(summary, dict) else 0
    action_timeouts = raw_timeouts if isinstance(raw_timeouts, int) else 0
    since_text = local_text(since)
    until_text = local_text(until)
    device_info = {key: device.get(key) or "" for key in ("name", "model", "system", "udid")}
    app_info = {
        "name": app.get("name") or "",
        "bundle_id": app.get("bundle_id") or bundle_id,
        "version": app.get("version") or "",
        "build": app.get("build") or "",
    }
    data = {
        "bundle_id": bundle_id,
        "device": device_info,
        "app": app_info,
        "since": since_text,
        "until": until_text,
        "runner": summary,
        "crash_count": crash_count,
        "jetsam_count": jetsam_count,
        "hang_count": hang_count,
        "groups": [
            {
                "type": items[0]["type"],
                "signature": items[0]["signature"],
                "count": len(items),
                "times": [local_text(item["time"]) for item in items],
                "files": ["reports/" + item["file"] for item in items],
                "message": items[0]["message"],
                "frames": items[0]["frames"],
                "steps": next((item["steps"] for item in items if item["steps"]), []),
            }
            for items in groups
        ],
        "exits_without_report": [{"kind": item["kind"], "time": local_text(item["moment"]), "steps": item["steps"]} for item in unmatched],
        "timeouts": [
            {
                "time": local_text(item["moment"]),
                "steps": item["steps"],
                # Keep the logged diagnostics intact; Markdown validates only for display.
                **{key: item[key] for key in ("action", "result", "app_state", "timeout_ms", "timing") if key in item},
            }
            for item in timeouts
        ],
    }
    if source_diagnostics is not None:
        data["observation_source"] = source_diagnostics
    json_target = os.path.join(out, "crash-report.json")
    json_tmp = json_target + ".tmp.%d" % os.getpid()
    with open(json_tmp, "w", encoding="utf-8") as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2)
    os.replace(json_tmp, json_target)

    lines = [
        "# 崩溃报告",
        "",
        "## 测试机型",
        "",
        *table_rows([
            ("名称", device_info["name"]),
            ("机型", device_info["model"]),
            ("系统", device_info["system"]),
            ("UDID", device_info["udid"]),
        ]),
        "",
        "## 被测应用",
        "",
        *table_rows([
            ("名称", app_info["name"]),
            ("Bundle ID", app_info["bundle_id"]),
            ("版本", version_text(app_info)),
        ]),
        "",
        "时间 %s 至 %s。" % (since_text, until_text),
        "",
        "| 项目 | 次数 |",
        "| --- | --- |",
        "| 崩溃日志 | %d |" % crash_count,
        "| 内存超限 | %d |" % jetsam_count,
        *(["| 卡顿/CPU异常 | %d |" % hang_count] if hang_count else []),
        "| 不同崩溃点 | %d |" % len(groups),
        "| Runner 检测到进程退出 | %d |" % runner_exits,
        "| 动作超时 | %d |" % action_timeouts,
        "",
    ]
    lines += form_recovery_rows(summary)
    lines += exploration_feedback_rows(summary)
    lines += ad_exit_rows(summary)
    lines += restart_rows(summary)
    lines += recovery_verification_rows(summary)
    if source_diagnostics is not None:
        lines += _source_report.source_diagnostic_rows(source_diagnostics)
    for number, items in enumerate(groups, 1):
        head = items[0]
        label = head.get("type") if isinstance(head, dict) else ""
        times = [local_text(item["time"]) for item in items]
        files = ["reports/" + item["file"] for item in items]
        message = head.get("message") if isinstance(head, dict) else ""
        frames = head.get("frames") if isinstance(head, dict) else []
        steps = next((item["steps"] for item in items if item.get("steps")), [])
        lines += ["## %d. %s（%d 次）" % (number, label if isinstance(label, str) else "", len(items)), ""]
        lines.append("时间：%s。日志：%s。" % ("、".join(times), "、".join("`%s`" % name for name in files)))
        if message:
            lines += ["", "系统信息：%s" % message]
        if frames:
            lines += ["", "```text"] + list(frames) + ["```"]
        if steps:
            lines += ["", "崩溃前的操作："] + [""] + steps_rows(steps)
        lines.append("")
    if data["exits_without_report"]:
        lines += ["## 进程退出但没有找到系统日志", "", "可能是被系统正常回收、被其他进程结束，或日志还没写出。", ""]
        for item in unmatched:
            lines += ["- %s，%s" % (local_text(item["moment"]), item["kind"])]
        lines.append("")
    if timeouts:
        lines += [
            "## 动作超时",
            "",
            "以下为 Runner 记录的动作预算与观测阶段耗时；超预算本身不能证明 App 卡死，也不能据此推断 quiescence 等待。",
            "",
        ]
        for item in timeouts:
            lines += ["%s：" % local_text(item["moment"]), ""] + timeout_rows(item) + [""] + steps_rows(item["steps"]) + [""]
    md_target = os.path.join(out, "crash-report.md")
    md_tmp = md_target + ".tmp.%d" % os.getpid()
    with open(md_tmp, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines))
    os.replace(md_tmp, md_target)
    summary_payload = {
        "bundle_id": bundle_id,
        "crashes": sum(1 for c in crashes if c.get("kind") == "crash"),
        "jetsam": sum(1 for c in crashes if c.get("kind") == "jetsam"),
        "hangs": sum(1 for c in crashes if c.get("kind") == "hang"),
        "signatures": len(groups),
        "groups": [
            {
                "count": len(items),
                "kind": items[0].get("kind", "crash") if items else "crash",
                "type": items[0].get("type", "") if items else "",
                "signature": items[0].get("signature", "") if items else "",
                "frames": list(items[0].get("frames") or [])[:3] if items else [],
            }
            for items in groups
        ],
    }
    json_target = os.path.join(out, "crash-summary.json")
    json_tmp = json_target + ".tmp.%d" % os.getpid()
    with open(json_tmp, "w", encoding="utf-8") as handle:
        json.dump(summary_payload, handle, ensure_ascii=False, indent=2)
    os.replace(json_tmp, json_target)
    return data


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
    hang_count = sum(1 for crash in crashes if crash["kind"] == "hang")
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
