#!/usr/bin/env python3
"""Command-line counterpart of the launch page: list devices and apps, run, collect, and export."""

import argparse
import json
import os
import pathlib
import selectors
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True

from core import (  # noqa: E402
    BACKENDS,
    COLLECT_TIMEOUT,
    DURATION_MAX,
    IOS_DIR,
    ROUNDS_DIR,
    RUN_DIR,
    SHOTS_MODES,
    STAMP_RE,
    THROTTLE_MAX,
    WATCHDOG_TIMEOUT_EXIT,
    FieldError,
    HostWatchdog,
    backend,
    check_paths,
    collect_command,
    diagnose_run_log,
    install_commands,
    is_simulator,
    keep_runs_count,
    install_app_ipa,
    list_apps,
    list_devices,
    list_runs,
    new_stamp,
    observation_trace_requested,
    parse_env,
    probe_stub,
    prune_runs,
    pull_device_files,
    pull_report,
    read_task_end,
    result_file_errors,
    result_status,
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
from perf import HostPerf, perf_report_line, pymobiledevice3  # noqa: E402


class CliError(RuntimeError):
    pass


def resolve_udid(udid):
    if udid:
        return udid
    devices = list_devices()
    if len(devices) == 1:
        return devices[0]["udid"]
    if not devices:
        raise CliError("没有找到已连接的 iPhone" if backend() == "goios" else "没有找到已连接的 iPhone 或已启动的模拟器")
    names = "\n".join("  %s  %s" % (device["udid"], device["label"]) for device in devices)
    raise CliError("连接了多台设备，用 --udid 指定其中一台：\n%s" % names)


def check_installed(udid, bundle_id):
    try:
        apps = list_apps(udid)
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        raise CliError("这台设备暂时读不到应用：%s" % exc) from exc
    for app in apps:
        if app.get("bundleId") == bundle_id:
            return app
    raise CliError("这台设备上没有 %s" % bundle_id)


def _terminate_child_group(proc):
    if proc is None or proc.poll() is not None:
        return
    if os.name == "nt":
        steps = (lambda: proc.send_signal(signal.CTRL_BREAK_EVENT), proc.terminate, proc.kill)
    else:
        steps = tuple((lambda sig=sig: os.killpg(proc.pid, sig)) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGKILL))
    for step in steps:
        try:
            step()
        except (ProcessLookupError, OSError):
            break
        try:
            proc.wait(timeout=3)
            break
        except subprocess.TimeoutExpired:
            continue


def stream(command, environment, log_path, preface="", watchdog=None):
    proc, master = spawn_output(command, environment, IOS_DIR, True)
    interrupted = False
    watchdog_reason = ""
    output = RunOutput()
    prev_handlers = {}

    def _on_sigterm(_signum, _frame):
        raise KeyboardInterrupt

    for name in ("SIGTERM", "SIGBREAK"):
        signum = getattr(signal, name, None)
        if signum is None:
            continue
        try:
            prev_handlers[signum] = signal.signal(signum, _on_sigterm)
        except (ValueError, OSError):
            pass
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
        with open(log_path, "w", encoding="utf-8", errors="replace", newline="\n") as handle:
            handle.write(preface)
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
                                note = "\nhost watchdog timeout: %s\n" % reason
                                sys.stdout.write(note)
                                sys.stdout.flush()
                                handle.write(note)
                                _terminate_child_group(proc)
                                break
                            if proc.poll() is not None:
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
                    sys.stdout.write(text)
                    sys.stdout.flush()
                    handle.write(text)
                    if watchdog is not None:
                        reason = watchdog.check()
                        if reason:
                            watchdog_reason = reason
                            note = "\nhost watchdog timeout: %s\n" % reason
                            sys.stdout.write(note)
                            sys.stdout.flush()
                            handle.write(note)
                            _terminate_child_group(proc)
                            break
            except KeyboardInterrupt:
                interrupted = True
                _terminate_child_group(proc)
            text = output.finish()
            sys.stdout.write(text)
            handle.write(text)
    except KeyboardInterrupt:
        interrupted = True
        _terminate_child_group(proc)
    finally:
        if selector is not None:
            try:
                selector.close()
            except OSError:
                pass
        try:
            os.close(master)
        except OSError:
            pass
        for signum, prev in prev_handlers.items():
            if prev is None:
                continue
            try:
                signal.signal(signum, prev)
            except (ValueError, OSError):
                pass
    while True:
        try:
            code = proc.wait()
            break
        except KeyboardInterrupt:
            interrupted = True
            _terminate_child_group(proc)
    if watchdog_reason:
        return WATCHDOG_TIMEOUT_EXIT
    if interrupted:
        print("\nrun interrupted", flush=True)
    return code


def append_log(log_path, text):
    sys.stdout.write(text)
    sys.stdout.flush()
    with open(log_path, "a", encoding="utf-8", errors="replace") as handle:
        handle.write(text)


