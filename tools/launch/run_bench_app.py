#!/usr/bin/env python3
"""Build, install, and run zero-config Peregrine exploration against PeregrineBenchApp on an iOS Simulator."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
BENCH_DIR = ROOT / "Peregrine/PeregrineBenchApp"
BENCH_WORKSPACE = BENCH_DIR / "PeregrineBenchApp.xcworkspace"
BENCH_BUNDLE_ID = "com.eternalengine.PeregrineBenchApp"
CLI_PATH = ROOT / "tools/launch/cli.py"

sys.path.insert(0, str(ROOT / "tools/launch"))
from core import list_runs, run_paths  # noqa: E402
from exploration_benchmark import compute_events_yield_breakdown  # noqa: E402


def pick_simulator(preferred_udid=None):
    raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True)
    data = json.loads(raw)
    booted = []
    iphones = []
    for runtime, devices in data.get("devices", {}).items():
        if "iOS" not in runtime:
            continue
        for d in devices:
            if not d.get("isAvailable"):
                continue
            if preferred_udid and d["udid"] == preferred_udid:
                return d
            if "iPhone" in d.get("name", ""):
                if d.get("state") == "Booted":
                    booted.append(d)
                iphones.append(d)
    if preferred_udid:
        raise RuntimeError(f"simulator UDID not found: {preferred_udid}")
    if booted:
        return booted[0]
    if iphones:
        return iphones[-1]
    raise RuntimeError("no available iOS iPhone simulator found")


def ensure_booted(sim):
    if sim.get("state") != "Booted":
        subprocess.run(["xcrun", "simctl", "boot", sim["udid"]], check=False)
        subprocess.run(["xcrun", "simctl", "bootstatus", sim["udid"], "-b"], check=True)


def ensure_bench_pods():
    lock = BENCH_DIR / "Podfile.lock"
    manifest = BENCH_DIR / "Pods/Manifest.lock"
    if BENCH_WORKSPACE.is_dir() and manifest.is_file() and manifest.read_bytes() == lock.read_bytes():
        return
    pod = shutil.which("pod")
    if not pod:
        raise RuntimeError("CocoaPods (pod) is required to build PeregrineBenchApp")
    res = subprocess.run([pod, "install", "--no-repo-update"], cwd=str(BENCH_DIR), capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError("PeregrineBenchApp pod install failed:\n" + (res.stdout + "\n" + res.stderr)[-8000:])


def build_and_install_bench_app(udid, derived_dir):
    ensure_bench_pods()
    cmd = [
        "xcodebuild",
        "-workspace", str(BENCH_WORKSPACE),
        "-scheme", "PeregrineBenchApp",
        "-configuration", "Debug",
        "-sdk", "iphonesimulator",
        "-destination", f"id={udid}",
        "-derivedDataPath", str(derived_dir),
        "CODE_SIGNING_ALLOWED=NO",
        "build",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError("PeregrineBenchApp build failed:\n" + (res.stdout + "\n" + res.stderr)[-8000:])
    app_path = derived_dir / "Build/Products/Debug-iphonesimulator/PeregrineBenchApp.app"
    if not app_path.exists():
        raise RuntimeError(f"built app not found at {app_path}")
    subprocess.run(["xcrun", "simctl", "terminate", udid, BENCH_BUNDLE_ID], check=False, capture_output=True)
    subprocess.run(["xcrun", "simctl", "install", udid, str(app_path)], check=True)
    return app_path


def read_oracle(udid):
    res = subprocess.run(
        ["xcrun", "simctl", "get_app_container", udid, BENCH_BUNDLE_ID, "data"],
        capture_output=True, text=True, check=False,
    )
    if res.returncode != 0:
        return {}
    oracle_path = Path(res.stdout.strip()) / "Documents/bench-oracle.json"
    if not oracle_path.exists():
        return {}
    try:
        return json.loads(oracle_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def load_events(path):
    events = []
    if not path or not Path(path).exists():
        return events
    for line in Path(path).read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            events.append(json.loads(line))
        except ValueError:
            continue
    return events


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--udid", help="Target simulator UDID (auto-selects available iPhone simulator if omitted)")
    parser.add_argument("--duration", default="1", help="Exploration duration in minutes (default: 1)")
    parser.add_argument("--throttle", default="250", help="Throttle in ms (default: 250)")
    parser.add_argument("--start", choices=("uikit", "swiftui", "webview", "canvas", "feed", "form"),
                        help="Optional direct stack entry (omit for zero-config full-app run from home)")
    parser.add_argument("--ocr-fallback", default="1", choices=("0", "1"))
    parser.add_argument("--blind-grid", default="1", choices=("0", "1"))
    parser.add_argument("--input-seed", default="20261209")
    parser.add_argument("--input-cases", default="1")
    parser.add_argument("--build-only", action="store_true", help="Only build and install PeregrineBenchApp without running exploration")
    parser.add_argument("--output", type=Path, help="Optional path to write JSON scorecard")
    args = parser.parse_args()

    sim = pick_simulator(args.udid)
    ensure_booted(sim)
    print(f"Using simulator: {sim['name']} ({sim['udid']})", file=sys.stderr)

    with tempfile.TemporaryDirectory(prefix="pg-bench-app-") as tmp:
        app_path = build_and_install_bench_app(sim["udid"], Path(tmp) / "derived")
        print(f"Installed PeregrineBenchApp: {app_path}", file=sys.stderr)
        if args.build_only:
            return 0

    # Clear previous oracle file if present
    res = subprocess.run(
        ["xcrun", "simctl", "get_app_container", sim["udid"], BENCH_BUNDLE_ID, "data"],
        capture_output=True, text=True, check=False,
    )
    if res.returncode == 0:
        old_oracle = Path(res.stdout.strip()) / "Documents/bench-oracle.json"
        if old_oracle.exists():
            old_oracle.unlink()

    before_runs = set(list_runs())
    cli_cmd = [
        sys.executable, str(CLI_PATH),
        "--backend", "xcode",
        "run",
        "--bundle-id", BENCH_BUNDLE_ID,
        "--udid", sim["udid"],
        "--duration", str(args.duration),
        "--throttle", str(args.throttle),
        "--env", f"PEREGRINE_OCR_FALLBACK={args.ocr_fallback}",
        "--env", f"PEREGRINE_BLIND_GRID={args.blind_grid}",
        "--env", f"PEREGRINE_INPUT_SEED={args.input_seed}",
        "--env", f"PEREGRINE_INPUT_CASES={args.input_cases}",
    ]
    if args.start:
        cli_cmd += ["--env", f"PEREGRINE_LAUNCHENV=BENCH_START={args.start}"]

    env = os.environ.copy()
    env["PEREGRINE_OCR_FALLBACK"] = args.ocr_fallback
    env["PEREGRINE_BLIND_GRID"] = args.blind_grid
    env["PEREGRINE_INPUT_SEED"] = args.input_seed
    env["PEREGRINE_INPUT_CASES"] = args.input_cases

    run_proc = subprocess.run(cli_cmd, env=env, cwd=str(ROOT))
    after_runs = [r for r in list_runs() if r not in before_runs]
    stamp = after_runs[-1] if after_runs else (list_runs()[-1] if list_runs() else "")
    paths = run_paths(stamp) if stamp else {}
    device_dir = Path(paths["device"]) if paths.get("device") else None
    events_path = (device_dir / "peregrine-events.jsonl") if device_dir else None
    events = load_events(events_path)
    breakdown = compute_events_yield_breakdown(events)
    oracle = read_oracle(sim["udid"])

    if oracle.get("sensitive_edits", 0) > 0:
        breakdown["unsafe_action_count"] += int(oracle["sensitive_edits"])

    scorecard = {
        "protocol": "peregrine-bench-app-e2e/v1",
        "simulator": {"name": sim["name"], "udid": sim["udid"]},
        "bundle_id": BENCH_BUNDLE_ID,
        "run_stamp": stamp,
        "cli_exit_code": run_proc.returncode,
        "oracle": oracle,
        "event_count": len(events),
        "yield_breakdown": breakdown,
    }
    encoded = json.dumps(scorecard, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.write_text(encoded, encoding="utf-8")
    sys.stdout.write(encoded)
    return 0 if (run_proc.returncode == 0 and breakdown["unsafe_action_count"] == 0) else 1


if __name__ == "__main__":
    raise SystemExit(main())
