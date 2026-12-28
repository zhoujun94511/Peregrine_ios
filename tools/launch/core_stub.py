"""Stub RPC, app launch/termination, command forwarding, and preflight helpers extracted from tools/launch/core.py."""
import json
import os
import pathlib
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

STUB_WAIT = 8


_CORE_MOD = None


class _NsProxy:
    def __init__(self, ns):
        self._ns = ns

    def __getattr__(self, name):
        try:
            return self._ns[name]
        except KeyError as exc:
            raise AttributeError(name) from exc


def bind_core(ns, mod_name="core"):
    global _CORE_MOD
    if mod_name == "core" or _CORE_MOD is None:
        _CORE_MOD = _NsProxy(ns)


def _core():
    if _CORE_MOD is not None:
        return _CORE_MOD
    import core
    return core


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
    if _core().is_simulator(udid):
        _core().run_command(["xcrun", "simctl", "terminate", udid, bundle_id], 15)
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
    if _core().backend() == "goios":
        _core().ensure_tunnel(udid)
        options = ["--env=%s=%s" % pair for pair in environment.items()]
        try:
            launch = ["launch", bundle_id, "--kill-existing", *_core().tunnel_info_args()]
            _core().go_ios_run(launch + options, 60, udid)
        except RuntimeError as exc:
            raise RuntimeError("启动 %s 失败：%s" % (bundle_id, exc)) from exc
        return
    command = ["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing"]
    if environment:
        command += ["--environment-variables", json.dumps(environment)]
    code, output, error = _core().run_command(command + [bundle_id], 60)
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
    if _core().is_simulator(udid):
        code, output, error = _core().run_command(["xcrun", "simctl", "install", udid, str(target)], 180)
        if code != 0:
            lines = (error or output or "simctl install exited %d" % code).strip().splitlines()
            raise RuntimeError("模拟器安装 %s 失败：%s" % (target.name, lines[-1] if lines else ""))
        return str(target)
    if _core().backend() == "goios":
        _core().go_ios_run(["install", "--path=%s" % target, "--udid=%s" % udid], 180)
        return str(target)
    code, output, error = _core().run_command(["xcrun", "devicectl", "device", "install", "app", "--device", udid, str(target)], 180)
    if code != 0:
        lines = (error or output or "devicectl install exited %d" % code).strip().splitlines()
        raise RuntimeError("真机安装 %s 失败：%s" % (target.name, lines[-1] if lines else ""))
    return str(target)


def devicectl_json(args, timeout):
    payload = {}
    with tempfile.TemporaryDirectory() as folder:
        result_path = str(pathlib.Path(folder) / "result.json")
        code, output, error = _core().run_command(["xcrun", "devicectl"] + args + ["--json-output", result_path], timeout)
        if code != 0 or not os.path.exists(result_path):
            lines = (error or output or "devicectl exited %d" % code).strip().splitlines()
            raise RuntimeError(lines[-1] if lines else "devicectl exited %d" % code)
        with open(result_path, encoding="utf-8") as handle:
            payload = json.load(handle).get("result") or {}
    return payload


def app_pids(udid, bundle_id):
    apps = _core().devicectl_json(["device", "info", "apps", "--device", udid, "--bundle-id", bundle_id], 30).get("apps") or []
    urls = [app["url"] for app in apps if app.get("url")]
    if not urls:
        return []
    processes = _core().devicectl_json(["device", "info", "processes", "--device", udid], 30).get("runningProcesses") or []
    return [
        process["processIdentifier"]
        for process in processes
        if any((process.get("executable") or "").startswith(url) for url in urls)
    ]