def collect(udid, bundle_id, since, paths, until=None, dsym_path=None):
    # Freeze before any pull/settle work can observe a later device task.
    until = str(time.time()) if until is None else until
    errors = []
    paths["task_end"] = {}
    events_file = os.path.join(paths["device"], "peregrine-events.jsonl")
    try:
        requested = {"trace_requested": True} if paths.get("trace_requested") else {}
        copied, missing = pull_device_files(udid, bundle_id, paths["device"], **requested)
        line = pull_report(copied, missing)
        errors.extend(result_file_errors(copied, paths.get("shots", "off")))
        if "peregrine-events.jsonl" in copied:
            paths["task_end"] = read_task_end(events_file, bundle_id, since, until)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
        line = "device files failed: %s\n" % exc
        errors.append(line.strip())
    append_log(paths["log"], "\n" + line)
    if is_simulator(udid):
        append_log(paths["log"], "crash collect skipped: 模拟器不拉取系统崩溃日志\n")
        return errors
    append_log(paths["log"], "crash collect start\n")
    command = collect_command(udid, bundle_id, since, paths["log"], paths["crash"],
                              events_path=os.path.join(paths["device"], "peregrine-events.jsonl"),
                              until=until, dsym_path=dsym_path)
    try:
        completed = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=COLLECT_TIMEOUT, check=False)
        output = completed.stdout
        if completed.returncode != 0:
            errors.append("crash collect failed: exit %s" % completed.returncode)
    except (OSError, subprocess.TimeoutExpired) as exc:
        output = "crash collect failed: %s\n" % exc
        errors.append(output.strip())
    append_log(paths["log"], output if output.endswith("\n") else output + "\n")
    return errors


def export_run(stamp, out):
    archive = out if isinstance(out, str) and out else os.path.join(RUN_DIR, "peregrine-run-%s.zip" % stamp)
    if os.path.isdir(archive):
        archive = os.path.join(archive, "peregrine-run-%s.zip" % stamp)
    with open(archive, "wb") as handle:
        write_export(stamp, handle)
    print("export success %s" % pathlib.Path(archive).absolute(), flush=True)


def cmd_devices(_args):
    devices = list_devices()
    if not devices:
        print("没有找到已连接的 iPhone" if backend() == "goios" else "没有找到已连接的 iPhone 或已启动的模拟器")
        return 1
    for device in devices:
        print("%s  %-8s %s" % (device["udid"], device["link"] or "-", device["name"]))
    return 0


def cmd_apps(args):
    udid = resolve_udid(args.udid)
    for app in list_apps(udid):
        print("%-50s %-12s %s" % (app["bundleId"], app["version"] or "-", app["name"]))
    return 0


