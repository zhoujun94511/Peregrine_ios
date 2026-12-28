<div align="center">

<img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/logo-192.png" width="96" height="96" alt="Peregrine logo">

# Peregrine

Autonomous UI Exploration, Stability Regression & Defect Discovery Platform for iOS

[![Platform](https://img.shields.io/badge/Platform-iOS-000000.svg?logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![Xcode](https://img.shields.io/badge/Xcode-15%2B-147EFB.svg?logo=xcode&logoColor=white)](https://developer.apple.com/xcode/)
[![Objective-C](https://img.shields.io/badge/Objective--C-XCTest-438EFF.svg)](https://developer.apple.com/documentation/xctest)
[![CoreML](https://img.shields.io/badge/CoreML-V6_Pure--ANE_INT8_6.2MB-FF6F00.svg)](tools/vision/README.md)
[![Python](https://img.shields.io/badge/Python-3-3776AB.svg?logo=python&logoColor=white)](https://www.python.org/)
[![CocoaPods](https://img.shields.io/badge/CocoaPods-1.17-EE3322.svg?logo=cocoapods&logoColor=white)](https://cocoapods.org/)
[![go-ios](https://img.shields.io/badge/go--ios-1.3.2-00ADD8.svg?logo=go&logoColor=white)](https://github.com/danielpaulus/go-ios/releases/tag/v1.3.2)
[![pymobiledevice3](https://img.shields.io/badge/pymobiledevice3-11.42.0-2E8B57.svg)](https://github.com/doronz88/pymobiledevice3)
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

No hand-written UI test scripts required. Peregrine launches installed apps on a connected iPhone or booted iOS Simulator, combines XCTest Accessibility Snapshots + Apple Vision OCR + an on-device 15-class CoreML detector (`V6 Pure-ANE`, 6.21 MB W8A16 INT8 + optional `PGVisualIconRefiner.mlmodelc` 1.63 MB, 13–15 ms median) to explore screens autonomously, and produces symbolicated crash reports, memory curve diagnostics, sustained hitch detection, visual defect scans, cross-version trends, defect fingerprint ledgers, and Feishu interactive cards. See [Physical device and Simulator](Doc/handbook-en.md#physical-device-and-simulator).

[简体中文](README.md) · [English](README_en.md)

[Core Capabilities](#core-capabilities) · [Architecture](#architecture) · [Quick Start](#quick-start) · [Suites & Optional Enhancements](#suites--optional-enhancements) · [Testing & CI](#testing--ci) · [Documentation](#documentation)

</div>

---

## Core Capabilities

- On-Device Fast Brain: Runs 100% natively on device via XCTest, combining `combined` / `snapshot` / `screenshot` / optional `stub` UI sources with Apple Vision OCR and the bundled V6 Pure-ANE CoreML detector (`PGVisualIconDetector.mlmodelc`, 6.21 MB INT8) + optional native-crop refiner (`PGVisualIconRefiner.mlmodelc`, 1.63 MB INT8, 13–15 ms median).
- Production Safety Gates & R4 Visual Overlay Classification: `PGOverlayGate`, `PGActionSafety`, `PGOutsideGate`, and `PGPaywallExit` enforce zero accidental purchases, automatic ad dismissal, R4 visual-evidence classification for image-only ads & paywalls (`PGOverlayCloseResolver` → `PGOverlayRules`), destructive action blocking, and immediate return from external StoreKit / App Store sheets (`ProductPageExtension` / `JetUI`).
- Crash, Memory & FPS Diagnostics: Pulls Crash / Jetsam / Hang logs with `xcrun atos` symbolication (`--dsym-dir`), classifies memory curves (`flat`, `warmup_plateau`, `sawtooth`, `leak_suspect`) via `memory_diagnose.py`, and attributes sustained low-FPS hitches (≥3s) to pages and preceding actions.
- Repro Packs, Ledger & Cross-Version Trends: Generates `repro-report.html`, `repro-cases.json`, one-click replay (`cli.py replay`), pixel diff reports (`cli.py diff`), cross-run defect deduplication with auto-resolve (`resolved` after 3 clean runs) & reopen on regression, and `trend-report.html` with previous-vs-current version comparisons.
- Multi-App Suites & Unattended Nightly Patrol: `suite_runner.py` supports manifest-driven batches, multi-device parallel dispatch (`--all-devices` / `--udids`), infrastructure retries (`--retries`), dynamic app display names, GitLab issue sync (`--gitlab-sync`), Feishu V2 risk cards, and one-command macOS LaunchAgent setup (`tools/launch/suites/install_nightly.sh`).
- Opt-In Modular Enhancements (Off by Default):
  1. Pre-suite build fetch (`build_fetch.py`): auto-resolves `.ipa`, `.app`, `.xcarchive` (including `dSYMs/`), Pgyer v2, direct HTTPS URLs, or custom `fetch_cmd` hooks, skipping redundant installs when the device already has the same version.
  2. Declarative pre-steps (`pre_steps.py`): runs lightweight login / photo-picker / deep-link steps via `PGCaseSchedule` before handing off to autonomous exploration.
  3. Offline VLM semantic UI audit (`vlm_audit.py`): post-run sampled frame inspection via OpenAI-compatible or Gemini multimodal APIs for text truncation, overlap, broken images, placeholder copy, and stuck spinners.

---

## How It Works

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/ios-overnight-flow-en.webp" alt="Overnight iOS test exploration flow" width="960">
</p>

---

## Architecture

| Component | Responsibility |
|---|---|
| `PeregrineRunner` | XCTest entry point dispatching runs to `peregrine-runner` |
| `peregrine-runner` | Screen capture (AX / screenshot / OCR / CoreML), gesture execution, safety gates, event logging |
| `peregrine-behavior` | UIKit-independent decision engine: state graph, action selection, recovery, `PGCaseSchedule`, cross-run reuse |
| `peregrine-stub` (optional) | Zero-dependency debug instrumentation SDK (CocoaPods & root `Package.swift` SPM; built-in `127.0.0.1` loopback HTTP/1.1 server, no `GCDWebServer`) |
| `tools/launch/` | Host CLI (18 subcommands), zero-build Web UI, suite orchestrator, build fetcher, pre-steps, VLM audit, reports, ledger, trends |
| `tools/crash/` | Device crash/Jetsam/hang collection, grouping, and `atos` symbolication |
| `tools/vision/` | CoreML V6 Pure-ANE & Refiner training pipeline, 6-gate quality guardrails, Gold Reviewer, monotonic flywheel |
| `tools/scripts/` | `static_audit.py` architectural boundary, forbidden-dep, line-limit, and AST undefined-name gate (`--strict`) |

---

## Quick Start

### 1. Clone & Install Pods (Mac)

```bash
git clone https://github.com/zhoujun94511/Peregrine_ios.git
cd Peregrine_ios/Peregrine
pod install
open Peregrine.xcworkspace
```

Configure a valid Apple Development signing team for `PeregrineRunner`, then return to the repository root and run:

```bash
python3 tools/launch/cli.py doctor
```

### 2. Launch the Local Web UI

```bash
python3 tools/launch/server.py
```

Opens at `http://127.0.0.1:8765/` (and LAN; set `PEREGRINE_LAUNCH_HOST=127.0.0.1` for localhost-only, `PEREGRINE_LAUNCH_TOKEN` to require API auth on LAN, and `PEREGRINE_ALLOWED_HOSTS` to whitelist reverse-proxy hostnames).

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/web-ui.webp" alt="Peregrine Local Web UI" width="720">
</p>

### 3. Run via CLI

```bash
python3 tools/launch/cli.py devices
python3 tools/launch/cli.py apps
python3 tools/launch/cli.py run \
  --bundle-id com.example.app \
  --duration 15 \
  --perf --shots change --lifecycle-stress 90 --keep 0
```

Available subcommands: `doctor`, `install`, `devices`, `apps`, `run`, `suite`, `report`, `replay`, `memory`, `diff`, `trend`, `ledger`, `vlm-audit`, `check`, `stub`, `pull`, `runs`, `export`.

On Linux or Windows (with `PeregrineRunner` pre-installed from a Mac via `cli.py install`), Peregrine automatically uses `go-ios v1.3.2` (downloaded & SHA-256 verified on first use).

---

## Suites & Optional Enhancements

```bash
# Multi-app suite with optional auto-fetch (--ipa-dir), dSYM symbolication, VLM audit, and Feishu card
python3 tools/launch/suite_runner.py \
  --config tools/launch/suites/self-6apps-nightly.json \
  --udid <device-udid> --team <team-id> \
  --ipa-dir ~/Library/Developer/Xcode/Archives \
  --dsym-dir /path/to/dSYMs \
  --retries 1 --keep 0 \
  --webhook "https://open.feishu.cn/open-apis/bot/v2/hook/<your-hook>"
```

- Declarative pre-steps: add `"pre_steps": [{"act": "click", "text": "Continue"}, {"act": "wait", "duration": 2}]` in a suite entry or pass `--pre-steps steps.json` to `cli.py run`.
- Offline VLM UI audit: pass `--vlm-audit` (with `PEREGRINE_VLM_API_KEY`, `GEMINI_API_KEY`, or `OPENAI_API_KEY`) or run `cli.py vlm-audit <run_dir>`.
- Unattended macOS nightly patrol: `PEREGRINE_NIGHTLY_HOUR=2 PEREGRINE_NIGHTLY_MINUTE=0 bash tools/launch/suites/install_nightly.sh install`.

---

## Testing & CI

GitHub Actions (`.github/workflows/offline-unit-tests.yml`) and GitLab CI (`.gitlab-ci.yml`) run `git diff --check`, `python3 tools/scripts/static_audit.py --strict`, offline Python unit tests, and the JS terminal UI suite on every push/PR/MR:

```bash
python3 tools/scripts/static_audit.py --include-tests --strict
PYTHONPATH=tools/launch:tools/launch/tests:tools/vision:tools/crash \
  python3 -m unittest discover -s tools/launch/tests -p "test_*.py"
node tools/launch/tests/test_launch_terminal.js
```

---

## Known Limitations

- Host-side resource sampling, system crash/Jetsam collection, `install`, and `go-ios` require a physical iPhone; the Simulator supports UI exploration and event logging.
- `PeregrineRunner` can only be built and signed on macOS; Linux and Windows run a pre-installed Runner.
- Heavy pure-canvas games without accessibility trees have drag/corner/deadlock-restart recovery and 0-purchase protection, but lower deep-level progression than native UI apps.
- `peregrine-stub` is for debug/test builds only; `PGStubNetWatch` does not forward auth challenges, redirects, or cookies.
- Some China-region devices block Runner wireless data (`wifi_denied`); exploration, command port, and stub use on-device loopback only and are unaffected.

## Documentation

- [Handbook (EN)](Doc/handbook-en.md) · [使用手册 (ZH)](Doc/handbook-cn.md)
- [Instrumentation Guide (EN)](Doc/instrumentation.md) · [插桩接入 (ZH)](Doc/插桩接入.md)
- [Visual Detector & Recovery Guide](Doc/visual-icon-detector-and-recovery-guide.md) · [Vision Training Guide](tools/vision/README.md)
- [Visual Intelligence Roadmap](Doc/visual-intelligence-roadmap.md)
- [Execution Idle Wait Budget (ZH)](Doc/execution-wait-20261106.md)

## License

MIT License. See [LICENSE](LICENSE).

## Acknowledgements

- Linux and Windows run the Runner through [go-ios](https://github.com/danielpaulus/go-ios) (MIT); Windows tunneling uses [Wintun](https://www.wintun.net/) `wintun.dll`, downloaded at runtime.
- Host-side resource sampling uses [pymobiledevice3](https://github.com/doronz88/pymobiledevice3) (`tools/requirements.txt`).
