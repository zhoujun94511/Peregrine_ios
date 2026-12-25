"""Device, build, and result helpers shared by the launch page and the command line."""

import atexit
import codecs
import csv
import hashlib
import io
import json
import math
import os
import pathlib
import platform
import re
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import zipfile
from datetime import datetime, timedelta

from models import cache_app_names, marketing_name

try:
    import pty
except ImportError:
    pty = None

_HERE = pathlib.Path(__file__).resolve()
ROOT = str(_HERE.parents[2])
IOS_DIR = str(pathlib.Path(ROOT) / "Peregrine")
LAUNCH_DIR = str(_HERE.parent)
# .run is only logs. Delete it freely. Downloads and run results live in .local.
RUN_DIR = str(pathlib.Path(LAUNCH_DIR) / ".run")
LOG_DIR = RUN_DIR
LOCAL_DIR = str(pathlib.Path(LAUNCH_DIR) / ".local")
TOOLS_DIR = str(pathlib.Path(LOCAL_DIR) / "tools")
DEVIMAGES_DIR = str(pathlib.Path(LOCAL_DIR) / "devimages")
ROUNDS_DIR = str(pathlib.Path(LOCAL_DIR) / "rounds")
BUILD_DIR = str(pathlib.Path(LOCAL_DIR) / "build")
STATE_PATH = str(pathlib.Path(LOCAL_DIR) / "state.json")
GO_IOS_VERSION = "v1.3.2"
GO_IOS_URL = "https://github.com/danielpaulus/go-ios/releases/download/%s/go-ios-%s.zip"
GO_IOS_SHA256 = {
    "mac": "100f225bfdd039081bcbdaf45029df3e67032673f3e0ca1fa3c050898c230c57",
    "linux": "a55fdb4c507391c0548252e01d1deb6ae3c7fd99cfbce842c6f80569cc125604",
    "win": "939c6bcaafed183a92afb9f79cc11b1f935fa6389bfc94d3902e3f52c4dff3fe",
}
WINTUN_URL = "https://www.wintun.net/builds/wintun-0.14.1.zip"
WINTUN_SHA256 = "07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51"
DOWNLOAD_TIMEOUT = 300
DOWNLOAD_LOCK = threading.Lock()
RUNTEST_PATH = str(pathlib.Path(LAUNCH_DIR) / "runtest.py")
COLLECT_PATH = str(pathlib.Path(ROOT) / "tools" / "crash" / "collect.py")
COLLECT_TIMEOUT = 600
EVIDENCE_INCOMPLETE_EXIT = 74
UNKNOWN_EXIT = 70
WATCHDOG_TIMEOUT_EXIT = 124
HOST_WATCHDOG_GRACE_DEFAULT = 300.0
HOST_WATCHDOG_STALL_DEFAULT = 180.0
HOST_WATCHDOG_PULSE_GRACE = 30.0
RUNNER_CONTAINER = "com.eternalengine.PeregrineRunner.xctrunner"
BACKENDS = ("xcode", "goios")
RUN_FIELDS = ("PEREGRINE_BUNDLEID", "PEREGRINE_DURATION", "PEREGRINE_THROTTLE", "PEREGRINE_DATAPORT", "PEREGRINE_SHOTS", "PEREGRINE_PERF")
TUNNEL_WAIT = 20
DEVICE_PULL_TIMEOUT = 120
DEVICE_FILES = ("peregrine-events.jsonl", "peregrine-coverage.txt", "peregrine-applet.txt", "peregrine-shots.zip")
OBSERVATION_FILE = "peregrine-observations.jsonl"
OBSERVATION_MANIFEST = "peregrine-observations.manifest.json"
OBSERVATION_SEGMENTS = (OBSERVATION_FILE,) + tuple(
    "peregrine-observations-%04d.jsonl" % index for index in range(2, 9))
OBSERVATION_FILE_LIMIT = 32 * 1024 * 1024
OBSERVATION_MANIFEST_LIMIT = 256 * 1024
PREVIOUS_FOLDER = "peregrine-previous"
SHOTS_MODES = ("off", "change", "all")
KEEP_RUNS = 20
TESTS = {
    "explore": "PeregrineRunner/PeregrineRunner/testPeregrine",
    "check": "PeregrineRunner/PeregrineRunner/testPingNetwork",
}
STAMP_RE = re.compile(r"^\d{8}-\d{6}$")
UDID_RE = re.compile(r"^[0-9A-F]{8}-[0-9A-F]{16}$")
SIM_UDID_RE = re.compile(
    r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"
)
BUNDLE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]*$")
DEVICE_LINE_RE = re.compile(r"\(([0-9A-F]{8}-[0-9A-F]{16})\)\s*$")
VERSION_RE = re.compile(r"^(.*\S)\s+\(([0-9.]+)\)$")
GENERIC_NAMES = ("iPhone", "iPad")
TEAM_RE = re.compile(r"\bOU=([A-Z0-9]{10})\b")
ENV_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")
# XCTest's activity trace under xcodebuild: "    t =     3.19s Tap ...". The same activities are kept in the .xcresult.
XCTEST_ACTIVITY_RE = re.compile(r"^\s+t =\s+(?:[\d.]+|nan)s ")
XCTEST_ACTIVITY_KEEP = "Assertion Failure"
DURATION_MAX = 10080
THROTTLE_MAX = 60000
# stub.m binds about 2 seconds after launch; the runner's own launch probe waits 8.
STUB_WAIT = 8


class FieldError(RuntimeError):
    def __init__(self, field, message):
        super().__init__(message)
        self.field = field



_SYSTEM_SSL_CONTEXT = None


def system_ssl_context():
    """TLS context trusting the macOS system/corporate roots (python.org builds ship without them).

    Verification stays strict; we only widen the trust store with the Keychain roots.
    Returns the default context when not on macOS or when the Keychain export fails.
    """
    global _SYSTEM_SSL_CONTEXT
    if _SYSTEM_SSL_CONTEXT is not None:
        return _SYSTEM_SSL_CONTEXT
    import ssl
    ctx = ssl.create_default_context()
    if sys.platform == "darwin":
        try:
            proc = subprocess.run(
                ["security", "find-certificate", "-a", "-p",
                 "/Library/Keychains/System.keychain",
                 "/System/Library/Keychains/SystemRootCertificates.keychain"],
                capture_output=True, text=True, timeout=20,
            )
            out_text = proc.stdout.decode("utf-8", errors="ignore") if isinstance(proc.stdout, (bytes, bytearray)) else (proc.stdout or "")
            if proc.returncode == 0 and "BEGIN CERTIFICATE" in out_text:
                ctx.load_verify_locations(cadata=out_text)
        except (OSError, subprocess.SubprocessError, ssl.SSLError, ValueError):
            pass
    _SYSTEM_SSL_CONTEXT = ctx
    return ctx

def is_simulator(udid):
    return SIM_UDID_RE.match(udid or "") is not None


def is_target(udid):
    return UDID_RE.match(udid or "") is not None or is_simulator(udid)


def test_destination(udid):
    if is_simulator(udid):
        return "platform=iOS Simulator,id=%s" % udid
    return "platform=iOS,id=%s" % udid


def run_command(args, timeout, env=None):
    # go-ios writes UTF-8. text=True would use the ANSI code page and fail on Chinese Windows.
    options = {}
    if env is not None:
        options["env"] = env
    if os.name == "nt":
        # Windows consoles decode with the ANSI code page; go-ios writes UTF-8.
        options["encoding"] = "utf-8"
        options["errors"] = "replace"
        options["creationflags"] = subprocess.CREATE_NO_WINDOW
    else:
        options["text"] = True
    completed = subprocess.run(
        args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
        check=False,
        **options,
    )
    stdout = completed.stdout if isinstance(completed.stdout, str) else ""
    stderr = completed.stderr if isinstance(completed.stderr, str) else ""
    return completed.returncode, stdout, stderr