def cmd_run(args):
    udid = resolve_udid(args.udid)
    duration = whole_number(args.duration, "duration", 1, DURATION_MAX, "--duration ")
    throttle = whole_number(args.throttle, "throttle", 1, THROTTLE_MAX, "--throttle ")
    dataport = whole_number(args.dataport, "dataport", 0, 65535, "--dataport ")
    extra = parse_env(args.env)
    seeds_arg = getattr(args, "seeds", None)
    if seeds_arg:
        seed_path = pathlib.Path(seeds_arg)
        if seed_path.is_file():
            raw_lines = seed_path.read_text(encoding="utf-8", errors="ignore").splitlines()
            seed_items = [ln.strip() for ln in raw_lines if ln.strip() and not ln.strip().startswith("#")]
        else:
            seed_items = [p.strip() for p in seeds_arg.replace("\n", ",").split(",") if p.strip()]
        if seed_items:
            extra["PEREGRINE_SEED_URLS"] = "\n".join(seed_items[:64])
    seed_interval = getattr(args, "seed_interval", None)
    if seed_interval:
        extra["PEREGRINE_SEED_INTERVAL"] = str(whole_number(seed_interval, "seed-interval", 15, 3600, "--seed-interval "))
    login_pause = getattr(args, "pause_for_login", None)
    if login_pause:
        extra["PEREGRINE_LOGIN_PAUSE_SECONDS"] = str(whole_number(login_pause, "pause-for-login", 0, 180, "--pause-for-login "))
        extra.setdefault("PEREGRINE_COMMAND_PORT", "8100")
    if getattr(args, "net_watch", False):
        extra["PEREGRINE_STUB_NET_WATCH"] = "1"
    lifecycle_stress = getattr(args, "lifecycle_stress", None)
    if lifecycle_stress:
        extra["PEREGRINE_LIFECYCLE_STRESS_INTERVAL"] = str(whole_number(lifecycle_stress, "lifecycle-stress", 0, 600, "--lifecycle-stress "))
    pre_steps_arg = getattr(args, "pre_steps", None)
    if pre_steps_arg:
        import pre_steps as _pre_steps
        extra["PEREGRINE_REPLAY_CASES_JSON"] = _pre_steps.encode_runner_cases_env(
            pre_steps_arg,
            existing_json=extra.get("PEREGRINE_REPLAY_CASES_JSON", ""),
        )
    keep = keep_runs_count(args.keep)
    ipa_arg = getattr(args, "ipa", None)
    if ipa_arg:
        installed_path = install_app_ipa(udid, ipa_arg)
        print("ipa installed %s" % installed_path, flush=True)
    app_info = check_installed(udid, args.bundle_id) or {}
    app_name = str(app_info.get("name") or "").strip()
    if app_name == args.bundle_id:
        app_name = ""
    if "PEREGRINE_APP_VERSION" not in extra and app_info.get("version"):
        extra["PEREGRINE_APP_VERSION"] = str(app_info["version"])
    port, preface = dataport, ""
    if not args.no_stub_check:
        port, preface = stub_preflight(udid, args.bundle_id, dataport)
        sys.stdout.write(preface)
    team = args.team or signing_team()
    os.makedirs(RUN_DIR, exist_ok=True)
    pruned = prune_runs(keep - 1, allow_zero=True) if keep > 0 else 0
    if pruned > 0:
        print("runs pruned %d keep %d" % (pruned, keep), flush=True)
    stamp = new_stamp(reserve_kind="run")
    paths = run_paths(stamp)
    print("run %s log %s" % (stamp, paths["log"]), flush=True)
    since = str(time.time())
    command = test_command(udid, "explore", paths["xcresult"], team)
    host_perf = None
    if args.perf and is_simulator(udid):
        line = "perf host skipped: 模拟器没有 Instruments 通道\n"
        sys.stdout.write(line)
        preface += line
    elif args.perf:
        try:
            host_perf = HostPerf(udid, args.bundle_id, pymobiledevice3())
            host_perf.prepare()
            host_perf.start(paths["device"])
            line = "perf host start %s\n" % host_perf.name
        except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
            if host_perf is not None:
                host_perf.stop()
            host_perf = None
            line = "perf host skipped: %s\n" % exc
        sys.stdout.write(line)
        preface += line
    environment = test_environment(args.bundle_id, duration, throttle, port, extra, args.shots, args.perf)
    trace_requested = observation_trace_requested(environment)
    watchdog = HostWatchdog.from_environment(environment, duration_minutes=duration)
    resume_proc = None
    resume_created = False
    resume_file = os.path.join(RUN_DIR, "login-resume.json")
    if login_pause and int(login_pause) > 0:
        # Let the Web UI "已登录放行" button reach the Runner's on-device command port.
        try:
            import core as _core
            import fsutil as _fsutil
            resume_proc, resume_local = _core.start_command_forward(udid, int(extra.get("PEREGRINE_COMMAND_PORT") or 8100))
            _fsutil.atomic_write_text(resume_file, json.dumps({"local_port": resume_local, "udid": udid, "ts": time.time()}))
            resume_created = True
        except (OSError, RuntimeError, ValueError) as exc:
            preface += "login resume channel unavailable: %s\n" % exc
    try:
        code = stream(command, environment, paths["log"], preface, watchdog)
    finally:
        until = str(time.time())
        if resume_proc is not None:
            resume_proc.terminate()
            try:
                resume_proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                resume_proc.kill()
                resume_proc.wait(timeout=2)
        if resume_created:
            try:
                os.remove(resume_file)
            except OSError:
                pass
        if host_perf is not None:
            host_perf.stop()
    if host_perf is not None:
        append_log(paths["log"], host_perf.line() + "\n")
    errors = []
    collected = dict(paths, shots=args.shots, trace_requested=trace_requested)
    if not args.no_collect:
        errors = collect(udid, args.bundle_id, since, collected, until=until,
                         dsym_path=getattr(args, "dsym", None))
    else:
        append_log(paths["log"], "evidence skipped: --no-collect requested\n")
    if args.perf:
        append_log(paths["log"], perf_report_line(paths["device"]) + "\n")
    evidence = "skipped" if args.no_collect else "incomplete" if errors else "complete"
    terminal = collected.get("task_end")
    events_path = os.path.join(paths["device"], "peregrine-events.jsonl")
    diagnostics = diagnose_run_log(paths["log"], events_path=events_path, test_exit_code=code)
    status = result_status(code, evidence, errors, task_end=terminal, diagnostics=diagnostics)
    status["bundle_id"] = args.bundle_id
    if app_name:
        status["app_name"] = app_name
    code = status["exit_code"]
    if diagnostics.get("blocker"):
        append_log(paths["log"], "host blocker %s: %s\n" % (diagnostics["blocker"], diagnostics.get("blocker_message", "")))
    if diagnostics.get("over_budget_actions"):
        append_log(paths["log"], "host inflight actions over budget: %d\n" % diagnostics["over_budget_actions"])
    stub_diag = diagnostics.get("stub_diagnostics")
    if isinstance(stub_diag, dict) and stub_diag.get("observations"):
        rate = "%.0f%%" % (stub_diag["hit_test_rate"] * 100) if stub_diag.get("hit_test_rate") is not None else "n/a"
        append_log(paths["log"], "stub diagnostics: observations=%d truncated=%d hit_test_rate=%s\n" % (
            stub_diag["observations"], stub_diag.get("truncated", 0), rate))
    append_log(paths["log"], "evidence %s%s\n" % (evidence, (": " + "; ".join(errors)) if errors else ""))
    try:
        write_run_status(paths["log"], status)
    except OSError as exc:
        errors.append("run status write failed: %s" % exc)
        status = result_status(status["test_exit_code"], "incomplete", errors, task_end=terminal, diagnostics=diagnostics)
        code = status["exit_code"]
        append_log(paths["log"], "evidence incomplete: %s\n" % errors[-1])
    if terminal:
        append_log(paths["log"], "outcome %s task_end_result %s end_reason %s\n" % (
            status["outcome"], status["task_end_result"], status["end_reason"]))
    if args.export is not None:
        export_run(stamp, args.export)
    elif args.shots != "off" and not args.no_collect:
        export_run(stamp, "")
    print("run %s exit %d" % (stamp, code), flush=True)
    return code