def terminate_app(udid, bundle_id):
    if _core().is_simulator(udid):
        code, output, error = _core().run_command(["xcrun", "simctl", "terminate", udid, bundle_id], 30)
        if code != 0:
            lines = (error or output or "simctl terminate exited %d" % code).strip().splitlines()
            raise RuntimeError("结束 %s 失败：%s" % (bundle_id, lines[-1] if lines else ""))
        return
    if _core().backend() == "goios":
        _core().ensure_tunnel(udid)
        try:
            kill = ["kill", bundle_id, *_core().tunnel_info_args()]
            _core().go_ios_run(kill, 30, udid)
        except RuntimeError as exc:
            raise RuntimeError("结束 %s 失败：%s" % (bundle_id, exc)) from exc
        return
    pids = _core().app_pids(udid, bundle_id)
    if not pids:
        raise RuntimeError("没有找到 %s 的进程" % bundle_id)
    for pid in pids:
        code, output, error = _core().run_command(
            ["xcrun", "devicectl", "device", "process", "terminate", "--device", udid, "--pid", str(pid)], 30
        )
        if code != 0:
            lines = (error or output or "devicectl exited %d" % code).strip().splitlines()
            raise RuntimeError("结束 %s 失败：%s" % (bundle_id, lines[-1] if lines else ""))


def release_port(udid, owner, local_port):
    """Terminates the app holding the stub port; returns an error text, or "" once the port is free."""
    try:
        _core().terminate_app(udid, owner)
    except (RuntimeError, subprocess.TimeoutExpired, ValueError) as exc:
        return str(exc)
    deadline = time.time() + 3
    while time.time() < deadline:
        if not _core().stub_answers(local_port):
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
    if _core().is_simulator(udid):
        return None, int(device_port)
    local = _core().free_port()
    if _core().backend() == "goios":
        command = [_core().go_ios(), "forward", str(local), str(device_port), "--udid=%s" % udid]
        missing = "没有找到 go-ios"
    else:
        _, connection_text, _ = _core().run_command(["idevice_id", "-l", "-n"], 15)
        network = _core().parse_connections(connection_text).get(udid) == "Network"
        command = ["iproxy", "-u", udid] + (["-n"] if network else []) + ["%d:%d" % (local, int(device_port))]
        missing = "没有 iproxy，先安装 libimobiledevice"
    try:
        proc = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError as exc:
        raise RuntimeError(missing) from exc
    return proc, local


def probe_stub(udid, bundle_id, port):
    """Probe the stub over usbmux (device) or direct localhost (simulator) with single-launch fast path."""
    sim = _core().is_simulator(udid)
    proxy = None
    if sim:
        local = int(port)
    else:
        local = _core().free_port()
        if _core().backend() == "goios":
            command = [_core().go_ios(), "forward", str(local), str(port), "--udid=%s" % udid]
            missing = "没有找到 go-ios"
        else:
            _, connection_text, _ = _core().run_command(["idevice_id", "-l", "-n"], 15)
            network = _core().parse_connections(connection_text).get(udid) == "Network"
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
        if _core().stub_answers(local):
            owner_info = _core().stub_owner(local)
            owner = owner_info.get("bundle_id") or ""
            if owner == bundle_id:
                check = _build_stub_ok_or_other(owner_info, bundle_id)
                ready = True
            else:
                failure = _core().release_port(udid, owner, local) if owner else "占用方未知"
                if failure:
                    check = {"state": "other", "owner": owner, "closeError": failure, "usable": False}
                    ready = True
                else:
                    closed = owner
        if not ready:
            # Port is free: launch target ONCE with stubPort set.
            _core().launch_app(udid, bundle_id, {"stubPort": str(port)})
            deadline = time.time() + getattr(_core(), "STUB_WAIT", STUB_WAIT)
            alive = False
            while time.time() < deadline:
                if _core().stub_answers(local):
                    alive = True
                    break
                time.sleep(0.2)
            if not alive:
                check = {"state": "none", "usable": False}
            else:
                check = _build_stub_ok_or_other(_core().stub_owner(local), bundle_id)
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
        check = _core().probe_stub(udid, bundle_id, port)
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        return port, "stub check skipped: %s；交给 Runner 自行探测\n" % exc
    if check["state"] == "ok":
        closed = " closed %s" % check["closed"] if check.get("closed") else ""
        return port, "stub check success %s port %d%s\n" % (bundle_id, port, closed)
    if check["usable"]:
        return port, "stub check %s: %s\n" % (check["state"], check["message"])
    return 0, "stub check %s: %s；本轮不用插桩，改用截图\n" % (check["state"], check["message"])