def find_tool(name):
    """Executable named name on PATH, or empty. Strings only, including Windows PATHEXT."""
    needle = name if isinstance(name, str) else ""
    if not needle:
        return ""
    names = [needle]
    if os.name == "nt" and not pathlib.Path(needle).suffix:
        for ext in os.environ.get("PATHEXT", ".COM;.EXE;.BAT;.CMD").split(";"):
            if ext:
                names.append(needle + ext)
    for folder in os.environ.get("PATH", "").split(os.pathsep):
        base = pathlib.Path(folder) if folder else pathlib.Path.cwd()
        for candidate_name in names:
            candidate = base / candidate_name
            if candidate.is_file() and os.access(candidate, os.X_OK):
                return str(candidate)
    return ""


def tool_path():
    if sys.platform == "darwin":
        os.environ["PATH"] = os.pathsep.join(["/opt/homebrew/bin", "/usr/local/bin", os.environ.get("PATH", "")])


# noinspection SpellCheckingInspection,GrazieInspection
def backend():
    """xcode builds and runs through Xcode; goios drives a runner already installed on the phone."""
    chosen = os.environ.get("PEREGRINE_BACKEND", "").strip().lower()
    if chosen not in BACKENDS:
        chosen = "xcode" if sys.platform == "darwin" and find_tool("xcodebuild") else "goios"
    return chosen


def download_member(url, digest, member, target):
    """Downloads a zip, checks its SHA-256, and writes one member to target."""
    sys.stderr.write("download %s\n" % url)
    with tempfile.TemporaryDirectory() as scratch:
        archive = os.path.join(scratch, "download.zip")
        # curl uses the system trust store; python.org builds on macOS ship without one.
        curl = find_tool("curl")
        if curl:
            code, output, error = run_command(
                [curl, "-fsSL", "--retry", "2", "--max-time", str(DOWNLOAD_TIMEOUT), "-o", archive, url],
                DOWNLOAD_TIMEOUT + 30,
            )
            if code != 0:
                raise RuntimeError((error or output or "curl exited %d" % code).strip())
        else:
            with urllib.request.urlopen(url, timeout=DOWNLOAD_TIMEOUT) as response:
                payload = response.read()
            if not isinstance(payload, bytes):
                raise RuntimeError("下载 %s 没有返回内容" % url)
            with open(archive, "wb") as sink:
                sink.write(payload)
        hasher = hashlib.sha256()
        with open(archive, "rb") as handle:
            for block in iter(lambda: handle.read(1 << 20), b""):
                hasher.update(block)
        if hasher.hexdigest() != digest:
            raise RuntimeError("%s 的 SHA-256 与预期不符" % url)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        partial = target + ".partial"
        with zipfile.ZipFile(archive) as bundle:
            with bundle.open(member) as source:
                extracted = source.read()
        if not isinstance(extracted, bytes):
            raise RuntimeError("压缩包里没有 %s" % member)
        with open(partial, "wb") as sink:
            sink.write(extracted)
    os.chmod(partial, 0o755)
    os.replace(partial, target)


# noinspection SpellCheckingInspection,GrazieInspection
def downloaded_go_ios():
    """go-ios GO_IOS_VERSION for this platform, downloaded on first use; Windows also gets wintun.dll beside it."""
    machine = platform.machine().lower()
    arch = {"x86_64": "amd64", "amd64": "amd64", "aarch64": "arm64", "arm64": "arm64"}.get(machine, machine)
    if sys.platform == "darwin":
        folder, member, name = "mac", "ios", "ios"
    elif os.name == "nt":
        folder, member, name = "win", "ios.exe", "ios.exe"
    elif sys.platform.startswith("linux"):
        folder, member, name = "linux", "ios-%s" % arch, "ios"
    else:
        raise RuntimeError("go-ios 没有 %s 的版本" % sys.platform)
    target = os.path.join(TOOLS_DIR, "go-ios-%s" % GO_IOS_VERSION, folder, name)
    with DOWNLOAD_LOCK:
        if not os.path.isfile(target):
            url = GO_IOS_URL % (GO_IOS_VERSION, folder)
            download_member(url, GO_IOS_SHA256[folder], member, target)
        if os.name == "nt":
            placed = os.path.join(os.path.dirname(target), "wintun.dll")
            if not os.path.isfile(placed):
                wintun_arch = "x86" if machine in ("x86", "i386", "i686") else arch
                download_member(WINTUN_URL, WINTUN_SHA256, "wintun/bin/%s/wintun.dll" % wintun_arch, placed)
    return target


def go_ios():
    binary = os.environ.get("GO_IOS", "").strip()
    if not binary:
        try:
            binary = downloaded_go_ios()
        except (OSError, RuntimeError, KeyError, zipfile.BadZipFile) as exc:
            binary = find_tool("ios")
            if not binary:
                raise RuntimeError(
                    "下载 go-ios %s 失败（%s）；可手动下载 %s 解压后用环境变量 GO_IOS 指定 ios 可执行文件"
                    % (GO_IOS_VERSION, exc, GO_IOS_URL % (GO_IOS_VERSION, "<mac|linux|win>"))
                ) from exc
    return binary


# noinspection SpellCheckingInspection,GrazieInspection
# Same pinned agent port as the Windows userspace tunnel: not go-ios's default 60105.
TUNNEL_INFO_PORT = 28100
DEFAULT_AGENT_PORT = 60105


def tunnel_info_args():
    return ["--tunnel-info-port", str(TUNNEL_INFO_PORT)]


# noinspection SpellCheckingInspection,GrazieInspection
def go_ios_env():
    """go-ios must not see ENABLE_GO_IOS_AGENT, or it forks a second tunnel on port 60105."""
    env = os.environ.copy()
    env.pop("ENABLE_GO_IOS_AGENT", None)
    return env


def go_ios_run(args, timeout, udid=""):
    command = [go_ios()] + args + (["--udid=%s" % udid] if udid else [])
    code, output, error = run_command(command, timeout, go_ios_env())
    if code != 0:
        lines = [line for line in (error or output).strip().splitlines() if line.strip()]
        raise RuntimeError("go-ios %s 失败：%s" % (args[0], lines[-1] if lines else "exit %d" % code))
    return output


def go_ios_json(args, timeout, udid=""):
    output = go_ios_run(args, timeout, udid)
    for line in reversed(output.strip().splitlines()):
        line = line.strip()
        if line.startswith(("{", "[")):
            return json.loads(line)
    raise RuntimeError("go-ios %s 没有输出结果" % args[0])


def go_devices():
    """One phone not paired with this computer makes list --details fail for all, so fall back to one query per phone."""
    try:
        return go_ios_json(["list", "--details"], 30).get("deviceList") or []
    except RuntimeError:
        pass
    devices = []
    entries = go_ios_json(["list"], 30).get("deviceList") or []
    if not isinstance(entries, list):
        entries = []
    for item in entries:
        udid = item if isinstance(item, str) else ""
        info = {}
        if udid:
            try:
                loaded = go_ios_json(["info"], 30, udid)
            except RuntimeError:
                loaded = {}
            if isinstance(loaded, dict):
                info = loaded
        if not udid:
            continue
        if info.get("ProductVersion"):
            row = dict(info)
            row["Udid"] = udid
            devices.append(row)
        else:
            devices.append({"Udid": udid, "Unpaired": True})
    return devices


def tunnel_list():
    """JSON array from `tunnel ls`, or None when the pinned agent is not listening.

    A warning object on its own line is not a tunnel. An agent that is down exits non-zero.
    """
    _code, output, _error = run_command([go_ios(), "tunnel", "ls", *tunnel_info_args()], 15, go_ios_env())
    for line in output.splitlines():
        line = line.strip()
        if not line.startswith("["):
            continue
        try:
            data = json.loads(line)
        except ValueError:
            continue
        if isinstance(data, list):
            return data
    return None


def tunnel_up(udid):
    listed = tunnel_list()
    if not listed:
        return False
    return any(isinstance(item, dict) and item.get("udid") == udid for item in listed)