def cmd_check(args):
    udid = resolve_udid(args.udid)
    dataport = whole_number(args.dataport, "dataport", 0, 65535, "--dataport ")
    extra = parse_env(args.env)
    if dataport > 0 and not args.bundle_id:
        raise CliError("检查插桩时需要同时给 --bundle-id")
    team = args.team or signing_team()
    os.makedirs(RUN_DIR, exist_ok=True)
    stamp = new_stamp()
    paths = check_paths(stamp)
    print("check %s log %s" % (stamp, paths["log"]), flush=True)
    command = test_command(udid, "check", paths["xcresult"], team)
    code = stream(command, test_environment(args.bundle_id, 0, 0, dataport, extra), paths["log"])
    print("check %s exit %d" % (stamp, code), flush=True)
    return code


def cmd_install(args):
    if backend() != "xcode":
        raise CliError("install 需要在装有 Xcode 的 Mac 上执行")
    udid = resolve_udid(args.udid)
    if is_simulator(udid):
        raise CliError("install 只把 Runner 装到真机，供其他电脑经 go-ios 运行")
    team = args.team or signing_team()
    os.makedirs(RUN_DIR, exist_ok=True)
    log_path = os.path.join(RUN_DIR, "install-%s.log" % new_stamp())
    build, install = install_commands(udid, team)
    code = stream(build, os.environ.copy(), log_path)
    if code != 0:
        print("install build failed exit %d, log %s" % (code, log_path), flush=True)
        return code
    completed = subprocess.run(install, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False)
    append_log(log_path, completed.stdout)
    if completed.returncode != 0:
        print("install failed exit %d, log %s" % (completed.returncode, log_path), flush=True)
        return completed.returncode
    print("install success %s" % udid, flush=True)
    return 0


def cmd_stub(args):
    udid = resolve_udid(args.udid)
    dataport = whole_number(args.dataport, "dataport", 1, 65535, "--dataport ")
    check_installed(udid, args.bundle_id)
    check = probe_stub(udid, args.bundle_id, dataport)
    print("stub check %s: %s" % (check["state"], check["message"]))
    caps = check.get("capabilities")
    if isinstance(caps, dict) and caps:
        enabled = [key for key, value in caps.items() if value is True]
        proto = caps.get("protocol_version")
        parts = (["protocol=v%s" % proto] if proto else []) + enabled
        if parts:
            print("stub capabilities: %s" % ", ".join(parts))
    return 0 if check["usable"] else 1


def cmd_pull(args):
    udid = resolve_udid(args.udid)
    out = pathlib.Path(args.out) if isinstance(args.out, str) and args.out else pathlib.Path(RUN_DIR) / ("pull-%s" % new_stamp())
    requested = {"trace_requested": True} if observation_trace_requested() else {}
    copied, missing = pull_device_files(udid, args.bundle_id, str(out), args.previous, **requested)
    print(pull_report(copied, missing), end="")
    print("device files written %s" % out.absolute())
    return 0


def cmd_runs(_args):
    stamps = list_runs()
    if not stamps:
        print("还没有运行记录")
        return 0
    for stamp in stamps:
        paths = run_paths(stamp)
        parts = [name for name, path in paths.items() if os.path.exists(path)]
        print("%s  %s" % (stamp, " ".join(parts)))
    return 0


def cmd_export(args):
    stamps = list_runs()
    stamp = args.run or (stamps[-1] if stamps else "")
    if not stamp:
        raise CliError("还没有可导出的运行记录")
    if not STAMP_RE.match(stamp) or stamp not in stamps:
        raise CliError("没有这一轮：%s，用 runs 查看已有记录" % stamp)
    export_run(stamp, args.out)
    return 0


