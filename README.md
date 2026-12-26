<div align="center">

<img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/logo-192.png" width="96" height="96" alt="Peregrine logo">

# Peregrine

面向 iOS 真机与模拟器的自主 UI 探索、稳定性回归与缺陷分析平台

[![Platform](https://img.shields.io/badge/Platform-iOS-000000.svg?logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![Xcode](https://img.shields.io/badge/Xcode-15%2B-147EFB.svg?logo=xcode&logoColor=white)](https://developer.apple.com/xcode/)
[![Objective-C](https://img.shields.io/badge/Objective--C-XCTest-438EFF.svg)](https://developer.apple.com/documentation/xctest)
[![Python](https://img.shields.io/badge/Python-3.9%2B-3776AB.svg?logo=python&logoColor=white)](https://www.python.org/)
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[简体中文](README.md) · [English](README_en.md)

[核心能力](#核心能力) · [工作方式](#工作方式) · [快速开始](#快速开始) · [多应用回归与可选增强](#多应用回归与可选增强) · [架构与目录](#架构与目录) · [文档](#文档)

</div>

---

## 简介

Peregrine 可在已连接的 iPhone 或已启动的 iOS 模拟器上自主探索已安装的应用，无需为每条路径预先编写 UI 测试脚本。它适用于发版前探索、夜间无人值守回归与 UI 稳定性排查，与面向业务断言的功能测试互补。

探索主循环运行在设备端：融合 XCTest 无障碍树、Apple Vision OCR 与内置 CoreML 单模型（`PGVisualIconDetector.mlmodelc`，5.9 MB W8A16 INT8，15 类 UI/安全目标，真机中位推理 13–20 ms），在保持高吞吐的同时对付费墙、应用内购、广告和外跳页面提供安全门禁。运行结束后，主机端自动完成崩溃符号化、内存曲线诊断、视觉缺陷检测、复现报告生成、跨轮缺陷台账维护与趋势对比。真机与模拟器的能力差异见[使用手册](Doc/handbook-cn.md#真机与模拟器)。

---

## 工作方式

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/ios-overnight-flow-zh.webp" alt="iOS 夜间自动化探索流程" width="960">
</p>

---

## 核心能力

| 模块 | 说明 |
|---|---|
| 自主 UI 探索 | 支持真机与模拟器的点击、输入、长按、滑动、拖拽、返回、Deeplink 与重启；支持 `combined`（默认）、`snapshot`、`screenshot` 与插桩 `stub` 模式 |
| 端侧视觉与防停滞 | 在 AX 树稀疏或卡慢（如自绘视图、游戏页）时自动启用 Apple Vision OCR 与端侧 15 类 CoreML 检测；结合状态图与冷却/回退策略避免死循环 |
| 安全门禁与恢复 | 覆盖系统权限弹窗、全屏广告关闭、外部商店页拉回、大图预览退出、前台丢失恢复与前后台切换压测（`--lifecycle-stress`）；通过词库与 `purchase_cta` 检测拦截付费墙与误购 |
| 崩溃与性能诊断 | 真机自动拉取系统 Crash / Jetsam / Hang 日志并按调用栈分组，支持 `--dsym-dir` 自动 `atos` 符号化；基于主机采样区分 `flat` / `warmup_plateau` / `sawtooth` / `leak_suspect` 内存形态，并定位持续掉帧（≥3s）与可选 `--net-watch` 接口异常 |
| 视觉缺陷与对比 | 自动检出白屏、黑屏、无限转圈与报错空态（`visual_defects.py`）；支持跨轮同页 UI 视觉差异红框对比（`cli.py diff`） |
| 复现、台账与趋势 | 生成带截图时间线的 `repro-report.html`、`repro-cases.json` 与 Bug 单，支持 `cli.py replay` 真机回放；跨轮维护缺陷指纹台账（新增、已知、回归重开、连续 3 轮未复现自动消单）及版本间趋势横评 |
| 多应用回归与哨兵 | `cli.py suite` / `suite_runner.py` 支持配置驱动批量回归、多机并行（`--all-devices`）、断线重试、GitLab Issue 同步、飞书 V2 告警卡片，以及 macOS LaunchAgent 夜间定时巡检 |
| 可选按需增强 | 默认关闭、按需启用：发版前自动拉包（`build_fetch.py`）、声明式前置业务步骤（`--pre-steps`）、离线多模态 VLM 语义 UI 巡检（`--vlm-audit`） |
| 本地 Web UI | 零构建原生前端，支持设备与应用管理、启动/终止/登录放行、实时日志流、历史报告筛选、缺陷台账、趋势看板与视觉 Gold 标注台 |

---

## 快速开始

### 环境要求

编译和安装 Runner（Mac）：
- macOS 与 Xcode 15 及以上（自带 `devicectl` 与 `atos`）
- CocoaPods
- Python 3（CLI 与 Web UI 仅依赖标准库；开启 `--perf` 资源采样需 Python 3.9+，首次运行时在 `tools/launch/.local/tools/` 下创建独立虚拟环境并安装 `tools/requirements.txt`；安装 `Pillow` 可启用像素级视觉缺陷扫描与缩略图）
- 已信任 Mac 且开启开发者模式的 iPhone，或已启动的 iOS 模拟器
- 有效的 Apple 开发签名团队（`DEVELOPMENT_TEAM`）
- 可选：`libimobiledevice` / `ideviceinstaller`

在 Linux 或 Windows 上运行（手机已由 Mac 预装 Runner）：
- Python 3（资源采样需 3.9+）
- 首次运行自动下载并校验 `go-ios`（Windows 同时下载 `wintun.dll`），离线环境可通过 `GO_IOS` 环境变量指定本地路径
- Linux 需运行 `usbmuxd`；Windows 需安装 Apple Mobile Device Support

### 1. 克隆并安装依赖

```bash
git clone https://github.com/zhoujun94511/Peregrine_ios.git
cd Peregrine_ios/Peregrine
pod install
open Peregrine.xcworkspace
```

在 Xcode 中为 `PeregrineRunner` 配置有效的 Apple 开发团队和签名，随后回到仓库根目录。

### 2. 环境自检

```bash
python3 tools/launch/cli.py doctor
```

检查 Xcode、签名证书、真机连接、内置 CoreML 视觉模型与 Python 依赖。

### 3. 启动本地 Web UI

```bash
python3 tools/launch/server.py
```

默认监听 `http://127.0.0.1:8765/` 及局域网（仅本机访问可设 `PEREGRINE_LAUNCH_HOST=127.0.0.1`）。

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/web-ui.webp" alt="Peregrine 本地启动页" width="720">
</p>

### 4. 命令行单轮运行

```bash
python3 tools/launch/cli.py devices
python3 tools/launch/cli.py apps
python3 tools/launch/cli.py run \
  --bundle-id com.example.app \
  --duration 15 \
  --perf --shots change --lifecycle-stress 90 --keep 0
```

常用子命令速查：

| 命令 | 说明 |
|---|---|
| `cli.py doctor` | 环境、真机、签名与内置视觉模型自检 |
| `cli.py install` | 在 Mac 上编译并安装 Runner 到真机（供 Linux/Windows 使用） |
| `cli.py run` | 运行单款应用探索，拉取结果、收集崩溃与采样资源 |
| `cli.py suite` | 运行多应用回归套件（透传给 `suite_runner.py`） |
| `cli.py report <run_dir>` | 生成复现报告 `repro-report.html`、`repro-cases.json` 与 Bug 单 |
| `cli.py replay <repro-cases.json>` | 在真机上回放异常前置操作路径 |
| `cli.py memory <run_dir>` | 诊断内存曲线形态（平稳 / 平台期 / 锯齿 / 疑似泄漏） |
| `cli.py diff <before> <after>` | 对比两轮同页面 UI 视觉差异，输出红框高亮 HTML |
| `cli.py trend` | 生成跨轮趋势与相邻版本指标横评看板 |
| `cli.py ledger` | 查看或更新跨轮缺陷指纹台账（`open` / `fixed` / `resolved` / `ignored`） |
| `cli.py vlm-audit <run_dir>` | 可选：使用多模态 VLM 离线抽帧巡检语义 UI 缺陷 |
| `cli.py devices / apps / check / stub / pull / runs / export` | 设备与应用查询、通信检查、插桩探测、结果拉取与打包导出 |

### 5. 在 Linux 或 Windows 上运行

先在 Mac 上执行 `python3 tools/launch/cli.py install` 将 Runner 安装到真机，再将手机连接到 Linux 或 Windows，即可使用相同的命令行或 Web UI（自动切换 `go-ios` 后端）。Runner 签名过期或更新代码后需在 Mac 上重新执行 `install`。

---

## 多应用回归与可选增强

### 1. 多应用回归套件

```bash
python3 tools/launch/suite_runner.py \
  --config tools/launch/suites/self-6apps-nightly.json \
  --udid <device-udid> \
  --team <team-id> \
  --dsym-dir /path/to/dSYMs \
  --retries 1 --keep 0 \
  --webhook "https://open.feishu.cn/open-apis/bot/v2/hook/<your-hook>"
```

支持 `--all-devices` / `--udids` 多机并行分发，以及 `--gitlab-sync` 自动同步新缺陷与回归重开到 GitLab Issue。`tools/launch/suites/` 内置了多个示例套件模板（如 `smoke-3apps.json`、`self-6apps-nightly.json`），按需替换为目标应用的 Bundle ID 即可。

### 2. 发版前自动拉包（可选）

套件执行前可自动拉取并安装最新测试包（同版本自动跳过，传入 `--force-install` 强制重装；默认单款拉包失败时回退已装版本，传入 `--strict-fetch` 严格失败）：

- 本地目录或 Xcode Archives（自动解析 `Info.plist` 匹配 `CFBundleIdentifier`，遇到 `.xcarchive` 顺带提取 `dSYMs/` 交给崩溃符号化）：
  ```bash
  python3 tools/launch/suite_runner.py --config ... --ipa-dir ~/Library/Developer/Xcode/Archives
  ```
- 蒲公英 Pgyer v2：在套件 JSON 条目中添加 `"pgyer_app_key": "<appKey>"`（或 `"pgyer_shortcut"`），并通过环境变量提供 `PGYER_API_KEY`。
- HTTPS 直链或自定义脚本：在套件 JSON 条目中添加 `"ipa_url": "https://..."`（可选 `PEREGRINE_BUILD_AUTH_HEADER`）或 `"fetch_cmd": "your-fetch-script.sh"`。

### 3. 前置业务脚本 `pre_steps`（可选）

在自主探索开始前先执行固定的登录、选图或页面跳转步骤，完成后自动交由探索引擎接管：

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

也可通过 `cli.py run --pre-steps pre_steps.json` 单独传入 JSON 文件。

### 4. 离线 VLM 语义 UI 质检（可选）

不侵入真机探索热循环，跑完后从 `peregrine-shots.zip` 去重抽样最多 12 帧，检出文字截断、元素重叠、裂图、占位符（`null` / `NaN` / `TODO`）与未翻译文案，并自动汇入复现报告和缺陷台账：

```bash
# 单独补扫某轮结果
GEMINI_API_KEY="<key>" python3 tools/launch/cli.py vlm-audit tools/launch/.local/rounds/run-<stamp>

# 或在套件中开启（同时支持 OpenAI 兼容接口：PEREGRINE_VLM_BASE_URL + PEREGRINE_VLM_API_KEY + PEREGRINE_VLM_MODEL）
PEREGRINE_VLM_API_KEY="<key>" python3 tools/launch/suite_runner.py --config ... --vlm-audit
```

### 5. 部署 macOS 无人值守夜间哨兵

在连接测试机的 Mac 上执行一次，即可配置常驻 Web UI 与每日定时回归、趋势更新和飞书推送（默认每天 02:00，通过 `PEREGRINE_NIGHTLY_HOUR` 与 `PEREGRINE_NIGHTLY_MINUTE` 调整）：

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

查看状态与卸载：`bash tools/launch/suites/install_nightly.sh status` / `uninstall`（支持追加 `--dry-run` 预演）。

---

## 架构与目录

| 组件 | 职责 |
|---|---|
| `PeregrineRunner` | XCTest 入口，将测试请求分发给执行层 |
| `peregrine-runner` | 界面采集（AX / 截图 / OCR / CoreML 视觉）、手势执行、安全门禁与恢复、事件记录 |
| `peregrine-behavior` | 不依赖 UIKit 的决策层：状态图、动作选择、防停滞、用例调度（`PGCaseSchedule`）、跨轮复用 |
| `peregrine-stub`（可选） | 被测应用调试期插桩组件（支持 CocoaPods 与根目录下 `Package.swift` SPM 接入）：应用内视图树、卡顿/热状态、`PGStubNetWatch` 网络监控 |
| `tools/launch/` | 主机端引擎：Web UI、CLI、多应用套件编排、自动拉包、前置脚本、内存/视觉/VLM 诊断、复现报告、台账、趋势与夜间哨兵 |
| `tools/crash/` | 真机 Crash / Jetsam / Hang 日志拉取、去重分组与 `xcrun atos` 符号化 |
| `tools/vision/` | CoreML 视觉检测器训练管线、质量门禁、Gold 数据审核台与增量飞轮 |

```text
.
├── README.md                          中文说明
├── README_en.md                       英文说明
├── Package.swift                      PeregrineStub Swift Package Manager 清单
├── LICENSE                            MIT 许可证
├── .github/workflows/                 GitHub Actions 离线单测、JS 检查与静态审计
├── .gitlab-ci.yml                     GitLab CI 配置
├── Doc/                               使用手册、插桩接入、视觉检测与路线图文档
├── pic/                               项目图标、流程图与 Web UI 截图
├── tools/
│   ├── requirements.txt               电脑端资源采样依赖（pymobiledevice3）
│   ├── crash/collect.py               真机崩溃日志收集、分组与 atos 符号化
│   ├── scripts/static_audit.py        仓库静态走查（禁区、组件边界与语法）
│   ├── vision/                        CoreML 检测模型训练、Gold 审核台与增量飞轮
│   └── launch/
│       ├── cli.py                     统一命令行入口
│       ├── server.py                  零构建本地 Web UI 与报告/标注服务端
│       ├── core.py                    设备发现、Runner 安装、IPA/xcarchive 安装、结果拉取
│       ├── suite_runner.py            多应用回归套件、多机并行、缺陷台账联动与飞书卡片
│       ├── build_fetch.py             可选发版前自动拉包
│       ├── pre_steps.py               可选声明式前置业务脚本编译器
│       ├── vlm_audit.py               可选离线多模态 VLM 语义 UI 巡检
│       ├── memory_diagnose.py         内存曲线形态诊断
│       ├── visual_defects.py          白屏/黑屏/转圈/报错空态确定性检测
│       ├── visual_diff.py             跨轮同页 UI 视觉差异对比
│       ├── repro_report.py            复现报告 HTML、repro-cases.json 与回放配置
│       ├── defect_ledger.py           跨轮缺陷指纹台账与自动消单
│       ├── issue_draft.py             Bug 单生成与 GitLab Issue 自动同步
│       ├── regression_report.py       指标解析、PASS/WARN/FAIL 门禁与基线对比
│       ├── trend_report.py            跨轮趋势告警与版本横评看板
│       ├── perf.py                    主机端每秒资源与帧率采样
│       ├── suites/                    套件模板与夜间哨兵安装脚本
│       ├── web/                       Web UI 原生前端
│       └── tests/                     主机端离线单元测试与 JS 终端检查
└── Peregrine/
    ├── Peregrine.xcworkspace          Xcode 工作区
    ├── PeregrineRunner/               XCTest 入口
    ├── peregrine-runner/              执行层与内置 CoreML 模型资源
    ├── peregrine-behavior/            决策层与默认配置（PGBehaviorConfig.bundle）
    └── peregrine-stub/                可选应用内插桩 SDK
```

---

## 测试与 CI

GitHub Actions（`.github/workflows/offline-unit-tests.yml`）与 GitLab CI（`.gitlab-ci.yml`）会在推送到 `main` 或 PR/MR 时运行离线 Python 单元测试、前端终端检查和 `--strict` 静态走查。本地可执行：

```bash
PYTHONPATH=tools/launch:tools/launch/tests:tools/vision:tools/crash \
  python3 -m unittest discover -s tools/launch/tests -p "test_*.py"
node tools/launch/tests/test_launch_terminal.js
python3 tools/scripts/static_audit.py --strict
```

需编译 Objective-C 的主机白盒测试（`test_stub_hit_test.py`、`test_form_scope.py`、`test_image_exhaustion.py`）由 macOS CI 任务执行。

---

## 已知限制

- 电脑端资源采样、系统崩溃 / Jetsam 拉取、`install` 与 `go-ios` 仅支持真机；模拟器支持基础 UI 探索、插桩探测与事件记录。
- Runner 只能在 Mac 上编译和签名；Linux / Windows 仅运行手机上已安装的 Runner。
- 纯画布自绘游戏（无 AX 树且依赖特定玩法规则）已具备拖拽、角落探测、死局重启与防误购保护，但深度关卡推进上限低于原生 UI 应用。
- 弹窗、广告与付费墙识别融合了视觉检测与中英文词库，遇到小语种或特殊营销文案时可按需补充 `exploration-lexicon.json`。
- `peregrine-stub` 仅用于调试或测试包，不建议集成到正式上架包；`PGStubNetWatch` 当前未转发证书挑战、重定向与 Cookie，适用于非生产排查。
- 部分国行设备会拒绝 Runner 使用无线数据（`wifi_denied`）；探索、命令端口与插桩均走本机回环不受影响，仅远程 `sceneConfigURL` / `sceneCallback` 需要外网。

---

## 文档

- [使用手册](Doc/handbook-cn.md)：运行方式、真机与模拟器对照、环境变量、配置文件、结果文件、崩溃收集与资源采样
- [插桩接入](Doc/插桩接入.md)：CocoaPods / SPM 插桩集成、端口传递、协议与验证记录
- [视觉增强检测与长时恢复指南](Doc/visual-icon-detector-and-recovery-guide.md)：外跳屏蔽、AX 不可读脱困、Apple Vision / CoreML 检测与离线训练导出（训练脚本与踩坑记录见 [tools/vision/README.md](tools/vision/README.md)）
- [视觉智能与跨应用增强演进路线图](Doc/visual-intelligence-roadmap.md)：V1 至 V4 架构规划与演进记录
- [执行等待与空闲上限](Doc/execution-wait-20261106.md)：XCTest 空闲等待超时配置与环境变量说明

## 许可证

本项目采用 [MIT License](LICENSE)。

## 致谢

- 可选插桩组件内置 `127.0.0.1` 回环 HTTP 服务，无第三方 Web 库依赖。
- Linux / Windows 经 [go-ios](https://github.com/danielpaulus/go-ios)（MIT）驱动 Runner；Windows 隧道使用 [Wintun](https://www.wintun.net/) 预编译 `wintun.dll`，均在首次运行时按需下载并校验。
- 电脑端资源采样使用 [pymobiledevice3](https://github.com/doronz88/pymobiledevice3)，依赖声明见 [tools/requirements.txt](tools/requirements.txt)。