# noinspection SpellCheckingInspection,GrazieInspection
def reclaim_tunnel_agents():
    """Stop a leftover ios.exe listening on the pinned info port or go-ios's default 60105."""
    if os.name != "nt":
        return
    code, output, _error = run_command(["netstat", "-ano", "-p", "tcp"], 15)
    if code != 0:
        return
    ports = {str(TUNNEL_INFO_PORT), str(DEFAULT_AGENT_PORT)}
    pids = []
    for line in output.splitlines():
        parts = line.split()
        if len(parts) < 5 or parts[3] != "LISTENING":
            continue
        _host, sep, port = parts[1].rpartition(":")
        if sep and port in ports and parts[4].isdigit():
            pids.append(parts[4])
    for pid in pids:
        code, output, _error = run_command(["tasklist", "/FI", "PID eq %s" % pid, "/FO", "CSV", "/NH"], 15)
        if "ios.exe" not in output.lower():
            continue
        run_command(["taskkill", "/PID", pid, "/F"], 15)


_TUNNEL_PROCS = []
_TUNNEL_LOCK = threading.Lock()


def _cleanup_tunnels():
    with _TUNNEL_LOCK:
        procs = list(_TUNNEL_PROCS)
        _TUNNEL_PROCS.clear()
    for proc in procs:
        if proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=2)
            except (OSError, subprocess.TimeoutExpired):
                try:
                    proc.kill()
                except OSError:
                    pass


atexit.register(_cleanup_tunnels)


def start_tunnel():
    os.makedirs(LOG_DIR, exist_ok=True)
    log = open(os.path.join(LOG_DIR, "tunnel.log"), "ab")
    options = {
        "stdin": subprocess.DEVNULL,
        "stdout": log,
        "stderr": subprocess.STDOUT,
        "env": go_ios_env(),
    }
    if os.name == "nt":
        options["creationflags"] = subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP
    else:
        options["start_new_session"] = True
    try:
        proc = subprocess.Popen([go_ios(), "tunnel", "start", "--userspace", *tunnel_info_args()], **options)
        with _TUNNEL_LOCK:
            _TUNNEL_PROCS.append(proc)
        return proc
    finally:
        log.close()


def tunnel_failure():
    log_path = str(pathlib.Path(LOG_DIR) / "tunnel.log")
    lines = []
    try:
        with open(log_path, encoding="utf-8", errors="replace") as handle:
            lines = [line for line in handle.read().splitlines() if line.strip()]
    except OSError:
        lines = []
    detail = lines[-1] if lines else ""
    text = "go-ios 隧道没有建立"
    if detail:
        text += "：%s" % detail
    return text + "；可手动执行 ios tunnel start --userspace --tunnel-info-port %d" % TUNNEL_INFO_PORT


def ensure_tunnel(udid):
    """iOS 17 and later reach testmanagerd and process control only through a go-ios userspace tunnel."""
    version = next((item.get("ProductVersion") or "" for item in go_devices() if item.get("Udid") == udid), "")
    major = version.split(".")[0]
    if not major.isdigit() or int(major) < 17:
        return
    with _TUNNEL_LOCK:
        if tunnel_up(udid):
            return
        # An agent that is already up on 28100 is shared. Starting another one fights it for lockdown.
        if tunnel_list() is None:
            if os.name == "nt":
                reclaim_tunnel_agents()
            start_tunnel()
    deadline = time.time() + TUNNEL_WAIT
    while time.time() < deadline:
        time.sleep(1)
        if tunnel_up(udid):
            return
    raise RuntimeError(tunnel_failure())


def spawn_output(command, environment, cwd, new_group):
    """Starts command and returns it with a file descriptor carrying its merged output."""
    if pty is not None:
        master, slave = pty.openpty()
        try:
            proc = subprocess.Popen(
                command, cwd=cwd, env=environment, stdin=slave, stdout=slave, stderr=slave, start_new_session=new_group
            )
        except (OSError, ValueError, subprocess.SubprocessError):
            os.close(master)
            os.close(slave)
            raise
        os.close(slave)
        return proc, master
    flags = subprocess.CREATE_NEW_PROCESS_GROUP if new_group and os.name == "nt" else 0
    proc = subprocess.Popen(
        command,
        cwd=cwd,
        env=environment,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        creationflags=flags,
    )
    stream = proc.stdout
    if stream is None:
        proc.kill()
        raise RuntimeError("测试进程没有标准输出")
    reader = os.dup(stream.fileno())
    stream.close()
    return proc, reader


class RunOutput:
    """Turns raw test output into log text, one newline per line, and drops XCTest activity lines."""

    def __init__(self):
        self.decoder = codecs.getincrementaldecoder("utf-8")("replace")
        self.pending = ""
        self.hidden = 0

    def feed(self, chunk):
        lines = (self.pending + self.decoder.decode(chunk)).split("\n")
        self.pending = lines.pop()
        return "".join(self._kept(line) for line in lines)

    def finish(self):
        tail, self.pending = self.pending + self.decoder.decode(b"", final=True), ""
        text = self._kept(tail) if tail.strip() else ""
        if self.hidden:
            text += "xctest activity hidden %d lines, see .xcresult\n" % self.hidden
        return text

    def _kept(self, line):
        line = line.rstrip("\r")
        if XCTEST_ACTIVITY_RE.match(line) and XCTEST_ACTIVITY_KEEP not in line:
            self.hidden += 1
            return ""
        return line + "\n"


def parse_devices(text):
    devices = []
    in_online = False
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("=="):
            in_online = line == "== Devices =="
            continue
        if not in_online:
            continue
        match = DEVICE_LINE_RE.search(line)
        if match is None:
            continue
        udid = match.group(1)
        name = line[: match.start()].strip() or udid
        devices.append({"udid": udid, "name": name, "kind": "device"})
    return devices


def sim_runtime_version(runtime):
    match = re.search(r"iOS-(\d+)-(\d+(?:-\d+)?)", runtime or "")
    if match:
        return match.group(1) + "." + match.group(2).replace("-", ".")
    match = re.search(r"iOS[ -](\d+\.\d+)", runtime or "")
    return match.group(1) if match else ""


def parse_simctl_devices(payload):
    devices = []
    for runtime, items in (payload.get("devices") or {}).items():
        if not isinstance(items, list):
            continue
        version = sim_runtime_version(runtime)
        for item in items:
            if not isinstance(item, dict) or item.get("state") != "Booted":
                continue
            if item.get("isAvailable") is False:
                continue
            udid = item.get("udid") or ""
            if SIM_UDID_RE.match(udid) is None:
                continue
            name = item.get("name") or udid
            title = "%s (%s)" % (name, version) if version else name
            devices.append(
                {
                    "udid": udid,
                    "name": title,
                    "link": "Simulator",
                    "kind": "simulator",
                    "label": "%s · Simulator" % title,
                }
            )
    return devices


def list_simulators():
    if sys.platform != "darwin":
        return []
    code, output, _ = run_command(["xcrun", "simctl", "list", "devices", "--json"], 30)
    if code != 0:
        return []
    try:
        payload = json.loads(output)
    except ValueError:
        return []
    return parse_simctl_devices(payload)


def parse_connections(text):
    connections = {}
    for raw in text.splitlines():
        line = raw.strip()
        parts = line.split()
        if not parts or UDID_RE.match(parts[0]) is None:
            continue
        connections[parts[0]] = "Network" if "Network" in line else "USB"
    return connections


def unquote_field(value):
    value = value.strip()
    if len(value) >= 2 and value.startswith('"') and value.endswith('"'):
        return value[1:-1].replace('""', '"')
    return value