def build_parser():
    parser = argparse.ArgumentParser(prog="cli.py", description="Peregrine 命令行：列设备与应用、跑探索、拉结果、导出。")
    parser.add_argument(
        "--backend",
        choices=BACKENDS,
        help="xcode 经 Xcode 编译并运行；goios 经 go-ios 驱动手机上已安装的 Runner。默认 Mac 上有 Xcode 时用 xcode，否则用 goios",
    )
    commands = parser.add_subparsers(dest="command", required=True)

    install = commands.add_parser("install", help="在 Mac 上编译 Runner 并安装到手机，供其他电脑经 go-ios 运行")
    install.add_argument("--udid", help="设备 UDID；只连一台时可省略")
    install.add_argument("--team", help="开发团队；默认取 DEVELOPMENT_TEAM 或本机 Apple Development 证书")

    commands.add_parser("devices", help="列出已连接的 iPhone")

    apps = commands.add_parser("apps", help="列出设备上的应用")
    apps.add_argument("--udid", help="设备 UDID；只连一台时可省略")

    run = commands.add_parser("run", help="跑一轮探索，结束后拉回设备结果并收集崩溃")
    run.add_argument("--bundle-id", required=True, help="被测应用的 Bundle ID")
    run.add_argument("--udid", help="设备 UDID；只连一台时可省略")
    run.add_argument("--duration", default="1", help="时长，分钟，默认 1")
    run.add_argument("--throttle", default="300", help="节流，毫秒，默认 300")
    run.add_argument("--dataport", default="0", help="插桩数据端口，0 表示不用插桩")
    run.add_argument("--team", help="开发团队；默认取 DEVELOPMENT_TEAM 或本机 Apple Development 证书")
    run.add_argument("--env", action="append", metavar="KEY=VALUE", help="额外传给 Runner 的环境变量，可重复")
    run.add_argument("--no-stub-check", action="store_true", help="跳过开跑前的插桩检测，端口原样交给 Runner")
    run.add_argument("--no-collect", action="store_true", help="结束后不拉设备结果、不收集崩溃")
    run.add_argument("--export", nargs="?", const="", metavar="PATH", help="结束后打包成 zip；不给路径时写到 .local/rounds/")
    run.add_argument("--shots", choices=SHOTS_MODES, default="off", help="每步存截图并标出候选块和点击目标：change 只存画面变化的步骤，all 每步都存；开启后结束时自动打包")
    run.add_argument("--perf", action="store_true", help="采集被测应用的资源数据：电脑端每秒采一次内存、CPU、线程数、磁盘读写、文件与端口数、唤醒次数和屏幕帧率，并记录前后台切换；插桩模式下另外每步读一次内存、CPU、主线程卡顿、内存警告和设备温度")
    run.add_argument("--keep", help="开跑前清理 .local/rounds，只保留最近几轮（含本轮），默认 20，0 表示不清理")
    run.add_argument("--ipa", help="开跑前自动安装指定 .ipa 或 .app 到目标设备")
    run.add_argument("--seeds", help="深链接/URL Scheme 种子文件路径（每行一条，支持 # 注释）或逗号分隔列表，周期性注入深页探索")
    run.add_argument("--seed-interval", default=None, help="相邻种子深链接触发间隔秒数（15-3600，默认 90）")
    run.add_argument("--pause-for-login", default=None, help="可选：开跑前预留人工登录窗口秒数（0-180，默认 0 关闭；超时自动继续不卡流程）")
    run.add_argument("--net-watch", action="store_true", help="可选：开启 Stub 只读脱敏网络异常监控（4xx/5xx/慢请求 >=3s，默认关闭）")
    run.add_argument("--dsym", "--dsym-dir", dest="dsym", default=None, help="可选：.dSYM 包或目录路径，拉取崩溃后自动用 xcrun atos 符号化（也支持 PEREGRINE_DSYM_DIR 环境变量）")
    run.add_argument("--lifecycle-stress", default=None, help="可选：前后台切换压测间隔秒数（30-600，默认 0 关闭；周期性退后台 3s 再回前台炸出生命周期崩溃/白屏）")
    run.add_argument("--pre-steps", default=None, help="可选：开跑前自动执行的声明式前置业务步骤 JSON 文件（如登录/选相册图进入核心链路），执行完毕后自动交由探索引擎接管")

    check = commands.add_parser("check", help="通信检查 testPingNetwork")
    check.add_argument("--udid", help="设备 UDID；只连一台时可省略")
    check.add_argument("--bundle-id", help="同时检查插桩时的被测应用")
    check.add_argument("--dataport", default="0", help="插桩数据端口")
    check.add_argument("--team", help="开发团队")
    check.add_argument("--env", action="append", metavar="KEY=VALUE", help="额外传给 Runner 的环境变量，可重复")

    stub = commands.add_parser("stub", help="检测被测应用是否接入插桩并在数据端口应答")
    stub.add_argument("--bundle-id", required=True, help="被测应用的 Bundle ID")
    stub.add_argument("--dataport", required=True, help="插桩数据端口")
    stub.add_argument("--udid", help="设备 UDID；只连一台时可省略")

    pull = commands.add_parser("pull", help="从设备拉回 Runner 的结果文件")
    pull.add_argument("--udid", help="设备 UDID；只连一台时可省略")
    pull.add_argument("--bundle-id", help="同时拉回该应用的跨轮复用文件")
    pull.add_argument("--out", help="输出目录，默认 .local/rounds/pull-<时间>")
    pull.add_argument("--previous", action="store_true", help="拉回上一轮的结果；新一轮开始时会把上一轮挪到备份目录")

    commands.add_parser("runs", help="列出 .local/rounds/ 里的运行记录")

    export = commands.add_parser("export", help="把一轮结果打包成 zip")
    export.add_argument("--run", help="运行时间戳，如 20261021-174725；默认最近一轮")
    export.add_argument("--out", help="zip 路径或目录，默认 .local/rounds/peregrine-run-<时间>.zip")

    suite = commands.add_parser("suite", help="多应用真机回归套件（透传给 suite_runner.py）")
    suite.add_argument("suite_args", nargs=argparse.REMAINDER, help="传给 suite_runner.py 的参数")

    replay = commands.add_parser("replay", help="根据 repro-cases.json 一键回放复现异常操作路径")
    replay.add_argument("cases_file", help="repro_report.py 导出的 repro-cases.json 路径")
    replay.add_argument("--bundle-id", help="覆盖回放目标 Bundle ID（默认读 repro-cases.json）")
    replay.add_argument("--udid", help="设备 UDID；只连一台时可省略")
    replay.add_argument("--duration", default="2", help="回放时长，分钟，默认 2")
    replay.add_argument("--throttle", default="300", help="操作间隔，毫秒，默认 300")
    replay.add_argument("--dataport", default="0", help="插桩数据端口")
    replay.add_argument("--team", help="开发团队")
    replay.add_argument("--env", action="append", metavar="KEY=VALUE", help="额外环境变量")
    replay.add_argument("--step-gap", default="2", help="回放动作间隔秒数，默认 2")
    replay.add_argument("--minimize", action="store_true", help="使用 BFS 状态环路剪枝压缩回放步骤")
    replay.add_argument("--dry-run", action="store_true", help="仅打印回放计划，不实际启动真机")

    doctor = commands.add_parser("doctor", help="一键检查 Xcode、签名、真机连接、内置视觉模型与 Python 依赖")
    doctor.add_argument("--json", action="store_true", help="以 JSON 格式输出体检结果")

    diff = commands.add_parser("diff", help="对比两轮运行的同页面 UI 视觉差异，输出红框高亮 HTML 报告")
    diff.add_argument("before_run", help="基线运行目录（run-*）")
    diff.add_argument("after_run", help="对比运行目录（run-*）")
    diff.add_argument("--threshold", type=float, default=2.0, help="标记页面变化的像素差异阈值百分比，默认 2.0")
    diff.add_argument("--out", default="", help="输出 HTML 路径，默认写入 after_run/visual-diff.html")

    memory = commands.add_parser("memory", help="诊断被测应用内存曲线：泄漏 / 台阶 / 锯齿(正常缓存) / 平稳")
    memory.add_argument("runs", nargs="+", help="run 目录（可写 run-ID，默认在 .local/rounds 下查找）")

    trend = commands.add_parser("trend", help="生成跨轮次性能/吞吐/内存趋势看板 HTML 与告警")
    trend.add_argument("--rounds-dir", default=ROUNDS_DIR, help="运行记录目录，默认 .local/rounds")
    trend.add_argument("--limit", type=int, default=20, help="每个应用最多统计最近多少轮，默认 20")
    trend.add_argument("--out", default="", help="输出 HTML 路径，默认 .local/rounds/trend-report.html")
    trend.add_argument("--json", action="store_true", help="同时以 JSON 输出趋势摘要与告警")

    report = commands.add_parser("report", help="为指定运行生成复现报告 HTML、repro-cases.json 与 Bug 单 Markdown")
    report.add_argument("round_dir", help="运行目录路径（run-*）")
    report.add_argument("--window", type=int, default=15, help="异常前回溯步数，默认 15")
    report.add_argument("--issue-stdout", action="store_true", help="同时向标准输出打印一键可粘贴 Bug 单 Markdown")

    ledger = commands.add_parser("ledger", help="查看或更新跨轮缺陷指纹台账（open / fixed / resolved / ignored）")
    ledger.add_argument("--ledger-path", default="", help="台账 JSON 路径，默认 .local/rounds/defect-ledger.json")
    ledger.add_argument("--status", choices=("all", "open", "fixed", "resolved", "ignored"), default="all", help="按状态筛选")
    ledger.add_argument("--set-status", nargs=2, metavar=("SIGNATURE", "STATUS"), help="修改指定缺陷指纹的状态为 open / fixed / resolved / ignored")
    ledger.add_argument("--json", action="store_true", help="以 JSON 格式输出台账")

    vlm_cmd = commands.add_parser("vlm-audit", help="可选：用多模态 VLM 离线抽帧巡检指定轮次的语义 UI 缺陷（截断/重叠/裂图/占位符）")
    vlm_cmd.add_argument("round_dir", help="运行目录路径（run-*）")
    vlm_cmd.add_argument("--max-frames", type=int, default=12, help="最多抽检去重帧数，默认 12")
    vlm_cmd.add_argument("--provider", default="", help="可选：openai / gemini / auto")
    vlm_cmd.add_argument("--model", default="", help="可选：覆盖默认 VLM 模型名")
    vlm_cmd.add_argument("--base-url", default="", help="可选：OpenAI 兼容接口地址")
    vlm_cmd.add_argument("--no-write", action="store_true", help="仅打印结果，不写入 vlm-ui-defects.json")
    return parser


