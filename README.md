<div align="center">

<img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/logo-192.png" width="96" height="96" alt="Peregrine logo">

# Peregrine

面向 iOS 真机与模拟器的自主 UI 探索、稳定性回归与智能缺陷发现平台

[![Platform](https://img.shields.io/badge/Platform-iOS-000000.svg?logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![Xcode](https://img.shields.io/badge/Xcode-15%2B-147EFB.svg?logo=xcode&logoColor=white)](https://developer.apple.com/xcode/)
[![Objective-C](https://img.shields.io/badge/Objective--C-XCTest-438EFF.svg)](https://developer.apple.com/documentation/xctest)
[![CoreML](https://img.shields.io/badge/CoreML-V6_Pure--ANE_INT8_6.2MB-FF6F00.svg)](tools/vision/README.md)
[![Python](https://img.shields.io/badge/Python-3-3776AB.svg?logo=python&logoColor=white)](https://www.python.org/)
[![CocoaPods](https://img.shields.io/badge/CocoaPods-1.17-EE3322.svg?logo=cocoapods&logoColor=white)](https://cocoapods.org/)
[![go-ios](https://img.shields.io/badge/go--ios-1.3.2-00ADD8.svg?logo=go&logoColor=white)](https://github.com/danielpaulus/go-ios/releases/tag/v1.3.2)
[![pymobiledevice3](https://img.shields.io/badge/pymobiledevice3-11.42.0-2E8B57.svg)](https://github.com/doronz88/pymobiledevice3)
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

无需为每条探索路径编写 UI 测试脚本。Peregrine 在已连接的 iPhone 或已启动的模拟器上启动已安装的应用，融合 XCTest 无障碍树 + Apple Vision OCR + 端侧 15 类 CoreML 视觉检测模型（V6 Pure-ANE 6.21 MB + 可选精判器 1.63 MB，中位 13–15 ms） 自主探索界面，并输出崩溃符号化、内存曲线诊断、持续掉帧、视觉缺陷、跨版本趋势、缺陷指纹台账与飞书交互告警卡片。真机与模拟器的差异见[使用手册](Doc/handbook-cn.md#真机与模拟器)。

[简体中文](README.md) · [English](README_en.md)

[核心能力](#核心能力) · [工作方式](#工作方式) · [架构概览](#架构概览) · [快速开始](#快速开始) · [多应用回归与可选增强](#多应用回归与可选增强) · [文档](#文档)

</div>

---

## 为什么选择 Peregrine？

传统 UI 自动化通常依赖预先编写的测试用例：测试路径由人设计，页面或交互改动后脚本需要持续维护；而纯云端 VLM Agent 每步耗时 3–8 秒、吞吐低且易误点购买或外跳。

Peregrine 采用「端侧极速快脑 + 可选离线慢脑」架构：
- 探索主循环 100% 跑在真机端侧：结合 XCTest 快照、Apple Vision OCR 与内置 V6 Pure-ANE CoreML 模型（`PGVisualIconDetector.mlmodelc` 6.21 MB + 可选原生裁剪精判器 `PGVisualIconRefiner.mlmodelc` 1.63 MB，中位推理 13–15 ms），实现高吞吐稳定遍历，并对付费墙、应用内购、广告、破坏性操作、外部商店页（`ProductPageExtension` / `JetUI`）和画布卡死提供严格安全门禁。
- 结果后处理全链路闭环：自动完成崩溃/Jetsam 拉取与 `atos` 符号化、内存曲线形态诊断（区分预热平台期/正常锯齿/疑似泄漏）、持续掉帧（≥3s）定位、白屏/黑屏/报错空态/发版视觉差异检出、跨轮缺陷指纹去重与自动消单、飞书 V2 交互卡片推送。
- 按需插拔的可选增强：支持发版前自动拉包（本地目录 / `.xcarchive` / 蒲公英 / HTTPS / 自定义脚本）、声明式前置业务脚本（`pre_steps`）、离线多模态 VLM 语义 UI 质检（`--vlm-audit`），默认关闭、零额外负担。

---

## 核心能力

### 1. 多模态界面理解与智能探索
- 四种界面信息融合：支持 `combined`（默认）、`snapshot`、`screenshot` 及插桩 `stub` 模式；在无障碍树稀疏或卡慢（如 Unity/Cocos 游戏、自绘视图）时自动切换像素兜底 + Vision OCR + 端侧 CoreML 15 类控件检测。
- 状态图引导与抗停滞恢复：基于 N-Step Q / 前沿状态图优先探索未操作控件，内置幽灵前沿重合度冷却、同签名重启冷却、慢 AX 退避、纯画布拖拽/角落探测/死局重启。

### 2. 工业级安全门禁与干扰处理
- 0 误购红线与 R4 纯图浮层识别：`PGOverlayGate` + `PGActionSafety` + `PGPaywallExit` 覆盖中英文购买/订阅/试用/限购词库、视觉 `purchase_cta` 框，并支持基于 CoreML `visualEvidence` 的 R4 纯图广告/付费墙浮层分类（`PGOverlayCloseResolver` → `PGOverlayRules`），实测 30+ 款 App 保持 0 误购、0 失控留外。
- 全场景恢复：自动处理系统权限弹窗、全屏激励广告关闭、App Store 商店页外跳拉回、图片预览退出、前台丢失恢复与前后台切换压测（`--lifecycle-stress`）。

### 3. 崩溃、内存与性能三合一诊断
- 崩溃与卡死归因：真机自动拉取系统 Crash / Jetsam / Hang 日志，按异常类型与顶层调用栈去重分组；传入 `--dsym-dir`（或 `.xcarchive` 自动提取 `dSYMs/`）即可用 `xcrun atos` 自动符号化。
- 内存曲线形态分类（`memory_diagnose.py`）：基于每秒级主机采样区分 `flat`（平稳）、`warmup_plateau`（预热平台期）、`sawtooth`（正常回收锯齿）与 `leak_suspect`（后半段持续上涨且底线抬升），避免把正常缓存误报给开发。
- 帧率与卡顿归因：仅告警连续 ≥3 秒的严重持续掉帧（`sustained_hitches`），并自动关联到具体页面与前置操作步骤。

### 4. 缺陷复现、台账与跨版本趋势
- 一键复现包与真机回放：每轮自动生成带截图 LightBox 与时间线的 `repro-report.html`、`repro-cases.json` 与可粘贴 Bug 单；支持 `cli.py replay` 真机回放异常前置路径。
- 跨轮缺陷指纹台账（`defect-ledger.json`）：自动识别 新增 / 已知未修 / 🔁 回归重开 / ✅ 自动消单（连续 3 轮未复现自动标 `resolved`），可选 `--gitlab-sync` 自动创建/去重 GitLab Issue。
- 跨版本趋势与横评（`trend-report.html`）：自动追踪内存连涨、视觉耗时连涨、吞吐退化，并按应用版本号生成「上个版本 vs 当前版本」中位指标横评表。

## 功能一览

| 能力 | 说明 |
|---|---|
| iOS UI 探索 | 支持真机与模拟器的点击、输入、长按、滑动、拖拽、返回、Deeplink 与重启 |
| 端侧视觉检测 | 内置 V6 Pure-ANE CoreML 模型（`PGVisualIconDetector.mlmodelc`，6.21 MB INT8，15 类）+ 可选精判器（`PGVisualIconRefiner.mlmodelc`，1.63 MB INT8），中位 13–15 ms，并支持 R4 纯图浮层分类 |
| 安全门禁 | 付费墙/内购屏蔽、广告关闭、破坏性操作拦截、外部页面即时拉回 |
| 崩溃与性能诊断 | Crash / Jetsam / Hang 拉取与 `atos` 符号化、内存曲线形态诊断、持续掉帧（≥3s）与可选 `--net-watch` 接口 4xx/5xx 归因 |
| 视觉缺陷与对比 | 白屏/黑屏/无限转圈/报错空态自动检出（`visual_defects.py`）、两轮同页像素差异红框对比（`cli.py diff`） |
| 多应用回归套件 | `cli.py suite` / `suite_runner.py` 支持配置驱动批量跑、多机并行（`--all-devices`）、断线重试（`--retries`）、动态应用名、HTML 总览与飞书 V2 风险卡片 |
| 发版前自动拉包（可选） | `build_fetch.py` 支持本地目录、Xcode `.xcarchive`（顺带提取 `dSYMs/`）、蒲公英 Pgyer v2、HTTPS 直链与自定义 `fetch_cmd`，同版本自动跳过 |
| 前置业务脚本（可选） | `--pre-steps` 或套件 JSON 内联 `pre_steps`，先自动走完登录/选相册图等业务前置步骤再交由探索引擎接管 |
| 离线 VLM 语义 UI 质检（可选） | `--vlm-audit` / `cli.py vlm-audit` 支持 OpenAI 兼容与 Gemini API，抽帧检出文字截断、元素重叠、裂图、占位符与未翻译文案 |
| 无人值守夜间哨兵 | `tools/launch/suites/install_nightly.sh` 一键部署 macOS LaunchAgent（常驻 Web UI + 每日定时回归 + 飞书推送 + 磁盘清理） |
| 本地 Web UI 看板 | 零构建原生前端，支持设备/应用管理、启动/终止/登录放行、实时日志流、历史报告筛选、缺陷台账、趋势看板与视觉 Gold 标注台 |

---

## 工作方式

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/zhoujun94511/Peregrine_ios@main/pic/ios-overnight-flow-zh.webp" alt="iOS 夜间自动化探索流程" width="960">
</p>

---

## 架构概览

| 组件 | 职责 |
|---|---|
| `PeregrineRunner` | XCTest 入口，将测试请求交给运行组件 |
| `peregrine-runner` | 界面采集（AX/截图/OCR/CoreML 视觉）、动作执行、安全门禁与恢复、事件记录 |
| `peregrine-behavior` | 不依赖 UIKit 的决策层：状态图、动作挑选、防停滞、用例调度（`PGCaseSchedule`）、跨轮复用 |
| `peregrine-stub`（可选） | 被测应用调试期插桩组件：应用内控件树、卡顿/热状态、`PGStubNetWatch` 网络监控 |
| `tools/launch/` | 主机端全套引擎：Web UI、CLI、多应用套件编排、自动拉包、前置脚本、内存/视觉/VLM 诊断、复现报告、台账、趋势与夜间哨兵 |
| `tools/crash/` | 真机 Crash / Jetsam / Hang 日志拉取、去重分组与 `xcrun atos` 符号化 |
| `tools/vision/` | CoreML 视觉检测器训练管线、5× 提速引擎、6 门质量闸门、Gold 数据审核台与增量飞轮 |

### 目录结构

```text
.
├── README.md                          中文说明
├── README_en.md                       英文说明
├── Package.swift                      PeregrineStub Swift Package Manager 清单
├── .github/workflows/offline-unit-tests.yml  GitHub Actions（离线 Python 单测 + JS 检查 + 静态走查）
├── .gitlab-ci.yml                     GitLab CI（同一套离线检查）
├── LICENSE                            MIT 许可证
├── Doc/                               使用手册、插桩接入、视觉检测与路线图文档
├── pic/                               项目标志、工作方式流程图与启动页截图
├── tools/
│   ├── requirements.txt               电脑端资源采样依赖（pymobiledevice3 等）
│   ├── scripts/static_audit.py        静态走查与架构边界/AST 未定义符号门禁（--strict）
│   ├── crash/
│   │   ├── collect.py                 真机崩溃日志收集、分组与 atos 符号化
│   │   └── crash_report_writer.py     崩溃 Markdown/JSON 报告生成
│   ├── vision/
│   │   ├── train_v6_ane_detector.py   V6 Pure-ANE（HGNetv2-S + DFL）训练与 CoreML INT8 导出
│   │   ├── train_icon_refiner.py      可选 64×64 原生裁剪精判器训练与 CoreML 导出
│   │   ├── train_unified_detector.py  RetinaNet-EfficientNet-B0 统一检测器训练入口
│   │   ├── coreml_export_eval.py      CoreML 导出、NMS 封装与 Gold 评测共享模块
│   │   ├── vision_flywheel.py         数据挖掘、单调晋升防回退与自动收敛飞轮
│   │   ├── gold_reviewer.py           Web Gold 标注与审核后端
│   │   └── production_model_metrics.json  现役 V6 生产模型 Gold Val 门禁基线
│   └── launch/
│       ├── cli.py                     统一命令行入口（18 个子命令）
│       ├── server.py / server_*.py    零构建本地 Web UI 与报告/标注服务端（pool/suite/http 模块化）
│       ├── core.py / core_*.py        设备发现、Runner/IPA 安装、诊断与插桩探测（parsers/diagnostics/files/stub）
│       ├── suite_runner.py            多应用回归套件、多机并行、缺陷台账联动与飞书卡片
│       ├── build_fetch.py             可选发版前自动拉包（本地/.xcarchive/蒲公英/URL/hook）
│       ├── pre_steps.py               可选声明式前置业务脚本编译器
│       ├── vlm_audit.py               可选离线多模态 VLM 语义 UI 缺陷巡检
│       ├── memory_diagnose.py         内存曲线形态诊断（flat / warmup_plateau / sawtooth / leak_suspect）
│       ├── visual_defects.py          白屏/黑屏/无限转圈/报错空态确定性检测
│       ├── visual_diff.py             跨轮同页面 UI 视觉差异红框对比
│       ├── repro_report.py / repro_metrics.py  异常前 N 步复现报告 HTML、repro-cases.json 与指标提取
│       ├── defect_ledger.py           跨轮缺陷指纹去重、自动消单（resolved）与回归重开
│       ├── issue_draft.py             一键 Bug 单 Markdown 生成与 GitLab Issue 自动同步
│       ├── regression_report.py       单轮/套件指标解析、PASS/WARN/FAIL 门禁与基线对比
│       ├── trend_report.py            跨轮趋势告警与「上版本 vs 当前版本」横评看板
│       ├── perf.py                    主机端每秒资源与帧率采样
│       ├── suites/                    预置套件配置（含 self-6apps-nightly.json）与夜间哨兵脚本
│       ├── web/                       Web UI 原生前端（index.html / launch.css / launch.js / panels.js）
│       └── tests/                     单元测试集（离线 Python 单测 + 原生 ObjC 场景 + JS 终端检查）
└── Peregrine/
    ├── Peregrine.xcworkspace          Xcode 工作区
    ├── PeregrineRunner/               XCTest 入口
    ├── peregrine-runner/              依赖 XCTest 的执行层 + 内置 CoreML 模型资源
    ├── peregrine-behavior/            决策层与默认词库/配置（PGBehaviorConfig.bundle）
    └── peregrine-stub/                可选应用内插桩 SDK
```

---

## 环境要求

编译和安装 Runner（Mac）：
- macOS + Xcode 15 及以上（自带 `devicectl` / `atos`）
- CocoaPods
- Python 3（CLI 与 Web UI 零外部依赖；开启 `--perf` 资源采样需 Python 3.9+，首次运行时自动在 `tools/launch/.local/tools/` 建立独立 venv 安装 `tools/requirements.txt`；安装 `Pillow` 可启用像素级视觉缺陷扫描与报告缩略图）
- 已信任 Mac 且开启开发者模式的 iPhone，或已启动的 iOS 模拟器
- 有效的 Apple 开发签名团队（`DEVELOPMENT_TEAM`）
- 可选：`libimobiledevice` / `ideviceinstaller`

在 Linux 或 Windows 上运行（手机已由 Mac 预装 Runner）：
- Python 3（资源采样需 3.9+）
- 首次运行自动下载并校验 `go-ios v1.3.2`（Windows 同时下载 `wintun.dll`），离线环境可通过 `GO_IOS` 环境变量指定本地路径
- Linux 需运行 `usbmuxd`；Windows 需安装 Apple Mobile Device Support

---

## 快速开始

### 1. 获取项目并安装依赖

```bash
git clone https://github.com/zhoujun94511/Peregrine_ios.git
cd Peregrine_ios/Peregrine
pod install
open Peregrine.xcworkspace
```

在 Xcode 中为 `PeregrineRunner` 配置有效的 Apple 开发团队和签名，随后回到仓库根目录。

### 2. 环境自检（推荐）

```bash
python3 tools/launch/cli.py doctor
```

一键检查 Xcode、签名、真机连接、内置视觉模型与 Python 依赖。

### 3. 启动本地 Web UI

```bash
python3 tools/launch/server.py
```

默认监听 `http://127.0.0.1:8765/` 及局域网（仅本机访问可设 `PEREGRINE_LAUNCH_HOST=127.0.0.1`；局域网暴露时建议设置 `PEREGRINE_LAUNCH_TOKEN` 启用接口令牌校验，反向代理/自定义域名可通过 `PEREGRINE_ALLOWED_HOSTS` 追加白名单），支持真机/模拟器管理、启动/终止/登录放行、实时日志流、历史报告筛选、缺陷台账、趋势看板和视觉 Gold 标注。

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

| 命令 | 作用 |
|---|---|
| `cli.py doctor` | 环境、真机、签名与内置视觉模型一键体检 |
| `cli.py install` | 在 Mac 上编译并安装 Runner 到真机 |
| `cli.py run` | 运行单款应用探索、拉取结果、崩溃收集与资源采样 |
| `cli.py suite` | 跑多应用回归套件（透传给 `suite_runner.py`） |
| `cli.py report <run_dir>` | 生成复现报告 `repro-report.html`、`repro-cases.json` 与 Bug 单 |
| `cli.py replay <repro-cases.json>` | 真机回放异常前置操作路径 |
| `cli.py memory <run_dir>` | 诊断内存曲线形态（平稳 / 平台期 / 锯齿 / 疑似泄漏） |
| `cli.py diff <before> <after>` | 对比两轮同页面 UI 视觉差异，输出红框高亮 HTML |
| `cli.py trend` | 生成跨轮趋势与「上版本 vs 当前版本」横评看板 |
| `cli.py ledger` | 查看/更新跨轮缺陷指纹台账（`open` / `fixed` / `resolved` / `ignored`） |
| `cli.py vlm-audit <run_dir>` | 可选：用多模态 VLM 离线抽帧巡检语义 UI 缺陷 |
| `cli.py devices / apps / check / stub / pull / runs / export` | 设备管理、通信检查、插桩探测、结果拉取与打包 |

### 5. 在 Linux 或 Windows 上运行

先在 Mac 上执行 `python3 tools/launch/cli.py install` 将 Runner 安装到手机，之后连接 Linux/Windows 即可使用相同命令或启动页（自动切换 `go-ios` 后端）。Runner 签名过期或更新代码后需回 Mac 重新执行 `install`。

---

## 多应用回归与可选增强

### 1. 多应用套件回归

```bash
python3 tools/launch/suite_runner.py \
  --config tools/launch/suites/self-6apps-nightly.json \
  --udid <device-udid> \
  --team <team-id> \
  --dsym-dir /path/to/dSYMs \
  --retries 1 --keep 0 \
  --webhook "https://open.feishu.cn/open-apis/bot/v2/hook/<your-hook>"
```

支持 `--all-devices` / `--udids` 多机并行分发、`--gitlab-sync` 自动同步新缺陷与回归重开到 GitLab Issue。

### 2. 发版前自动拉包（可选）

跑套件前自动拉取并安装最新测试包（同版本自动跳过，传 `--force-install` 强制重装；默认单款拉包失败回退已装版本，传 `--strict-fetch` 严格失败）：

- 本地目录 / Xcode Archives（自动解析 `Info.plist` 匹配 `CFBundleIdentifier`，遇到 `.xcarchive` 顺带提取 `dSYMs/` 交给崩溃符号化）：
  ```bash
  python3 tools/launch/suite_runner.py --config ... --ipa-dir ~/Library/Developer/Xcode/Archives
  ```
- 蒲公英 Pgyer v2：在套件 JSON 条目加 `"pgyer_app_key": "<appKey>"`（或 `"pgyer_shortcut"`），通过环境变量注入 `PGYER_API_KEY`。
- HTTPS 直链 / 自定义脚本钩子：在套件 JSON 条目加 `"ipa_url": "https://..."`（可选 `PEREGRINE_BUILD_AUTH_HEADER`）或 `"fetch_cmd": "your-fetch-script.sh"`。

### 3. 前置业务脚本 `pre_steps`（可选）

让探索前先自动走完登录、选相册测试图、进入核心结果页等固定前置步骤，跑完自动交由探索引擎接管：

```json
{
  "bundle_id": "com.example.plantapp",
  "duration": 15,
  "pre_steps": [
    {"act": "click", "text": "Identify"},
    {"act": "wait", "duration": 2},
    {"act": "click", "id": "album_pick_btn"}
  ]
}
```

也可通过 `cli.py run --pre-steps pre_photo.json` 单独传入 JSON 文件。

### 4. 离线 VLM 语义 UI 质检（可选）

零侵入真机探索，跑完后从 `peregrine-shots.zip` 去重抽样最多 12 帧，检出文字截断、元素重叠、裂图、占位符（`null`/`NaN`/`TODO`）、未翻译文案与转圈卡死，自动汇入复现报告和缺陷台账：

```bash
# 单独补扫某轮
GEMINI_API_KEY="<key>" python3 tools/launch/cli.py vlm-audit tools/launch/.local/rounds/run-<stamp>

# 或在套件中开启（同时支持 OpenAI 兼容接口：PEREGRINE_VLM_BASE_URL + PEREGRINE_VLM_API_KEY + PEREGRINE_VLM_MODEL）
PEREGRINE_VLM_API_KEY="<key>" python3 tools/launch/suite_runner.py --config ... --vlm-audit
```

### 5. 一键部署 macOS 无人值守夜间哨兵

在插着测试手机的 Mac 上执行一次，即可每天凌晨 02:00 自动拉包、跑套件、更新趋势看板并推送飞书卡片：

```bash
PEREGRINE_SUITE_CONFIG=tools/launch/suites/self-6apps-nightly.json \
PEREGRINE_UDID=<device-udid> \
PEREGRINE_SUITE_WEBHOOK="https://open.feishu.cn/open-apis/bot/v2/hook/<your-hook>" \
PEREGRINE_DSYM_DIR="/path/to/dSYMs" \
DEVELOPMENT_TEAM="<team-id>" \
PEREGRINE_NIGHTLY_HOUR=2 \
PEREGRINE_NIGHTLY_MINUTE=0 \
bash tools/launch/suites/install_nightly.sh install
```

查看与卸载：`bash tools/launch/suites/install_nightly.sh status` / `uninstall`。

---

## 测试与 CI

GitHub Actions（`.github/workflows/offline-unit-tests.yml`）与 GitLab CI（`.gitlab-ci.yml`）会在推送到 `main` 或发起 PR/MR 时自动执行静态审计（`static_audit.py --strict`）、离线 Python 单测与前端终端检查。本地可一键验证：

```bash
python3 tools/scripts/static_audit.py --include-tests --strict
PYTHONPATH=tools/launch:tools/launch/tests:tools/vision:tools/crash \
  python3 -m unittest discover -s tools/launch/tests -p "test_*.py"
node tools/launch/tests/test_launch_terminal.js
```

> 注：需编译 ObjC 的原生白盒套件（`test_native_exploration.py` / `test_whitebox_chains.py` / `test_stub_hit_test.py` 等）在 macOS 环境执行。

---

## 已知限制

- 电脑端资源采样、系统崩溃 / Jetsam 拉取、`install` 与 `go-ios` 仅在真机可用；模拟器支持基础 UI 探索与事件记录。
- Runner 只能在 Mac 上编译和签名；Linux / Windows 仅运行手机上已安装的 Runner。
- 重度纯画布自绘游戏（无 AX 树且依赖特定游戏规则）已具备拖拽/角落探测/死局重启保护与 0 误购兜底，但深度关卡推进上限低于原生 UI 应用。
- 弹窗、广告和付费墙识别融合了视觉检测与中英文词库，遇到小语种或极特殊营销文案时可按需补充 `exploration-lexicon.json`。
- `peregrine-stub` 仅用于调试或测试包，不建议集成到正式上架包；`PGStubNetWatch` 当前未转发证书挑战、重定向与 Cookie，适合非生产对照排查。
- 部分国行设备会拒绝 Runner 使用无线数据（`wifi_denied`）；探索、命令端口与插桩仅使用本机回环端口不受影响，仅远程 `sceneConfigURL` / `sceneCallback` 需要外网。

---

## 文档

- [使用手册](Doc/handbook-cn.md)：运行方式、真机与模拟器对照、环境变量、配置文件、结果说明、崩溃收集与资源采样
- [插桩接入](Doc/插桩接入.md)：插桩集成、端口传递、协议与真机 / 模拟器验证记录
- [视觉增强检测与长时恢复指南](Doc/visual-icon-detector-and-recovery-guide.md)：外跳屏蔽、AX 不可读脱困、Apple Vision/CoreML 检测与离线训练导出（训练脚本与踩坑记录见 [tools/vision/README.md](tools/vision/README.md)）
- [视觉智能与跨应用增强演进路线图](Doc/visual-intelligence-roadmap.md)：V1 → V4 架构规划与演进记录
- [执行等待与空闲上限](Doc/execution-wait-20261106.md)：XCTest 空闲等待超时配置与环境变量说明

## 许可证

本项目采用 [MIT License](LICENSE)。

## 致谢

- Linux / Windows 经 [go-ios](https://github.com/danielpaulus/go-ios)（MIT）运行 Runner；Windows 隧道使用 [Wintun](https://www.wintun.net/) 预编译 `wintun.dll`，均在运行时按需下载。
- 电脑端资源采样使用 [pymobiledevice3](https://github.com/doronz88/pymobiledevice3)，依赖见 `tools/requirements.txt`。