def parse_apps(text):
    apps = []
    reader = csv.reader(io.StringIO(text.replace(', "', ',"')))
    for row in reader:
        if len(row) < 1:
            continue
        bundle_id = unquote_field(row[0])
        if bundle_id in ("", "CFBundleIdentifier") or not BUNDLE_RE.match(bundle_id):
            continue
        if "xctrunner" in bundle_id.lower():
            continue
        version = unquote_field(row[1]) if len(row) > 1 else ""
        name = unquote_field(row[2]) if len(row) > 2 else ""
        label = "%s · %s" % (name, bundle_id) if name else bundle_id
        apps.append(
            {
                "bundleId": bundle_id,
                "name": name or bundle_id,
                "version": version,
                "label": label,
            }
        )
    apps.sort(key=lambda app: app["name"].casefold())
    cache_app_names(apps)
    return apps


def parse_team(subject):
    match = TEAM_RE.search(subject or "")
    return match.group(1) if match else ""


def whole_number(value, field, low, high, label):
    message = "%s需要是 %d 到 %d 的整数" % (label, low, high)
    if isinstance(value, str):
        value = value.strip()
        if not value.isdigit():
            raise FieldError(field, message)
        value = int(value)
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise FieldError(field, message)
    if isinstance(value, float) and not value.is_integer():
        raise FieldError(field, message)
    number = int(value)
    if number < low or number > high:
        raise FieldError(field, message)
    return number


def signing_team():
    override = os.environ.get("DEVELOPMENT_TEAM", "").strip()
    if override or backend() == "goios":
        return override
    code, pem, _ = run_command(["security", "find-certificate", "-c", "Apple Development", "-p"], 15)
    if code != 0 or "BEGIN CERTIFICATE" not in pem:
        return ""
    completed = subprocess.run(
        ["openssl", "x509", "-noout", "-subject"],
        input=pem,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=10,
        check=False,
    )
    return parse_team(completed.stdout)


def device_title(name, model, version):
    """Model and iOS version, led by the device name only when the user has renamed the phone."""
    title = model or name
    if version:
        title = "%s (%s)" % (title, version)
    if name and model and name not in GENERIC_NAMES and name != model:
        title = "%s · %s" % (name, title)
    return title


def marketing_names():
    try:
        devices = devicectl_json(["list", "devices"], 30).get("devices") or []
    except RuntimeError:
        return {}
    names = {}
    for device in devices:
        hardware = device.get("hardwareProperties") or {}
        if hardware.get("udid") and hardware.get("marketingName"):
            names[hardware["udid"]] = hardware["marketingName"]
    return names


def list_devices():
    if backend() == "goios":
        devices = []
        for item in go_devices():
            udid = item.get("Udid") or ""
            if item.get("Unpaired"):
                name = "未配对，先在手机上信任这台电脑"
                devices.append({"udid": udid, "name": name, "link": "", "kind": "device", "label": "%s · %s" % (udid, name)})
                continue
            link = "Network" if (item.get("ConnectionType") or "") == "Network" else "USB"
            name = device_title(item.get("DeviceName") or "", marketing_name(item.get("ProductType")), item.get("ProductVersion") or "")
            devices.append({"udid": udid, "name": name or udid, "link": link, "kind": "device", "label": "%s · %s" % (name or udid, link)})
        return devices
    code, output, error = run_command(["xcrun", "xctrace", "list", "devices"], 30)
    if code != 0:
        simulators = list_simulators()
        if simulators:
            return simulators
        raise RuntimeError((error or output or "读取设备失败").strip())
    devices = parse_devices(output)
    _, connection_text, _ = run_command(["idevice_id", "-l", "-n"], 15)
    connections = parse_connections(connection_text)
    models = marketing_names()
    for device in devices:
        match = VERSION_RE.match(device["name"])
        if match is not None:
            device["name"] = device_title(match.group(1), models.get(device["udid"], ""), match.group(2))
        link = connections.get(device["udid"], "")
        device["link"] = link
        device["kind"] = "device"
        device["label"] = "%s · %s" % (device["name"], link) if link else device["name"]
    return devices + list_simulators()


def list_apps(udid):
    if is_simulator(udid):
        if backend() == "goios":
            raise RuntimeError("模拟器只支持 Xcode 方式")
        return list_simulator_apps(udid)
    if UDID_RE.match(udid or "") is None:
        raise RuntimeError("先选择一台 iPhone 或已启动的模拟器")
    if backend() == "goios":
        return go_apps(udid)
    _, connection_text, _ = run_command(["idevice_id", "-l", "-n"], 15)
    network = parse_connections(connection_text).get(udid) == "Network"
    attempts = (["-n"], []) if network else ([], ["-n"])
    error = "读取应用列表失败"
    for flag in attempts:
        code, output, err = run_command(
            ["ideviceinstaller", "-u", udid, *flag, "list", "--user"],
            30,
        )
        if code == 0:
            return parse_apps(output)
        error = (err or output or error).strip()
    raise RuntimeError(error)


def go_apps(udid):
    apps = []
    for item in go_ios_json(["apps"], 60, udid):
        bundle_id = item.get("CFBundleIdentifier") or ""
        if not BUNDLE_RE.match(bundle_id) or "xctrunner" in bundle_id.lower():
            continue
        name = item.get("CFBundleDisplayName") or item.get("CFBundleName") or ""
        apps.append(
            {
                "bundleId": bundle_id,
                "name": name or bundle_id,
                "version": item.get("CFBundleShortVersionString") or "",
                "label": "%s · %s" % (name, bundle_id) if name else bundle_id,
            }
        )
    apps.sort(key=lambda app: app["name"].casefold())
    cache_app_names(apps)
    return apps


def list_simulator_apps(udid):
    code, output, error = run_command(["xcrun", "simctl", "listapps", udid], 30)
    if code != 0:
        raise RuntimeError((error or output or "读取模拟器应用失败").strip())
    converted = subprocess.run(
        ["plutil", "-convert", "json", "-o", "-", "-"],
        input=output,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=15,
        check=False,
    )
    if converted.returncode != 0:
        raise RuntimeError((converted.stderr or "解析模拟器应用列表失败").strip())
    try:
        payload = json.loads(converted.stdout)
    except ValueError as exc:
        raise RuntimeError("解析模拟器应用列表失败") from exc
    if not isinstance(payload, dict):
        raise RuntimeError("解析模拟器应用列表失败")
    apps = []
    for bundle_id, item in payload.items():
        if not isinstance(item, dict):
            continue
        if not BUNDLE_RE.match(bundle_id) or "xctrunner" in bundle_id.lower():
            continue
        if item.get("ApplicationType") != "User":
            continue
        name = item.get("CFBundleDisplayName") or item.get("CFBundleName") or bundle_id
        version = item.get("CFBundleShortVersionString") or ""
        apps.append(
            {
                "bundleId": bundle_id,
                "name": name or bundle_id,
                "version": version,
                "label": "%s · %s" % (name, bundle_id) if name else bundle_id,
            }
        )
    apps.sort(key=lambda app: app["name"].casefold())
    cache_app_names(apps)
    return apps


def free_port():
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    finally:
        probe.close()
    return port