def run_doctor_checks():
    """Run local environment readiness checks and return structured status items."""
    import importlib.util
    import shutil
    from perf import installed_pymobiledevice3

    checks = []

    def _add(name, status, detail):
        checks.append({"name": name, "status": status, "detail": detail})

    xcode_bin = shutil.which("xcodebuild")
    if xcode_bin:
        _add("xcodebuild", "PASS", xcode_bin)
    else:
        _add("xcodebuild", "WARN", "未找到 xcodebuild（仅可使用 --backend goios）")

    try:
        team = signing_team()
        _add("signing_team", "PASS" if team else "WARN", team or "未检测到默认 Team，运行时需传 --team")
    except (OSError, RuntimeError, subprocess.TimeoutExpired, ValueError) as exc:
        _add("signing_team", "WARN", str(exc))

    goios_bin = shutil.which("ios")
    _add("go-ios", "PASS" if goios_bin else "WARN", goios_bin or "未安装（Xcode 后端不受影响）")

    pmd3_ok = installed_pymobiledevice3()
    _add("pymobiledevice3", "PASS" if pmd3_ok else "WARN", "已安装（支持 --perf 资源采样）" if pmd3_ok else "未安装（--perf 真机采样不可用）")

    try:
        devs = list_devices()
        if devs:
            _add("devices", "PASS", f"已连接 {len(devs)} 台：{', '.join(d['name'] for d in devs[:3])}")
        else:
            _add("devices", "WARN", "当前无已连接真机或已启动模拟器")
    except (OSError, RuntimeError, subprocess.TimeoutExpired, ValueError) as exc:
        first_line = str(exc).strip().splitlines()[0] if str(exc).strip() else type(exc).__name__
        _add("devices", "WARN", f"设备枚举异常：{first_line}")

    repo_root = pathlib.Path(__file__).resolve().parents[2]
    model_dir = repo_root / "Peregrine" / "peregrine-runner" / "resources" / "PGVisualIconDetector.mlmodelc"
    weight_file = model_dir / "model0" / "weights" / "weight.bin"
    if model_dir.is_dir() and weight_file.is_file():
        size_mb = sum(p.stat().st_size for p in model_dir.rglob("*") if p.is_file()) / (1024 * 1024)
        _add("visual_model", "PASS", f"PGVisualIconDetector.mlmodelc 就绪（{size_mb:.2f} MB）")
    else:
        _add("visual_model", "FAIL", f"缺少内置模型：{model_dir}")

    refiner_dir = repo_root / "Peregrine" / "peregrine-runner" / "resources" / "PGVisualIconRefiner.mlmodelc"
    refiner_weight = refiner_dir / "weights" / "weight.bin"
    if refiner_dir.is_dir() and refiner_weight.is_file():
        r_mb = sum(p.stat().st_size for p in refiner_dir.rglob("*") if p.is_file()) / (1024 * 1024)
        _add("visual_refiner", "PASS", f"PGVisualIconRefiner.mlmodelc 就绪（{r_mb:.2f} MB）")
    else:
        _add("visual_refiner", "WARN", f"未检测到图标精判器（可选）：{refiner_dir}")

    pil_ok = importlib.util.find_spec("PIL") is not None
    _add("python_pillow", "PASS" if pil_ok else "WARN", "已安装（支持视觉缺陷像素扫描）" if pil_ok else "未安装 Pillow")

    return checks


