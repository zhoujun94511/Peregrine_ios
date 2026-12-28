"""Device, build, and result helpers shared by the launch page and the command line."""

import atexit
import codecs
import hashlib
import json
import os
import pathlib
import platform
import re
import shutil
import socket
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


_STAMP_LOCK = threading.Lock()
_LAST_STAMP = ""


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
        "PEREGRINE_LAUNCH_TOKEN",
        "PEREGRINE_SUITE_WEBHOOK",
        "PEREGRINE_REPORT_BASE_URL",
        "PEREGRINE_IPA_DIR",
        "PEREGRINE_DSYM_DIR",
        "PEREGRINE_BUILD_AUTH_HEADER",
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


from core_parsers import (  # noqa: E402
    FieldError,
    device_title,
    marketing_names,
    parse_apps,
    parse_connections,
    parse_devices,
    parse_env,
    parse_simctl_devices,
    parse_team,
    sim_runtime_version,
    unquote_field,
    whole_number,
)
from core_diagnostics import (  # noqa: E402
    HostWatchdog, diagnose_run_log, load_jsonl_events as _load_jsonl_events,
    parse_nonnegative_float as _parse_nonnegative_float, read_tail_text as _read_tail_text,
    read_task_end, result_status, write_run_status,
)
def _load_core_sub(sub_name):
    if __name__ == "core":
        return __import__(sub_name)
    import importlib.util as _ilu
    _spec = _ilu.spec_from_file_location(f"{__name__}__{sub_name}", os.path.join(LAUNCH_DIR, sub_name + ".py"))
    _mod = _ilu.module_from_spec(_spec)
    _spec.loader.exec_module(_mod)
    return _mod

_core_files_mod = _load_core_sub("core_files")
_core_stub_mod = _load_core_sub("core_stub")
_core_files_mod.bind_core(globals(), "core")
_core_stub_mod.bind_core(globals(), "core")
(_collect_result_files, _local_result_fetcher, _missing_result_file, pull_device_files,
 pull_report, pull_simulator_files, result_file_errors, write_export) = (
    _core_files_mod._collect_result_files, _core_files_mod._local_result_fetcher,
    _core_files_mod._missing_result_file, _core_files_mod.pull_device_files,
    _core_files_mod.pull_report, _core_files_mod.pull_simulator_files,
    _core_files_mod.result_file_errors, _core_files_mod.write_export,
)
(_build_stub_ok_or_other, _with_usable, app_pids, devicectl_json, install_app_ipa,
 launch_app, probe_stub, release_port, start_command_forward, stub_answers,
 stub_capabilities, stub_message, stub_owner, stub_preflight, stub_rpc, terminate_app) = (
    _core_stub_mod._build_stub_ok_or_other, _core_stub_mod._with_usable, _core_stub_mod.app_pids,
    _core_stub_mod.devicectl_json, _core_stub_mod.install_app_ipa, _core_stub_mod.launch_app,
    _core_stub_mod.probe_stub, _core_stub_mod.release_port, _core_stub_mod.start_command_forward,
    _core_stub_mod.stub_answers, _core_stub_mod.stub_capabilities, _core_stub_mod.stub_message,
    _core_stub_mod.stub_owner, _core_stub_mod.stub_preflight, _core_stub_mod.stub_rpc,
    _core_stub_mod.terminate_app,
)
