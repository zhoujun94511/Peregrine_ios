<div align="center">

<img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/logo-192.png" width="96" height="96" alt="Peregrine logo">

# Peregrine

Autonomous UI exploration, stability regression, and defect analysis platform for iOS devices and Simulators

[![Platform](https://img.shields.io/badge/Platform-iOS-000000.svg?logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![Xcode](https://img.shields.io/badge/Xcode-15%2B-147EFB.svg?logo=xcode&logoColor=white)](https://developer.apple.com/xcode/)
[![Objective-C](https://img.shields.io/badge/Objective--C-XCTest-438EFF.svg)](https://developer.apple.com/documentation/xctest)
[![Python](https://img.shields.io/badge/Python-3.9%2B-3776AB.svg?logo=python&logoColor=white)](https://www.python.org/)
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[简体中文](README.md) · [English](README_en.md)

[Capabilities](#capabilities) · [How It Works](#how-it-works) · [Quick Start](#quick-start) · [Multi-App Suites & Optional Workflows](#multi-app-suites--optional-workflows) · [Architecture & Layout](#architecture--layout) · [Documentation](#documentation)

</div>

---

## Overview

Peregrine autonomously explores installed iOS apps on a connected iPhone or a booted Simulator without hand-written scripts for every navigation path. It is built for pre-release exploration, unattended nightly regression, and UI stability checks, complementing assertion-based functional tests.

The exploration loop runs on-device, combining XCTest accessibility snapshots, Apple Vision OCR, and a bundled CoreML single-model detector (`PGVisualIconDetector.mlmodelc`, 5.9 MB W8A16 INT8, 15 UI/safety classes, 13–20 ms median inference on device). Safety gates block paywalls, in-app purchases, ads, and runaway external redirects. After each run, host-side tooling handles crash symbolication, memory curve diagnosis, visual defect scanning, reproducible reports, cross-run defect ledgers, and version trend comparisons. See the [handbook](Doc/handbook-en.md#physical-device-and-simulator) for physical device vs. Simulator differences.

---

## How It Works

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/ios-overnight-flow-en.webp" alt="Overnight iOS test exploration flow" width="960">
</p>

---

## Capabilities

| Area | Details |
|---|---|
| Autonomous UI exploration | Tap, type, long-press, swipe, drag, back navigation, deeplinks, and app restarts on physical devices and Simulators; supports `combined` (default), `snapshot`, `screenshot`, and instrumented `stub` modes |
| On-device vision & anti-stall | Automatically falls back to Apple Vision OCR and the 15-class CoreML detector on sparse or slow accessibility trees (such as games or custom-drawn views); state-graph guidance and cooldowns prevent loops |
| Safety gates & recovery | Handles system alerts, full-screen ads, external App Store sheets, image previews, foreground loss, and lifecycle background/foreground stress (`--lifecycle-stress`); blocks paywalls and accidental purchases via lexicons and `purchase_cta` detection |
| Crash & performance diagnostics | Pulls device Crash / Jetsam / Hang logs grouped by stack signature with automatic `xcrun atos` symbolication (`--dsym-dir`); classifies memory curves (`flat`, `warmup_plateau`, `sawtooth`, `leak_suspect`), flags sustained hitches (≥3s), and correlates optional `--net-watch` HTTP anomalies |
| Visual defects & UI diff | Detects blank/black screens, infinite spinners, and error empty states (`visual_defects.py`); generates highlighted before/after UI diffs across runs (`cli.py diff`) |
| Repro, ledger & trends | Produces `repro-report.html`, `repro-cases.json`, and paste-ready bug drafts with `cli.py replay` playback; maintains a cross-run defect fingerprint ledger (new, open, reopened, auto-resolved after 3 clean runs) and version-over-version trend reports |
| Multi-app suites & nightly patrol | `cli.py suite` / `suite_runner.py` supports manifest-driven batch runs, multi-device parallelism (`--all-devices`), retries, GitLab Issue sync, Feishu interactive cards, and macOS LaunchAgent nightly scheduling |
| Optional workflows | Off by default, opt-in as needed: pre-suite build fetching (`build_fetch.py`), declarative pre-steps (`--pre-steps`), and offline multimodal VLM semantic UI auditing (`--vlm-audit`) |
| Local Web UI | Zero-build frontend for device/app management, start/stop/login-resume controls, live log streaming, run history, defect ledgers, trend dashboards, and visual Gold label review |

---

## Quick Start

### Requirements

To build and install the Runner (Mac):
- macOS with Xcode 15 or later (`devicectl` and `atos` included)
- CocoaPods
- Python 3 (CLI and Web UI use only the standard library; `--perf` resource sampling requires Python 3.9+ and creates an isolated virtual environment under `tools/launch/.local/tools/` from `tools/requirements.txt` on first use; installing `Pillow` enables pixel-level visual defect checks and thumbnails)
- A trusted physical iPhone with Developer Mode enabled, or a booted iOS Simulator
- A valid Apple development signing team (`DEVELOPMENT_TEAM`)
- Optional: `libimobiledevice` / `ideviceinstaller`

To run on Linux or Windows (with the Runner already installed from a Mac):
- Python 3 (3.9+ for resource sampling)
- First run automatically downloads and verifies `go-ios` (and `wintun.dll` on Windows); for offline environments, point `GO_IOS` to a local binary
- Linux requires `usbmuxd`; Windows requires Apple Mobile Device Support

### 1. Clone and install dependencies

```bash
git clone https://github.com/zhoujun94511/Peregrine_ios.git
cd Peregrine_ios/Peregrine
pod install
open Peregrine.xcworkspace
```

Configure a valid Apple development team and signing settings for `PeregrineRunner` in Xcode, then return to the repository root.

### 2. Check environment

```bash
python3 tools/launch/cli.py doctor
```

Verifies Xcode, signing certificates, connected devices, the bundled CoreML vision model, and Python dependencies.

### 3. Start the local Web UI

```bash
python3 tools/launch/server.py
```

Listens on `http://127.0.0.1:8765/` and the local network by default (set `PEREGRINE_LAUNCH_HOST=127.0.0.1` for local-only access).

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/web-ui.webp" alt="Peregrine local launch page" width="720">
</p>

### 4. Run from the command line

```bash
python3 tools/launch/cli.py devices
python3 tools/launch/cli.py apps
python3 tools/launch/cli.py run \
  --bundle-id com.example.app \
  --duration 15 \
  --perf --shots change --lifecycle-stress 90 --keep 0
```

Common subcommands:

| Command | Description |
|---|---|
| `cli.py doctor` | Verify Xcode, signing, device connectivity, bundled vision model, and Python dependencies |
| `cli.py install` | Build and install the Runner on a physical device from a Mac (for Linux/Windows runs) |
| `cli.py run` | Run single-app exploration, pull artifacts, collect crashes, and sample resources |
| `cli.py suite` | Run a multi-app regression suite (forwards to `suite_runner.py`) |
| `cli.py report <run_dir>` | Generate `repro-report.html`, `repro-cases.json`, and Markdown bug drafts |
| `cli.py replay <repro-cases.json>` | Replay pre-anomaly action sequences on a physical device |
| `cli.py memory <run_dir>` | Classify memory curve shape (flat / warmup plateau / sawtooth / leak suspect) |
| `cli.py diff <before> <after>` | Compare UI screenshots across two runs and output a highlighted HTML diff |
| `cli.py trend` | Generate cross-run trend alerts and version-to-version comparison dashboards |
| `cli.py ledger` | Inspect or update the cross-run defect ledger (`open` / `fixed` / `resolved` / `ignored`) |
| `cli.py vlm-audit <run_dir>` | Optional: run offline multimodal VLM semantic UI auditing on sampled frames |
| `cli.py devices / apps / check / stub / pull / runs / export` | Device/app listing, communication check, stub probe, artifact pull, and zip export |

### 5. Run on Linux or Windows

Install the Runner onto the iPhone from a Mac first via `python3 tools/launch/cli.py install`, then connect the phone to a Linux or Windows host. The CLI and Web UI automatically switch to the `go-ios` backend. Re-run `install` on a Mac whenever the Runner signature expires or Runner code changes.

---

## Multi-App Suites & Optional Workflows

### 1. Multi-app regression suite

```bash
python3 tools/launch/suite_runner.py \
  --config tools/launch/suites/self-6apps-nightly.json \
  --udid <device-udid> \
  --team <team-id> \
  --dsym-dir /path/to/dSYMs \
  --retries 1 --keep 0 \
  --webhook "https://open.feishu.cn/open-apis/bot/v2/hook/<your-hook>"
```

Supports multi-device parallel execution (`--all-devices` / `--udids`) and automatic GitLab Issue sync (`--gitlab-sync`). Sample suite manifests live in `tools/launch/suites/` (such as `smoke-3apps.json` and `self-6apps-nightly.json`).

### 2. Pre-suite build fetching (optional)

Automatically fetch and install the latest test build before a suite run (skips if the same version is already installed; pass `--force-install` to override; falls back to the installed build on fetch failure unless `--strict-fetch` is set):

- Local directory or Xcode Archives (matches `CFBundleIdentifier` from `Info.plist` and extracts `dSYMs/` from `.xcarchive` bundles for crash symbolication):
  ```bash
  python3 tools/launch/suite_runner.py --config ... --ipa-dir ~/Library/Developer/Xcode/Archives
  ```
- Pgyer v2: add `"pgyer_app_key": "<appKey>"` (or `"pgyer_shortcut"`) to a suite entry and provide `PGYER_API_KEY` via environment variable.
- Direct HTTPS URL or custom hook: add `"ipa_url": "https://..."` (optional `PEREGRINE_BUILD_AUTH_HEADER`) or `"fetch_cmd": "your-fetch-script.sh"` to a suite entry.

### 3. Declarative pre-steps (optional)

Execute fixed setup steps (such as login or picking a test photo) before handing control over to autonomous exploration:

```json
{
  "bundle_id": "com.example.app",
  "duration": 15,
  "pre_steps": [
    {"act": "click", "text": "Identify"},
    {"act": "wait", "duration": 2},
    {"act": "click", "id": "album_pick_btn"}
  ]
}
```

You can also pass a standalone JSON file via `cli.py run --pre-steps pre_steps.json`.

### 4. Offline VLM semantic UI audit (optional)

Runs post-session with zero impact on the on-device exploration loop. Deduplicates and samples up to 12 frames from `peregrine-shots.zip` to detect text truncation, overlapping elements, broken images, placeholders (`null` / `NaN` / `TODO`), and untranslated strings:

```bash
# Audit a completed run
GEMINI_API_KEY="<key>" python3 tools/launch/cli.py vlm-audit tools/launch/.local/rounds/run-<stamp>

# Or enable during a suite run (OpenAI-compatible APIs also supported via PEREGRINE_VLM_BASE_URL + PEREGRINE_VLM_API_KEY + PEREGRINE_VLM_MODEL)
PEREGRINE_VLM_API_KEY="<key>" python3 tools/launch/suite_runner.py --config ... --vlm-audit
```

### 5. Unattended macOS nightly patrol

Run once on a Mac connected to test devices to install user-level LaunchAgents for the persistent Web UI and daily scheduled regression runs (defaults to 02:00; customize with `PEREGRINE_NIGHTLY_HOUR` and `PEREGRINE_NIGHTLY_MINUTE`):

```bash
PEREGRINE_SUITE_CONFIG=tools/launch/suites/self-6apps-nightly.json \
PEREGRINE_UDID=<device-udid> \
PEREGRINE_SUITE_WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/<your-hook>" \
PEREGRINE_DSYM_DIR="/path/to/dSYMs" \
PEREGRINE_NIGHTLY_HOUR=2 \
PEREGRINE_NIGHTLY_MINUTE=0 \
DEVELOPMENT_TEAM="<team-id>" \
bash tools/launch/suites/install_nightly.sh install
```

Check status or uninstall: `bash tools/launch/suites/install_nightly.sh status` / `uninstall` (supports `--dry-run`).

---

## Architecture & Layout

| Component | Responsibility |
|---|---|
| `PeregrineRunner` | XCTest entry point delegating requests to the execution layer |
| `peregrine-runner` | UI capture (AX / screenshot / OCR / CoreML vision), gesture playback, safety gates, recovery, and event logging |
| `peregrine-behavior` | UIKit-free decision layer: state graph, action selection, anti-stall recovery, scripted schedules (`PGCaseSchedule`), and cross-run reuse |
| `peregrine-stub` (optional) | Debug-time in-app instrumentation (supports CocoaPods and root `Package.swift` SPM): view tree, stall/thermal diagnostics, and `PGStubNetWatch` network monitoring |
| `tools/launch/` | Host-side engine: Web UI, CLI, suite orchestration, build fetching, pre-steps, memory/visual/VLM diagnostics, repro reports, defect ledger, trends, and nightly patrol |
| `tools/crash/` | Device Crash / Jetsam / Hang log collection, stack grouping, and `xcrun atos` symbolication |
| `tools/vision/` | CoreML detector training pipeline, quality gates, Gold label reviewer, and incremental flywheel |

```text
.
├── README.md                          Chinese README
├── README_en.md                       English README
├── Package.swift                      Swift Package Manager manifest for PeregrineStub
├── LICENSE                            MIT License
├── .github/workflows/                 GitHub Actions offline tests, JS check, and static audit
├── .gitlab-ci.yml                     GitLab CI pipeline
├── Doc/                               Handbook, instrumentation guide, vision guide, and roadmap
├── pic/                               Project logo, flowcharts, and Web UI screenshot
├── tools/
│   ├── requirements.txt               Host-side resource sampling dependencies (pymobiledevice3)
│   ├── crash/collect.py               Device crash collection, grouping, and atos symbolication
│   ├── scripts/static_audit.py        Repository static audit (boundaries, hygiene, syntax)
│   ├── vision/                        CoreML detector training, Gold reviewer, and flywheel
│   └── launch/
│       ├── cli.py                     Unified CLI entry point
│       ├── server.py                  Zero-build local Web UI and report/review server
│       ├── core.py                    Device discovery, Runner install, IPA/xcarchive install, artifact pull
│       ├── suite_runner.py            Multi-app suite runner, parallel execution, ledger sync, Feishu cards
│       ├── build_fetch.py             Optional pre-suite build fetcher
│       ├── pre_steps.py               Optional declarative pre-steps compiler
│       ├── vlm_audit.py               Optional offline multimodal VLM UI auditor
│       ├── memory_diagnose.py         Memory curve classification
│       ├── visual_defects.py          Deterministic blank/black/loading/error screen detection
│       ├── visual_diff.py             Cross-run UI visual diff generator
│       ├── repro_report.py            Repro HTML report, repro-cases.json, and replay configs
│       ├── defect_ledger.py           Cross-run defect fingerprint ledger and auto-resolution
│       ├── issue_draft.py             Bug draft generator and GitLab Issue sync
│       ├── regression_report.py       Metrics parser, PASS/WARN/FAIL gates, and baseline diff
│       ├── trend_report.py            Cross-run trend alerts and version comparison dashboard
│       ├── perf.py                    Host-side per-second resource and FPS sampling
│       ├── suites/                    Suite manifests and nightly LaunchAgent installer
│       ├── web/                       Zero-build Web UI frontend
│       └── tests/                     Host-side offline unit tests and JS terminal checks
└── Peregrine/
    ├── Peregrine.xcworkspace          Xcode workspace
    ├── PeregrineRunner/               XCTest entry point
    ├── peregrine-runner/              Execution layer and bundled CoreML model resources
    ├── peregrine-behavior/            Decision layer and default config (PGBehaviorConfig.bundle)
    └── peregrine-stub/                Optional in-app instrumentation SDK
```

---

## Testing & CI

GitHub Actions (`.github/workflows/offline-unit-tests.yml`) and GitLab CI (`.gitlab-ci.yml`) run offline Python unit tests, the launch-terminal JS check, and `static_audit.py --strict` on `main` pushes and PRs/MRs. Run them locally with:

```bash
PYTHONPATH=tools/launch:tools/launch/tests:tools/vision:tools/crash \
  python3 -m unittest discover -s tools/launch/tests -p "test_*.py"
node tools/launch/tests/test_launch_terminal.js
python3 tools/scripts/static_audit.py --strict
```

Native Objective-C host tests (`test_stub_hit_test.py`, `test_form_scope.py`, `test_image_exhaustion.py`) run on macOS CI jobs.

---

## Known Limitations

- Host-side resource sampling, system crash / Jetsam collection, `install`, and `go-ios` require a physical device; Simulators support UI exploration, stub probing, and event recording.
- The Runner can only be built and signed on macOS; Linux and Windows run a Runner previously installed on the device.
- Pure-canvas games (without an accessibility tree and governed by custom game logic) are protected by drag/corner probing, stall restarts, and purchase guards, but reach lower progression depth than native UI apps.
- Alert, ad, and paywall detection combines visual models with built-in Chinese and English lexicons; uncommon wording or other languages can be added to `exploration-lexicon.json`.
- `peregrine-stub` is intended for debug or test builds only and should not be shipped in App Store releases; `PGStubNetWatch` does not forward certificate challenges, redirects, or cookies.
- Some China-region devices deny wireless data to the Runner (`wifi_denied`); exploration, the command port, and the stub use loopback ports and are unaffected, while remote `sceneConfigURL` / `sceneCallback` endpoints require internet access.

---

## Documentation

- [Handbook](Doc/handbook-en.md): execution, physical device vs. Simulator, environment variables, configuration, result files, crash collection, and resource sampling
- [Instrumentation Guide](Doc/instrumentation.md): CocoaPods / SPM integration, port passing, protocol, and validation notes
- [Visual Detector & Recovery Guide (Chinese)](Doc/visual-icon-detector-and-recovery-guide.md): external-exit blocking, AX recovery, Apple Vision / CoreML detection, and offline training export (see also [tools/vision/README.md](tools/vision/README.md))
- [Visual Intelligence Roadmap (Chinese)](Doc/visual-intelligence-roadmap.md): V1 to V4 architecture roadmap
- [Execution Idle Wait Budget (Chinese)](Doc/execution-wait-20261106.md): XCTest idle wait caps and environment variables

## License

This project is licensed under the [MIT License](LICENSE).

## Acknowledgements

- The optional instrumentation component ships with a built-in `127.0.0.1` loopback HTTP server with no third-party web library dependencies.
- Linux and Windows run the Runner via [go-ios](https://github.com/danielpaulus/go-ios) (MIT); the Windows tunnel uses prebuilt `wintun.dll` from [Wintun](https://www.wintun.net/). Both are downloaded and verified on first use.
- Host-side resource sampling uses [pymobiledevice3](https://github.com/doronz88/pymobiledevice3); see [tools/requirements.txt](tools/requirements.txt).