def cmd_doctor(args):
    checks = run_doctor_checks()
    has_fail = any(c["status"] == "FAIL" for c in checks)
    if getattr(args, "json", False):
        print(json.dumps({"ok": not has_fail, "checks": checks}, ensure_ascii=False, indent=2))
    else:
        for c in checks:
            print("[%s] %-16s %s" % (c["status"], c["name"], c["detail"]))
    return 1 if has_fail else 0


def cmd_suite(args):
    import suite_runner
    return suite_runner.main(list(args.suite_args or []))


def cmd_replay(args):
    import repro_report
    cases_path = pathlib.Path(args.cases_file)
    if not cases_path.is_file():
        raise CliError("找不到回放用例文件：%s" % cases_path)
    gap = whole_number(args.step_gap, "step-gap", 1, 60, "--step-gap ")
    payload = repro_report.build_replay_cases_config(cases_path, step_gap_seconds=gap, minimize=bool(getattr(args, "minimize", False)))
    bundle_id = args.bundle_id or payload.get("bundle_id") or ""
    if not bundle_id:
        raise CliError("repro-cases.json 缺少 bundle_id，请通过 --bundle-id 指定")
    if not payload.get("cases"):
        raise CliError("repro-cases.json 中没有可回放的步骤")
    os.makedirs(RUN_DIR, exist_ok=True)
    replay_cfg = pathlib.Path(RUN_DIR) / ("replay-config-%s.json" % new_stamp())
    replay_cfg.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("replay bundle %s steps %d config %s" % (bundle_id, len(payload["cases"]), replay_cfg), flush=True)
    if args.dry_run:
        return 0
    compact_runner_cases = json.dumps(payload.get("runner_cases") or [], ensure_ascii=False, separators=(",", ":"))
    run_args = argparse.Namespace(
        bundle_id=bundle_id,
        udid=args.udid,
        duration=args.duration,
        throttle=args.throttle,
        dataport=args.dataport,
        team=args.team,
        env=list(args.env or []) + [
            "PEREGRINE_REPLAY_CASES_PATH=%s" % replay_cfg,
            "PEREGRINE_REPLAY_CASES_JSON=%s" % compact_runner_cases,
        ],
        no_stub_check=False,
        no_collect=False,
        export=None,
        shots="change",
        perf=True,
        keep="0",
        seeds=None,
        seed_interval=None,
    )
    return cmd_run(run_args)


def cmd_diff(args):
    import visual_diff
    res = visual_diff.compare_rounds(
        pathlib.Path(args.before_run),
        pathlib.Path(args.after_run),
        threshold_pct=float(args.threshold),
        html_out=pathlib.Path(args.out) if args.out else None,
    )
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