def stub_rpc(local_port, method, timeout):
    body = json.dumps({"jsonrpc": "2.0", "id": 0, "method": method, "params": {}}).encode("utf-8")
    request = urllib.request.Request(
        "http://127.0.0.1:%d/" % local_port,
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            data = json.loads(response.read().decode("utf-8", "replace"))
    except (OSError, ValueError, urllib.error.URLError):
        return None
    return data if isinstance(data, dict) else None


def stub_capabilities(info):
    """Extracts normalized capability metadata from a stub app_info response."""
    if not isinstance(info, dict):
        return {}
    caps = {}
    proto = info.get("protocol_version")
    if isinstance(proto, int) and proto >= 1:
        caps["protocol_version"] = proto
    source_caps = info.get("source_capabilities")
    if isinstance(source_caps, dict):
        if source_caps.get("hit_test_version") == 1:
            caps["hit_test"] = True
        if source_caps.get("diagnostics_version") == 1:
            caps["diagnostics"] = True
    features = info.get("features")
    if isinstance(features, dict):
        for key in ("zero_dependency_http", "canonical_roles", "native_values",
                    "swiftui_elements", "keyboard_state", "app_state", "fps_perf"):
            if features.get(key) is True:
                caps[key] = True
    return caps


def stub_message(check, bundle_id, port):
    state = check["state"]
    if state == "ok":
        name = check.get("name")
        target = "%s（%s）" % (name, bundle_id) if name else bundle_id
        text = "%s 已接入插桩，端口 %d 应答正常" % (target, port)
        caps = check.get("capabilities") or {}
        tags = []
        if caps.get("protocol_version", 1) >= 2:
            tags.append("v%d" % caps["protocol_version"])
        if caps.get("zero_dependency_http"):
            tags.append("零依赖HTTP")
        if caps.get("swiftui_elements"):
            tags.append("SwiftUI")
        if caps.get("hit_test"):
            tags.append("HitTest")
        if caps.get("fps_perf"):
            tags.append("FPS")
        if tags:
            text += " [%s]" % " / ".join(tags)
    elif state == "legacy":
        text = "端口 %d 有插桩响应，但插桩版本较旧，无法确认属于 %s" % (port, bundle_id)
    elif state == "other":
        owner = check.get("owner") or ""
        if not owner:
            text = "端口 %d 已被其他应用的旧版插桩占用，不是 %s，无法确定是哪个应用；先在手机上关掉其他接入插桩的应用" % (port, bundle_id)
        elif check.get("closeError"):
            text = "端口 %d 已被 %s 的插桩占用，不是 %s；自动关闭失败（%s），先在手机上关掉那个应用" % (
                port, owner, bundle_id, check["closeError"])
        else:
            text = "端口 %d 已被 %s 的插桩占用，不是 %s；先在手机上关掉那个应用" % (port, owner, bundle_id)
    else:
        text = "%s 在端口 %d 上没有插桩响应：应用未接入插桩，或装的不是接入插桩的 Debug 包" % (bundle_id, port)
    if check.get("closed"):
        text += "；已自动关闭原先占用该端口的 %s" % check["closed"]
    return text


def stub_owner(local_port):
    reply = stub_rpc(local_port, "app_info", 2)
    if not isinstance(reply, dict):
        return {}
    info = reply.get("result")
    return info if isinstance(info, dict) else {}


def stub_answers(local_port):
    reply = stub_rpc(local_port, "kill_process", 1)
    return reply is not None and "result" in reply


def launch_app(udid, bundle_id, environment):
    if is_simulator(udid):
        run_command(["xcrun", "simctl", "terminate", udid, bundle_id], 15)
        child_env = os.environ.copy()
        for key, value in (environment or {}).items():
            child_env["SIMCTL_CHILD_%s" % key] = str(value)
        completed = subprocess.run(
            ["xcrun", "simctl", "launch", udid, bundle_id],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=60,
            env=child_env,
        )
        if completed.returncode != 0:
            lines = (completed.stderr or completed.stdout or "simctl launch exited %d" % completed.returncode).strip().splitlines()
            raise RuntimeError("启动 %s 失败：%s" % (bundle_id, lines[-1] if lines else ""))
        return
    if backend() == "goios":
        ensure_tunnel(udid)
        options = ["--env=%s=%s" % pair for pair in environment.items()]
        try:
            launch = ["launch", bundle_id, "--kill-existing", *tunnel_info_args()]
            go_ios_run(launch + options, 60, udid)
        except RuntimeError as exc:
            raise RuntimeError("启动 %s 失败：%s" % (bundle_id, exc)) from exc
        return
    command = ["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing"]
    if environment:
        command += ["--environment-variables", json.dumps(environment)]
    code, output, error = run_command(command + [bundle_id], 60)
    if code != 0:
        lines = (error or output or "devicectl exited %d" % code).strip().splitlines()
        raise RuntimeError("启动 %s 失败：%s" % (bundle_id, lines[-1] if lines else ""))
    return


def install_app_ipa(udid, ipa_path):
    """Install a local .ipa, .app, or .xcarchive bundle onto the target iOS device or Simulator."""
    target = pathlib.Path(ipa_path).expanduser().resolve()
    if not target.exists():
        raise RuntimeError("找不到安装包：%s" % ipa_path)
    if target.suffix.lower() == ".xcarchive" and target.is_dir():
        apps_dir = target / "Products" / "Applications"
        apps = sorted(apps_dir.glob("*.app")) if apps_dir.is_dir() else []
        if not apps:
            raise RuntimeError("xcarchive 中找不到 .app：%s" % ipa_path)
        target = apps[0]
    if is_simulator(udid):
        code, output, error = run_command(["xcrun", "simctl", "install", udid, str(target)], 180)
        if code != 0:
            lines = (error or output or "simctl install exited %d" % code).strip().splitlines()
            raise RuntimeError("模拟器安装 %s 失败：%s" % (target.name, lines[-1] if lines else ""))
        return str(target)
    if backend() == "goios":
        go_ios_run(["install", "--path=%s" % target, "--udid=%s" % udid], 180)
        return str(target)
    code, output, error = run_command(["xcrun", "devicectl", "device", "install", "app", "--device", udid, str(target)], 180)
    if code != 0:
        lines = (error or output or "devicectl install exited %d" % code).strip().splitlines()
        raise RuntimeError("真机安装 %s 失败：%s" % (target.name, lines[-1] if lines else ""))
    return str(target)


def devicectl_json(args, timeout):
    payload = {}
    with tempfile.TemporaryDirectory() as folder:
        result_path = str(pathlib.Path(folder) / "result.json")
        code, output, error = run_command(["xcrun", "devicectl"] + args + ["--json-output", result_path], timeout)
        if code != 0 or not os.path.exists(result_path):
            lines = (error or output or "devicectl exited %d" % code).strip().splitlines()
            raise RuntimeError(lines[-1] if lines else "devicectl exited %d" % code)
        with open(result_path, encoding="utf-8") as handle:
            payload = json.load(handle).get("result") or {}
    return payload


def app_pids(udid, bundle_id):
    apps = devicectl_json(["device", "info", "apps", "--device", udid, "--bundle-id", bundle_id], 30).get("apps") or []
    urls = [app["url"] for app in apps if app.get("url")]
    if not urls:
        return []
    processes = devicectl_json(["device", "info", "processes", "--device", udid], 30).get("runningProcesses") or []
    return [
        process["processIdentifier"]
        for process in processes
        if any((process.get("executable") or "").startswith(url) for url in urls)
    ]


def terminate_app(udid, bundle_id):
    if is_simulator(udid):
        code, output, error = run_command(["xcrun", "simctl", "terminate", udid, bundle_id], 30)
        if code != 0:
            lines = (error or output or "simctl terminate exited %d" % code).strip().splitlines()
            raise RuntimeError("结束 %s 失败：%s" % (bundle_id, lines[-1] if lines else ""))
        return
    if backend() == "goios":
        ensure_tunnel(udid)
        try:
            kill = ["kill", bundle_id, *tunnel_info_args()]
            go_ios_run(kill, 30, udid)
        except RuntimeError as exc:
            raise RuntimeError("结束 %s 失败：%s" % (bundle_id, exc)) from exc
        return
    pids = app_pids(udid, bundle_id)
    if not pids:
        raise RuntimeError("没有找到 %s 的进程" % bundle_id)
    for pid in pids:
        code, output, error = run_command(
            ["xcrun", "devicectl", "device", "process", "terminate", "--device", udid, "--pid", str(pid)], 30
        )
        if code != 0:
            lines = (error or output or "devicectl exited %d" % code).strip().splitlines()
            raise RuntimeError("结束 %s 失败：%s" % (bundle_id, lines[-1] if lines else ""))


def release_port(udid, owner, local_port):
    """Terminates the app holding the stub port; returns an error text, or "" once the port is free."""
    try:
        terminate_app(udid, owner)
    except (RuntimeError, subprocess.TimeoutExpired, ValueError) as exc:
        return str(exc)
    deadline = time.time() + 3
    while time.time() < deadline:
        if not stub_answers(local_port):
            return ""
        time.sleep(0.3)
    return "端口仍有应答"


def _build_stub_ok_or_other(info, bundle_id):
    owner = info.get("bundle_id") or ""
    if not owner:
        return {"state": "legacy", "usable": False}
    entry = {
        "state": "ok" if owner == bundle_id else "other",
        "owner": owner,
        "name": info.get("name") or "",
        "version": info.get("version") or "",
        "usable": False,
    }
    caps = stub_capabilities(info)
    if caps:
        entry["capabilities"] = caps
    return entry


def start_command_forward(udid, device_port):
    """Expose the Runner's on-device command port on a free local port.

    Returns (proc, local_port); proc is None for simulators (the port is already local).
    """
    if is_simulator(udid):
        return None, int(device_port)
    local = free_port()
    if backend() == "goios":
        command = [go_ios(), "forward", str(local), str(device_port), "--udid=%s" % udid]
        missing = "没有找到 go-ios"
    else:
        command = ["iproxy", "-u", udid, "%d:%d" % (local, int(device_port))]
        missing = "没有 iproxy，先安装 libimobiledevice"
    try:
        proc = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError as exc:
        raise RuntimeError(missing) from exc
    return proc, local


def probe_stub(udid, bundle_id, port):
    """Probe the stub over usbmux (device) or direct localhost (simulator) with single-launch fast path."""
    sim = is_simulator(udid)
    proxy = None
    if sim:
        local = int(port)
    else:
        local = free_port()
        if backend() == "goios":
            command = [go_ios(), "forward", str(local), str(port), "--udid=%s" % udid]
            missing = "没有找到 go-ios"
        else:
            _, connection_text, _ = run_command(["idevice_id", "-l", "-n"], 15)
            network = parse_connections(connection_text).get(udid) == "Network"
            command = ["iproxy", "-u", udid] + (["-n"] if network else []) + ["%d:%d" % (local, port)]
            missing = "没有 iproxy，先安装 libimobiledevice"
        try:
            proxy = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError as exc:
            raise RuntimeError(missing) from exc
    check = {"state": "none", "usable": False}
    closed = ""
    ready = False
    try:
        # Fast pre-check: wait briefly for proxy setup on device, then check if port already answers.
        if not sim:
            time.sleep(0.2)
        if stub_answers(local):
            owner_info = stub_owner(local)
            owner = owner_info.get("bundle_id") or ""
            if owner == bundle_id:
                check = _build_stub_ok_or_other(owner_info, bundle_id)
                ready = True
            else:
                failure = release_port(udid, owner, local) if owner else "占用方未知"
                if failure:
                    check = {"state": "other", "owner": owner, "closeError": failure, "usable": False}
                    ready = True
                else:
                    closed = owner
        if not ready:
            # Port is free: launch target ONCE with stubPort set.
            launch_app(udid, bundle_id, {"stubPort": str(port)})
            deadline = time.time() + STUB_WAIT
            alive = False
            while time.time() < deadline:
                if stub_answers(local):
                    alive = True
                    break
                time.sleep(0.2)
            if not alive:
                check = {"state": "none", "usable": False}
            else:
                check = _build_stub_ok_or_other(stub_owner(local), bundle_id)
    finally:
        if proxy is not None:
            proxy.terminate()
            try:
                proxy.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proxy.kill()
    if closed:
        check["closed"] = closed
    if not isinstance(check, dict):
        check = {"state": "none", "usable": False}
    check = _with_usable(check)
    check["message"] = stub_message(check, bundle_id, port)
    return check


def _with_usable(check):
    """Sets usable on the probe dict. The parameter stays untyped so a bool can sit beside the strings."""
    check["usable"] = check.get("state") in ("ok", "legacy")
    return check


def stub_preflight(udid, bundle_id, port):
    """Returns the data port to hand the runner and one log line explaining the choice."""
    if port <= 0:
        return 0, ""
    try:
        check = probe_stub(udid, bundle_id, port)
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        return port, "stub check skipped: %s；交给 Runner 自行探测\n" % exc
    if check["state"] == "ok":
        closed = " closed %s" % check["closed"] if check.get("closed") else ""
        return port, "stub check success %s port %d%s\n" % (bundle_id, port, closed)
    if check["usable"]:
        return port, "stub check %s: %s\n" % (check["state"], check["message"])
    return 0, "stub check %s: %s；本轮不用插桩，改用截图\n" % (check["state"], check["message"])


_STAMP_LOCK = threading.Lock()


def new_stamp(reserve_kind=None):
    """Second-resolution timestamp used in run names.

    With ``reserve_kind`` the matching ``<kind>-<stamp>`` round directory is created atomically, bumping
    the second until a free name is found, so two devices starting in the same second never share a round.
    """
    if not reserve_kind:
        return datetime.now().strftime("%Y%m%d-%H%M%S")
    with _STAMP_LOCK:
        moment = datetime.now()
        os.makedirs(ROUNDS_DIR, exist_ok=True)
        for _ in range(600):
            stamp = moment.strftime("%Y%m%d-%H%M%S")
            try:
                os.mkdir(os.path.join(ROUNDS_DIR, "%s-%s" % (reserve_kind, stamp)))
                return stamp
            except FileExistsError:
                moment += timedelta(seconds=1)
        raise RuntimeError("无法为本轮运行分配唯一时间戳")


def round_home(kind, stamp, create=True):
    """One directory for a single run or check: its log, xcresult, pulled files, and crash report."""
    folder = str(pathlib.Path(ROUNDS_DIR) / ("%s-%s" % (kind, stamp)))
    if create:
        os.makedirs(folder, exist_ok=True)
    return folder


def run_paths(stamp, create=True):
    base = round_home("run", stamp, create=create)
    return {
        "log": os.path.join(base, "run-%s.log" % stamp),
        "xcresult": os.path.join(base, "run-%s.xcresult" % stamp),
        "crash": os.path.join(base, "crash"),
        "device": os.path.join(base, "device"),
    }


def check_paths(stamp):
    base = round_home("check", stamp)
    return {
        "log": os.path.join(base, "check-%s.log" % stamp),
        "xcresult": os.path.join(base, "check-%s.xcresult" % stamp),
    }


def run_artifacts(stamp):
    return list(run_paths(stamp, create=False).values())


def _round_dirs():
    return [ROUNDS_DIR] if os.path.isdir(ROUNDS_DIR) else []


def list_runs():
    stamps = set()
    for root in _round_dirs():
        for name in os.listdir(root):
            match = re.match(r"^run-(\d{8}-\d{6})", name)
            if match:
                stamps.add(match.group(1))
    return sorted(stamps)


def keep_runs_count(value=None):
    """How many round directories .local/rounds keeps; PEREGRINE_KEEP_RUNS overrides the default, 0 keeps everything."""
    text = value if value is not None else os.environ.get("PEREGRINE_KEEP_RUNS", "")
    if str(text).strip() == "":
        return KEEP_RUNS
    return whole_number(text, "keep", 0, 100000, "保留轮数")


def prune_runs(keep, allow_zero=False):
    """Removes the oldest rounds beyond keep, with their checks and export zips; returns how many went."""
    if keep < 0 or (keep == 0 and not allow_zero) or not _round_dirs():
        return 0
    stamps = {}
    for root in _round_dirs():
        for name in os.listdir(root):
            match = re.match(r"^(?:run|check|peregrine-run)-(\d{8}-\d{6})", name)
            if match:
                stamps.setdefault(match.group(1), []).append(os.path.join(root, name))
    old = sorted(stamps) if keep == 0 else sorted(stamps)[:-keep]
    for stamp in old:
        for item in stamps[stamp]:
            if os.path.isdir(item):
                shutil.rmtree(item, ignore_errors=True)
            elif os.path.exists(item):
                os.remove(item)
    return len(old)


def parse_env(pairs):
    extra = {}
    for pair in pairs or []:
        key, sep, value = pair.partition("=")
        if not sep or ENV_RE.match(key) is None:
            raise FieldError("env", "环境变量要写成 KEY=VALUE：%s" % pair)
        extra[key] = value
    return extra


def test_command(udid, test, result_path, team):
    if backend() == "goios":
        if is_simulator(udid):
            raise RuntimeError("模拟器只支持 Xcode 方式")
        return [sys.executable, RUNTEST_PATH, "--udid", udid, "--test", test]
    command = [
        "xcodebuild",
        "test",
        "-workspace",
        "Peregrine.xcworkspace",
        "-scheme",
        "PeregrineRunner",
        "-configuration",
        "Debug",
        "-destination",
        test_destination(udid),
        "-only-testing:%s" % TESTS[test],
        "-resultBundlePath",
        result_path,
        "-allowProvisioningUpdates",
    ]
    if team:
        command.append("DEVELOPMENT_TEAM=%s" % team)
    return command


def test_environment(bundle_id, duration, throttle, dataport, extra=None, shots="off", perf=False):
    """The page and CLI fields own these; a value left in the shell would override an empty field."""
    environment = os.environ.copy()
    for key in RUN_FIELDS:
        environment.pop(key, None)
    environment.update(extra or {})
    if bundle_id:
        environment["PEREGRINE_BUNDLEID"] = bundle_id
    if duration:
        environment["PEREGRINE_DURATION"] = str(duration)
    if throttle:
        environment["PEREGRINE_THROTTLE"] = str(throttle)
    if dataport > 0:
        environment["PEREGRINE_DATAPORT"] = str(dataport)
    if shots in SHOTS_MODES and shots != "off":
        environment["PEREGRINE_SHOTS"] = shots
    if perf:
        environment["PEREGRINE_PERF"] = "1"
    # xcodebuild only forwards variables declared in the scheme or prefixed
    # TEST_RUNNER_. Mirror key runtime options as TEST_RUNNER_* for safety.
    host_only_keys = {
        "PEREGRINE_BACKEND",
        "PEREGRINE_LAUNCH_HOST",
        "PEREGRINE_LAUNCH_PORT",
        "PEREGRINE_HOST_WATCHDOG_GRACE_SECONDS",
        "PEREGRINE_HOST_STALL_SECONDS",
        "PEREGRINE_LIVE_DIAG_INTERVAL",
        "PEREGRINE_LIFECYCLE_SOURCE",
        "PEREGRINE_LIFECYCLE_ARTIFACTS",
        "PEREGRINE_TUNNEL_INFO_PORT",
    }
    known_forward_keys = {
        "PEREGRINE_OBSERVATION_TRACE",
        "PEREGRINE_IDLE_WAIT_SECONDS",
        "PEREGRINE_PROTECTED_IDLE_WAIT_SECONDS",
        "PEREGRINE_EXPLORATION_POLICY",
        "PEREGRINE_OCR_FALLBACK",
        "PEREGRINE_BLIND_GRID",
        "PEREGRINE_INPUT_SEED",
        "PEREGRINE_INPUT_CASES",
        "PEREGRINE_INPUT_MAX_LENGTH",
        "PEREGRINE_STRINGS",
        "PEREGRINE_SHOTS_LIMIT",
        "PEREGRINE_SHOTS_RAW",
        "PEREGRINE_COVERAGE_DIR",
        "PEREGRINE_SEED",
        "PEREGRINE_BUILD_VERSION",
        "ACTION_TIMEOUT_MS",
        "SCENE_CALLBACK",
        "SCENE_CONFIG_URL",
    }
    dynamic_peregrine_keys = {
        key for key in list(environment.keys())
        if key.startswith("PEREGRINE_") and key not in host_only_keys
    }
    for forward_key in sorted(known_forward_keys | dynamic_peregrine_keys):
        environment.pop("TEST_RUNNER_" + forward_key, None)
        if forward_key in environment:
            environment["TEST_RUNNER_" + forward_key] = environment[forward_key]
    return environment


def observation_trace_requested(environment=None):
    """Match the runner's opt-in exactly, using the effective launch environment."""
    return (os.environ if environment is None else environment).get("PEREGRINE_OBSERVATION_TRACE") == "1"


def collect_command(udid, bundle_id, since, log_path, out, events_path=None, until=None, dsym_path=None):
    command = [
        sys.executable,
        COLLECT_PATH,
        "--udid", udid,
        "--bundle-id", bundle_id,
        "--since", since,
        "--log", log_path,
        "--out", out,
    ]
    if events_path is not None:
        command.extend(["--events", os.fsdecode(events_path)])
    if until is not None:
        command.extend(["--until", str(until)])
    dsym = dsym_path or os.environ.get("PEREGRINE_DSYM_DIR") or ""
    if dsym:
        command.extend(["--dsym", os.fsdecode(dsym)])
    return command


# noinspection SpellCheckingInspection,GrazieInspection
def install_commands(udid, team):
    """Builds the runner on this Mac and installs it, so other hosts can run it through go-ios."""
    if is_simulator(udid):
        raise RuntimeError("install 只把 Runner 装到真机，供其他电脑经 go-ios 运行")
    derived = BUILD_DIR
    build = [
        "xcodebuild",
        "build-for-testing",
        "-workspace",
        "Peregrine.xcworkspace",
        "-scheme",
        "PeregrineRunner",
        "-configuration",
        "Debug",
        "-destination",
        "platform=iOS,id=%s" % udid,
        "-derivedDataPath",
        derived,
        "-allowProvisioningUpdates",
    ]
    if team:
        build.append("DEVELOPMENT_TEAM=%s" % team)
    app = os.path.join(derived, "Build", "Products", "Debug-iphoneos", "PeregrineRunner-Runner.app")
    install = ["xcrun", "devicectl", "device", "install", "app", "--device", udid, app]
    return build, install

def pull_report(copied, missing):
    """One success line, plus the names that were requested and did not arrive."""
    lines = ["device files success %s" % " ".join(copied)]
    if missing:
        lines.append("device files missing %s" % " ".join(missing))
    return "\n".join(lines) + "\n"


def result_file_errors(copied, shots="off"):
    """Only unconditional results and explicitly requested screenshots are required."""
    required = ("peregrine-events.jsonl", "peregrine-coverage.txt")
    errors = ["missing device result: %s" % name for name in required if name not in copied]
    if shots != "off" and not {"peregrine-shots.zip", "peregrine-shots"}.intersection(copied):
        errors.append("missing requested screenshots: peregrine-shots.zip or peregrine-shots")
    return errors


BLOCKED_END_REASONS = frozenset(("paywall_exit_exhausted", "paywall_exit_unverified", "image_preview_exhausted"))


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



def _collect_result_files(fetch, out, names, trace_requested, shots_folder=False):
    """Stage a fresh collection, then validate the trace exactly once before reporting success.

    fetch only receives fixed result names or names validated by load_manifest.
    A failed trace still leaves the acquired files available for diagnosis.
    """
    copied, missing, trace_errors = [], [], []
    with tempfile.TemporaryDirectory() as scratch:
        stage = pathlib.Path(scratch)

        def acquire(name, limit=None, directory=False):
            staged = stage / name
            found = fetch(name, staged, limit, directory)
            if not found:
                return False
            if staged.is_symlink() or not (staged.is_dir() if directory else staged.is_file()):
                raise RuntimeError("invalid result file: %s" % name)
            if limit is not None and staged.stat().st_size > limit:
                raise RuntimeError("file size budget: %s" % name)
            copied.append(name)
            return True

        def trace_acquire(name, limit, required=False):
            try:
                if acquire(name, limit):
                    return True
                if required:
                    missing.append(name)
                    trace_errors.append("missing observation trace file: %s" % name)
            except (OSError, RuntimeError, subprocess.TimeoutExpired) as collect_exc:
                trace_errors.append("observation trace collection %s: %s" % (name, collect_exc))
            return False

        manifest = None
        if trace_acquire(OBSERVATION_MANIFEST, OBSERVATION_MANIFEST_LIMIT):
            try:
                from observation_trace import load_manifest
                manifest = load_manifest(stage / OBSERVATION_MANIFEST)
                # Keep the acquisition boundary fixed even if a reader's contract changes.
                declared = [segment["name"] for segment in manifest["segments"]]
                if not declared or declared != list(OBSERVATION_SEGMENTS[:len(declared)]):
                    raise ValueError("unsafe observation segment names or count")
            except (OSError, ValueError, TypeError, KeyError, RecursionError) as exc:
                trace_errors.append("observation trace manifest: %s" % exc)
                manifest = None

        for name in names:
            if not acquire(name):
                missing.append(name)
        if shots_folder and "peregrine-shots.zip" not in copied:
            try:
                acquire("peregrine-shots", directory=True)
            except (OSError, RuntimeError, subprocess.TimeoutExpired):
                # Never lose already-pulled events.jsonl / coverage.txt if optional raw shots folder times out.
                pass

        if manifest is not None:
            for segment in manifest["segments"]:
                trace_acquire(segment["name"], segment["bytes"], required=True)
        elif not trace_errors:
            # No manifest is valid only for historical single-file traces. The
            # reader rejects a new storage header whose manifest has disappeared.
            trace_acquire(OBSERVATION_FILE, OBSERVATION_FILE_LIMIT, required=trace_requested)

        if OBSERVATION_FILE in copied and not trace_errors:
            try:
                from observation_trace import read_records, require_complete
                require_complete(read_records(stage / OBSERVATION_FILE))
            except (OSError, ValueError, TypeError, RecursionError) as exc:
                trace_errors.append("observation trace integrity: %s" % exc)

        os.makedirs(out, exist_ok=True)
        output_dir = pathlib.Path(out)
        # A prior pull must never supply a segment missing from this collection.
        # Only the exact trace whitelist is ours to replace; unknown files stay.
        for name in (OBSERVATION_MANIFEST,) + OBSERVATION_SEGMENTS:
            target = output_dir / name
            if target.is_symlink() or target.is_file():
                target.unlink()
            elif target.exists():
                raise RuntimeError("observation trace destination is not a file: %s" % name)
        for name in copied:
            source, destination = stage / name, output_dir / name
            if source.is_dir():
                shutil.copytree(source, destination, dirs_exist_ok=True)
            else:
                shutil.copy2(source, destination)
        if trace_errors:
            raise RuntimeError("; ".join(trace_errors))
        if not copied:
            raise RuntimeError("Runner 临时目录里没有结果文件")
    return copied, missing


def _local_result_fetcher(root):
    def fetch(name, destination, limit, directory):
        source = root / name
        if source.is_symlink():
            raise RuntimeError("symlink result file: %s" % name)
        if not source.exists():
            return False
        if directory:
            if not source.is_dir():
                raise RuntimeError("invalid result directory: %s" % name)
            shutil.copytree(source, destination)
        else:
            if not source.is_file():
                raise RuntimeError("invalid result file: %s" % name)
            if limit is None:
                shutil.copy2(source, destination)
            else:
                # Check the opened file, not just a path that could be replaced
                # between stat and copy. Bound growth during the copy as well.
                flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                with os.fdopen(os.open(source, flags), "rb") as stream:
                    info = os.fstat(stream.fileno())
                    if not stat.S_ISREG(info.st_mode):
                        raise RuntimeError("invalid result file: %s" % name)
                    if info.st_size > limit:
                        raise RuntimeError("file size budget: %s" % name)
                    count = 0
                    with destination.open("wb") as output:
                        while True:
                            chunk = stream.read(min(1024 * 1024, limit - count + 1))
                            if not chunk:
                                break
                            count += len(chunk)
                            if count > limit:
                                raise RuntimeError("file size budget: %s" % name)
                            output.write(chunk)
        return True
    return fetch


def _missing_result_file(message):
    """Only an absent optional trace may be ignored, never a transfer/access error.

    Wireless CoreDevice reports a missing container path as error 7000 with
    "Failed to retrieve the file node", the same text returned for a name that
    is not in the container. Match that phrase, not the numeric code alone.
    """
    message = message.lower()
    return any(marker in message for marker in (
        "not found", "no such file", "does not exist", "doesn't exist", "doesn’t exist",
        "object_not_found", "objectnotfound", "nsfilereadnosuchfileerror",
        "failed to retrieve the file node"))


def pull_device_files(udid, bundle_id, out, previous=False, trace_requested=False):
    names = list(DEVICE_FILES)
    folder = PREVIOUS_FOLDER + "/" if previous else ""
    if bundle_id and not previous:
        if BUNDLE_RE.fullmatch(bundle_id) is None:
            raise RuntimeError("invalid result bundle id")
        names.append("peregrine-%s.reuse.json" % bundle_id)
    if is_simulator(udid):
        return pull_simulator_files(udid, names, out, previous, trace_requested)
    goios = backend() == "goios"

    def fetch(name, destination, limit, directory):
        if goios:
            # fsync pulls into a directory. Give each attempt an empty directory
            # so success can never be inferred from an earlier destination file.
            with tempfile.TemporaryDirectory() as scratch:
                try:
                    go_ios_run(
                        ["fsync", "--app=%s" % RUNNER_CONTAINER, "pull",
                         "--srcPath=/tmp/%s%s" % (folder, name), "--dstPath=%s" % scratch],
                        DEVICE_PULL_TIMEOUT, udid)
                except RuntimeError as exc:
                    if limit is not None and not _missing_result_file(str(exc)):
                        raise
                    return False
                source = pathlib.Path(scratch) / name
                return _local_result_fetcher(source.parent)(name, destination, limit, directory)
        code, output, error = run_command(
            ["xcrun", "devicectl", "device", "copy", "from", "--device", udid,
             "--domain-type", "appDataContainer", "--domain-identifier", RUNNER_CONTAINER,
             "--source", "tmp/%s%s" % (folder, name), "--destination", str(destination)],
            DEVICE_PULL_TIMEOUT)
        if code != 0:
            if limit is not None and not _missing_result_file(error or output):
                raise RuntimeError((error or output or "devicectl exited %d" % code).strip())
            return False
        return destination.exists() or destination.is_symlink()

    return _collect_result_files(fetch, out, names, trace_requested, shots_folder=True)


def pull_simulator_files(udid, names, out, previous, trace_requested=False):
    code, output, error = run_command(
        ["xcrun", "simctl", "get_app_container", udid, RUNNER_CONTAINER, "data"],
        DEVICE_PULL_TIMEOUT)
    if code != 0:
        lines = (error or output or "simctl exited %d" % code).strip().splitlines()
        raise RuntimeError(lines[-1] if lines else "simctl failed")
    pulled = pathlib.Path(output.strip()) / "tmp"
    if previous:
        pulled /= PREVIOUS_FOLDER
    if pulled.is_symlink() or not pulled.is_dir():
        raise RuntimeError("Runner 临时目录里没有结果文件")
    return _collect_result_files(_local_result_fetcher(pulled), out, names, trace_requested, shots_folder=True)



def write_export(stamp, handle):
    root = "peregrine-run-%s" % stamp
    with zipfile.ZipFile(handle, "w", zipfile.ZIP_DEFLATED) as archive:
        for artifact in run_artifacts(stamp):
            if os.path.isfile(artifact):
                archive.write(artifact, os.path.join(root, os.path.basename(artifact)))
                continue
            parent = os.path.dirname(artifact)
            for folder, _, files in os.walk(artifact):
                for name in files:
                    full = os.path.join(folder, name)
                    archive.write(full, os.path.join(root, os.path.relpath(full, parent)))
        status_path = os.path.join(os.path.dirname(run_paths(stamp)["log"]), "run-status.json")
        if os.path.isfile(status_path):
            archive.write(status_path, os.path.join(root, "run-status.json"))
            with open(status_path, encoding="utf-8") as status_file:
                note = status_file.read()
        else:
            note = "outcome unknown: legacy run has no lifecycle status; evidence completeness is unverified.\n"
        archive.writestr(os.path.join(root, "RESULT.txt"), "Export success only means the available files were archived.\n" + note)