def cmd_memory(args):
    import memory_diagnose
    dirs = []
    for r in args.runs:
        p = pathlib.Path(r)
        dirs.append(str(p if p.is_dir() else pathlib.Path(ROUNDS_DIR) / r))
    return memory_diagnose.main(dirs)


def cmd_trend(args):
    import trend_report
    rounds_dir = pathlib.Path(args.rounds_dir)
    out_path = pathlib.Path(args.out) if args.out else (rounds_dir / "trend-report.html")
    data = trend_report.build_trends(rounds_dir, limit_per_app=max(1, int(args.limit)))
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(trend_report.render_trends_html(data), encoding="utf-8")
    if args.json:
        print(json.dumps({"html_path": str(out_path), **data}, ensure_ascii=False, indent=2))
    else:
        apps_val = data.get("apps") or []
        app_items = apps_val.values() if isinstance(apps_val, dict) else apps_val
        alert_count = sum(len(a.get("alerts") or []) for a in app_items if isinstance(a, dict))
        if alert_count == 0 and isinstance(data.get("alerts"), list):
            alert_count = len(data["alerts"])
        print("trend report written %s (apps=%d alerts=%d)" % (
            out_path, len(apps_val), alert_count))
    return 0


def cmd_report(args):
    import issue_draft
    import repro_report
    round_dir = pathlib.Path(args.round_dir)
    if not round_dir.is_dir():
        raise CliError("找不到运行目录：%s" % round_dir)
    res = repro_report.generate_repro_report(round_dir, window=max(1, int(args.window)))
    draft = issue_draft.build_issue_draft(round_dir)
    issue_path = round_dir / "issue-draft.md"
    issue_path.write_text(draft["body"], encoding="utf-8")
    res["issue_path"] = str(issue_path)
    if args.issue_stdout:
        print(draft["body"])
    else:
        print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


def cmd_ledger(args):
    import defect_ledger
    ledger_path = pathlib.Path(args.ledger_path) if args.ledger_path else (pathlib.Path(ROUNDS_DIR) / "defect-ledger.json")
    if args.set_status:
        sig, new_status = args.set_status
        try:
            updated = defect_ledger.set_defect_status(ledger_path, sig, new_status)
        except (ValueError, FileNotFoundError, KeyError) as exc:
            raise CliError(str(exc))
        print(json.dumps(updated, ensure_ascii=False, indent=2))
        return 0
    if not ledger_path.is_file():
        if args.json:
            print("[]")
        else:
            print("defect ledger is empty (%s)" % ledger_path)
        return 0
    try:
        raw = json.loads(ledger_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise CliError("failed to read defect ledger %s: %s" % (ledger_path, exc))
    items = [x for x in raw.values() if isinstance(x, dict)] if isinstance(raw, dict) else []
    if args.status != "all":
        items = [x for x in items if str(x.get("status") or "open") == args.status]
    items.sort(key=lambda x: (str(x.get("last_seen") or ""), int(x.get("seen_count") or 0)), reverse=True)
    if args.json:
        print(json.dumps(items, ensure_ascii=False, indent=2))
    else:
        from models import format_app_label, resolve_app_name
        for it in items:
            bid = str(it.get("bundle_id") or "")
            app_lbl = format_app_label(bid, resolve_app_name(bid, str(it.get("app_name") or "")))
            print("[%s] %s  x%-3d  %-32s  %s" % (
                str(it.get("status") or "open"),
                it.get("signature", ""),
                int(it.get("seen_count") or 1),
                app_lbl[:32],
                it.get("title", ""),
            ))
    return 0


def cmd_vlm_audit(args):
    import vlm_audit
    res = vlm_audit.audit_round_with_vlm(
        pathlib.Path(args.round_dir),
        max_frames=args.max_frames,
        provider=args.provider,
        model=args.model,
        base_url=args.base_url,
        write_json=not args.no_write,
    )
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


HANDLERS = {
    "install": cmd_install,
    "devices": cmd_devices,
    "apps": cmd_apps,
    "run": cmd_run,
    "check": cmd_check,
    "stub": cmd_stub,
    "pull": cmd_pull,
    "runs": cmd_runs,
    "export": cmd_export,
    "suite": cmd_suite,
    "replay": cmd_replay,
    "doctor": cmd_doctor,
    "diff": cmd_diff,
    "trend": cmd_trend,
    "memory": cmd_memory,
    "report": cmd_report,
    "ledger": cmd_ledger,
    "vlm-audit": cmd_vlm_audit,
}


def main():
    raw_argv = sys.argv[1:]
    if "suite" in raw_argv:
        idx = raw_argv.index("suite")
        prefix = raw_argv[:idx]
        if not prefix or (len(prefix) == 2 and prefix[0] == "--backend"):
            if len(prefix) == 2:
                os.environ["PEREGRINE_BACKEND"] = prefix[1]
            import suite_runner
            return suite_runner.main(raw_argv[idx + 1:])
    args = build_parser().parse_args()
    if args.backend:
        os.environ["PEREGRINE_BACKEND"] = args.backend
    tool_path()
    try:
        return HANDLERS[args.command](args)
    except (CliError, FieldError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
