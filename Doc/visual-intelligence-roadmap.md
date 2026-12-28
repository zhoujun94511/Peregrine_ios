# Peregrine 视觉智能与跨应用增强演进路线图（V1 → V4）

本文档规划 Peregrine 在 V1 视觉基础设施落地之后 的中长期演进方向，覆盖从“兜底图标检测”向 Visual-First Hybrid 主探测架构、视觉缺陷自动发现及整屏场景语义化的渐进升级。

---

## 一、核心架构原则（所有版本不可突破）

1. 纯 Apple 原生推理栈：坚持 Apple Vision + CoreML（ANE 硬件加速），绝不引入 ONNX Runtime；离线蒸馏与量化使用 PyTorch + `coremltools`，iOS 端只消费编译后的 `.mlmodelc`。
2. 吞吐与安全双底线（分阶段放量）：
   - V1 阶段（兜底模式）：对 AX 界面树丰富且响应快的常规 App，视觉检测器保持按需触发（0 额外开销），不回退现有 1,000+ 动作/小时的吞吐基线；
   - V2/V3 阶段（主探测演进）：按 AX 响应耗时与可用性灰度切入 Visual-First Hybrid 主探测，以 10～18ms ANE 推理替代慢速 AX 树拉取，目标实现吞吐跃升与跨框架通用。
3. 模型只负责“看见”，规则与局部 OCR 负责“裁决”：所有视觉检测结果保留视觉溯源标记，必须完整经过 `PGOverlayGate`、`PGActionSafety` 与 `PGTargetBinding`；高危安全护栏（付费/购买/删除/注销/外跳）只可收紧、绝不放松。
4. 严格的体积、精度与内存红线：
   - 单模型通过 `--quantize auto` 在 FP16 与 W8A16 INT8 间自动优选（仅当 INT8 满足门禁且核心指标掉点 `< 1%` 时晋级 INT8，否则保留 FP16）；
   - V1 体积控制在 2.5～7.5 MB，主探测竖屏模型控制在 6～10 MB；按需懒加载并在连续空闲步数后自动卸载，确保不触发真机 jetsam。
5. 纯净数据、跨 App 泛化与许可合规红线：
   - 纯净原图红线：正式上线模型严禁仅用叠画了绿/红调试框和底部字幕条的截图训练（防止 shortcut learning），统一使用 `peregrine-shots/raw/` 无框原图（`--shots change/all` 已默认同步落盘）；
   - 跨 App 泛化验证（Unseen App Holdout）：数据集除按 `run_id` 切分外，评测阶段须支持按 `bundle_id` 隔离留出未参与训练的 App 作为 `val/gold` 泛化验证集，避免模型只记住单款 App 皮肤；
   - 商用许可与架构边界：模型骨干与训练代码坚持 BSD-3-Clause / Apache-2.0 / MIT 许可（不直接引入 AGPL-3.0 的 Ultralytics YOLO 权重/源码进闭源交付）；保留现有原生 XCTest Runner（不退回 WDA HTTP 桥接）；云端多模态模型绝不进入常规每步热循环。
   - 每个版本绑定离线 `labels_gold/` 验证门禁与真机双盘（常规 App + 游戏/重广告 App）回归验收。

---

## 二、分阶段演进路线图

```mermaid
flowchart LR
    V1["V1 基础兜底闭环<br/>7类图标 + 广告关闭<br/>+ 蒸馏/自动量化飞轮"] --> V2["V2 半主探测与安全深化<br/>竖屏输入 + 14类主探测<br/>+ 慢AX/自绘页灰度接管"]
    V2 --> V3["V3 Visual-First 主探测<br/>Fast/Verify/System三档管线<br/>+ 视觉缺陷自动发现"]
    V3 --> V4["V4 单骨干多任务终态<br/>共享整屏场景分类头<br/>+ 跨语种零词库泛化"]
```

### V1：最小高收益闭环（宿主、蒸馏与自动量化管线已就绪）
- 目标：打通游戏 / 纯自绘 / 重广告 App 的“看得见纯图标、关得掉纯图广告、不误点广告角标”。
- 模型规格：`SSDLite320-MobileNetV3-Large`（BSD-3-Clause，CoreML 内置动态 `shapeRange` NMS，`--quantize auto` 自动在 FP16 / W8A16 INT8 间优选）。
- 7 个标准类别：
  - 可操作类：`close_icon`、`skip_icon`、`back_icon`、`icon_button`、`play_pause`、`more_menu`
  - 安全屏蔽类：`ad_badge`（强制不点击）
- 配套能力：`PGVisualFingerprint`（Apple Vision 零体积语义去重）、`PGVisualIconDetector`（懒加载 + 64 步空闲卸载 + IoU 去重）、`PGAdVisualClose` 视觉关闭回退、`PEREGRINE_SHOTS_RAW` 默认纯净原图采集。
- V1 随行工程底座（P0，随模型上线同步补齐）：
  - 端侧推理遥测（`observation_visual`）：对标 `observation_ocr`，结构化记录每次 CoreML 推理耗时、命中数、计算单元（ANE/GPU/CPU）及内存波动，汇总进 `perf-report.txt`，为 V2/V3 切主探测提供硬数据；
  - 方向与坐标系一等公民化：在 `PGStepScreen` 与 `PGVisualIconDetector` 显式携带 `orientation` 与 `coordinate_space`，统一「像素 ↔ 点坐标 ↔ 横竖屏旋转」单一转换入口，避免横屏游戏/异形屏下视觉框与系统弹窗坐标错位；
  - 按 App（Bundle ID）隔离泛化验证：在 `extract_shots_dataset.py` / 评估脚本中支持 Unseen App Holdout，确保离线指标真实反映跨 App 泛化能力。

### V1.5：离线多模态提效（P1，端侧快感知 + 离线慢思考）
- 目标：发挥云端多模态 VLM 的复杂语义理解优势，同时对真机探索热循环保持 0 延迟侵入。
- 核心能力：
  - 离线半自动金标：对 `gold_review/` 难例截图（特别是 `ad_badge / close_icon / skip_icon`）用 VLM 做初筛与类别核验，大幅压缩人工精标耗时；
  - 跑后疑难自动归因：针对单轮运行中出现的 `cycle_recovery`、`form_exit_exhausted`、`pulse_stalled` 关键帧离线聚合诊断，直接产出「卡在什么页面、为什么卡住」的可执行根因摘要；
  - （可选 V2.5）极低频在线脱困：仅当 Runner 连续多轮重启/常规脱困仍死锁在未知引导页时，才由宿主侧异步触发一次 VLM 脱困建议，绝不进入常规步进循环。

---

### V2：主探测类别扩充、竖屏分辨率升级 & 慢 AX 页面灰度接管
- 目标：解决两个核心瓶颈——① 纯图/自绘页面上的防踩雷与手势区分；② 为切换主探测模型补齐通用交互控件与竖屏小目标精度。
- 输入比例与紧凑模型架构（历史 V2 阶段 → 现役 V6 Pure-ANE + 可选精判器）：
  - 由正方形 `320×320` 升级为贴合 iPhone 9:19.5 屏幕的竖屏输入（`384×640`），避免高度被过度压缩导致列表项与顶栏小图标粘连；
  - V2 阶段采用原生 BSD-3-Clause `RetinaNet-EfficientNet-B0-FPN128`（`5.89 MB`）验证了统一 15 类架构并下线了 V1 过渡分类器；现役生产已进一步升级为 V6 Pure-ANE（6.21 MB）+ 可选原生裁剪精判器（1.63 MB，0.17 ms），详见文末 V6 晋升记录。
  - R4 纯图浮层分类已落地：`PGStepScreen.visualEvidence` → `PGOverlayCloseResolver` → `PGOverlayRules +kindForVisualDetections:` 已上线，用于无文字纯图广告与付费墙的视觉门禁分类。
- 类别体系升级至三层 15 类（与 `tools/vision/taxonomy.py` 现役 V2 契约一致；`drag_control`、`oauth_icon` 留作后续版本按需扩展）：
  | 层级 | 现役类别 | Runner 侧消费策略 |
  |---|---|---|
  | 通用交互层（主力探索） | `button_text`、`icon_button`、`tab_item`、`list_card`、`text_input`、`toggle_switch` | 独立支撑全屏点击、Tab 广度切换、输入框 `TYPE` 与开关切换 |
  | 导航脱困与媒体层 | `close_icon`、`skip_icon`、`back_icon`、`more_menu`、`play_pause`、`popup_modal` | 优先弹窗内脱困、关闭插屏广告、返回导航与播放控制 |
  | 安全护栏层（硬拦截） | `ad_badge`、`purchase_cta`、`destructive_icon` | 接入 `PGOverlayGate` / `PGActionSafety` 直接拦截或降权，防纯图误购与破坏性操作 |
- 灰度接管策略：优先在无 AX 节点或AX 拉取耗时 > 400ms 的页面自动切换为视觉主探测，做 1h A/B 对比验证。
- Unified UI State 统一观测层与跨平台中立：
  - 将 `PGStepScreen` 中分散的 AX 节点、`pixelFallback`、OCR 文本与 CoreML 检测框收敛为统一观测契约（`source: ax / ocr / vision / ax+vision`、`confidence`、`role`、`bounds`、`orientation`），使 `PGModel` 与各 Gate 面向 UIKit / SwiftUI / WebView / Unity / Cocos2d 消费同一套数据结构，持续降低单 App 规则补丁成本；
  - 训练脚本、标注 Schema 与门禁评估保持平台中立（iOS 导出 `.mlmodelc`，未来如扩展 Android 可复用同一套数据资产导出 LiteRT / TFLite）。
- 验收标准：`close_icon` P≥0.90 / R≥0.80；`purchase_cta` / `destructive_icon` R≥0.85；纯图付费墙与充值弹窗误触率为 `0`。

---

### V3：Visual-First Hybrid 主探测管线 & 视觉缺陷自动发现
- 目标：在 V2 精度达标后，正式将视觉模型升格为常规主探测路径，并在探索过程中同步产出 UI 视觉缺陷报告。
- Visual-First 三档自适应主探测管线：
  1. Fast Path（~80% 常规步骤，~15ms）：截屏 → `PGVisualFingerprint` 判重 → 主视觉模型（ANE）直接输出全屏可交互节点 → `PGModel` 决策点击，跳过慢速全量 AX 树拉取；
  2. Verify Path（首次进入新屏 / 命中 `purchase_cta`、`destructive_cta` 或疑似付费墙）：仅对关键候选框做局部裁剪 + Apple Vision OCR（~30ms）做文字安全二次核验，保住 0 误购/0 破坏性操作红线；
  3. System Path：`SpringBoard` 系统权限弹窗、系统分享/支付 Sheet 仍由 `PGAlertGate` 走 AX 处理（极快且稳定）。
- 视觉缺陷自动发现（与 `crash-report.md`、`perf-report.txt` 组成三合一报告）：
  | 缺陷类 | 触发条件与判定规则 | 产出证据 |
  |---|---|---|
  | `broken_image` | 检出裂图 / 加载失败占位图标（置信度 ≥ 0.80） | `visual_defect_detected` + 证据截图 |
  | `loading_spinner` | 连续 ≥ 3 步（约 10s）同屏检出加载菊花且无推进 | `visual_defect_detected (kind=infinite_loading)` |
  | `error_illustration` | 检出纯图 404 / 断网 / 空态报错插画 | `visual_defect_detected (kind=error_surface)` |
  | `blank_or_glitch` | 结合黑白屏占比 + 视觉异常特征判定白屏/花屏 | `visual_defect_detected (kind=blank_or_glitch)` |

---

### V4：单骨干多任务整屏场景分类 & 跨语种零词库泛化
- 目标：摆脱对多语种关键词表的强依赖，一次前向同时产出控件检测与整屏语义场景。
- 架构设计：
  - 在主视觉骨干上挂一个极轻量全局分类头（增加体积 `< 0.2 MB`、额外耗时 `< 1ms`），整屏输出场景概率：
    `normal` / `paywall` / `ad_interstitial` / `onboarding` / `login_wall` / `loading_or_blank` / `error_broken`。
  - 双轨融合原则：
    - 高置信度（≥ 0.85）视觉场景概率作为 `PGOverlayGate` / `PGEntryWallGate` 的增量正信号；
    - 绝不用视觉分类覆盖或放宽已有 AX/OCR 词库命中的高危拦截。

---

## 三、自动化数据飞轮与持续迭代闭环

由 `tools/vision/vision_flywheel.py`（加 `--unified` 时调用 `train_unified_detector.py`，默认调用 `train_icon_detector.py`；V6 路线由 `train_v6_ane_detector.py` 独立执行）驱动以下 6 步正循环：

1. 纯净原图采集：真机跑测开启 `--shots change` 即可默认同步保存 `peregrine-shots/raw/` 无框原图与 `index.jsonl`。
2. 困难帧挖掘与去重入库：`extract_shots_dataset.py --raw-only` / `vision_flywheel.py` 优先抽取 `raw/` 帧（结合 `app_ax_unavailable` / `cycle_recovery` / `blind_grid` 事件高优排序），用 Pillow dHash 去重并导出 `shot_meta.json`。
3. 教师蒸馏 + 规则融合 + 金标保护：`prelabel_dataset.py` 用教师模型（`rfdetr` / `yolo` / `json`）预标并自动融合 `shot_meta.json` 规则框，输出 `prelabel_scores.json` 软置信度；人工精标存入 `labels_gold/{train,val}/`，永不被自动覆盖。
4. 业务加权蒸馏与 CoreML 导出：`train_unified_detector.py`（共享 `coreml_export_eval.py`）支持样本加权与 `--quantize auto` 在 FP16/INT8 间自动择优；现役 V6 主检测器 `train_v6_ane_detector.py` 直接导出 W8A16 INT8 CoreML 模型。
5. 单调晋级与自动收敛停止：仅当新模型通过 `close_icon` 门禁且 `macro_f1` 净提升 `>= +0.5%` 才晋级；连续收敛达标（`macro_f1 >= 0.88`、`close_icon F1 >= 0.90`）后自动停止重训。
6. 真机双盘回归验收：
   - 常规 App 盘（DemoFood + 番茄小说）：确认动作数、0 崩溃、0 超时、内存峰值无回退；
   - 增量目标盘（游戏 / 自绘 / 重广告 App）：确认覆盖页面族、有效点击率与广告关闭成功率明确提升。

---

## V3 离线教师 Stage-1 盲测结论（2026-12-26，Colab T4，66 张公开 Gold Val）

在同一份 66 张未见过公开 App 的 `labels_gold/val`（0 自研 App）上，横向盲测了 5 种离线教师路线：

| 离线教师路线 | `macro_f1` | `gt_macro_f1` | `close_icon` (P / R / F1) | `skip_icon` (R / F1) | 结论 |
|---|---:|---:|---|---|---|
| `UI-TARS-1.5-7B`（原生） | 0.0000 | 0.0000 | 0 / 0 / 0 | 0 / 0 | 淘汰（仅输出单步点击坐标，不支持多框检测） |
| `OmniParser V2 + Qwen2.5-VL-7B` SoM | 0.0695 | 0.0744 | 0 / 0 / 0 | 0.357 / 0.333 | 淘汰（OmniParser 偏桌面/Web，iOS 提框召回仅 24%，`close_icon` 0/8） |
| `Qwen2.5-VL-7B`（原生全图出框） | 0.1090 | 0.1168 | 0.07 / 0.375 / 0.12 | 0.429 / 0.39 | 淘汰（7B VLM 不擅长密集全图画框，`button_text` 召回仅 5.5%） |
| 现网学生 V2.3（`RetinaNet-EffNetB0`） | 0.2971 | 0.3183 | 0.154 / 0.40 / 0.22 | 0.214 / 0.27 | 现网基线 |
| `RF-DETR` 原始提框（类无关召回 98.56%） | 0.3284 | 0.3519 | 0 / 0 / 0 | 0 / 0 | 定位极强，缺稀有/安全类语义升级 |
| RF-DETR + Qwen2.5-VL Crop-Grid + Pass-2 224×224 YES/NO + RapidOCR | 0.4557 | 0.4883 | 0.625 / 0.625 / 0.625 | 0.929 / 0.553 | V3 Stage-1 达标胜出（`colab_crop_grid_refiner.py`） |

核心经验：
1. 7B VLM 绝不适合直接做全图密集检测，但做 RF-DETR 精准提框 + 1.8× 放大裁切 4×4 网格初筛 + 224×224 单框 YES/NO 复核 + RapidOCR 文本融合 既保留 98.56% 像素级定位，又把 `close_icon` 精度拉升到 0.625（FP 从 30 砍到 3）、`skip_icon` 召回拉升到 92.9%（13/14）。
2. 下一步可直接用 `tools/vision/colab_v3_stage2_stage3.ipynb` 上传纯公开训练集 `colab_stage2_public_ios1k.zip`（688 张 `ios1k` 公开 App Store 截图，0 自研 App）完成 Stage 2 批量精标 + Stage 3 T4 CUDA 训练，下载 `.pt` 回 Mac 跑 `--export-only` 与 Gate-4 验收。

---

## V3.1 / V3.2 真机蒸馏实测（2026-12-26/27，A100 40GB / L4 24GB → Mac CoreML）

在同一份 66 张未见过公开 App 的 `labels_gold/val` 上完成 4 组端到端蒸馏实验（全部导出 W8A16 INT8 `.mlmodelc`）：

| 版本 | 训练数据 | 输入 / 预处理 | 体积 | `macro_f1` / `gt_macro_f1` | `close_icon` (P / R) | `skip_icon` (P / R) | `play_pause` (P / R) | Gate-4 |
|---|---|---|---:|---:|---|---|---|---|
| 现网 V2.3 | ~5,400 真机 + 85 Gold | `384×640` ScaleFill | 5.89 MB | 0.2971 / 0.3183 | 0.154 / 0.400 (3/8) | 0.375 / 0.214 (3/14) | 0.071 / 0.125 (1/13) | 现网基线 |
| V3-688 | 688 `ios1k` + 19 Gold | `384×640` ScaleFill | 5.89 MB | 0.1337 / 0.1433 | 0.200 / 0.375 (3/8) | 0 / 0 | 0 / 0 | 拦截（域偏移） |
| V3.1-384 | 2,029 真机 + 85 Gold (`18.1%`) | `384×640` ScaleFill | 5.89 MB | 0.2838 / 0.3040 | 0.333 / 0.625 (5/8) | 0.455 / 0.357 (5/14) | 0.500 / 0.231 (3/13) | 拦截（保留备查） |
| V3.1-512-LB | 2,029 真机 + 85 Gold | `512×512` Letterbox | 5.92 MB | 0.1907 / 0.2043 | 0.111 / 0.375 (3/8) | 0 / 0 | 0 / 0 | 拦截（竖屏像素腰斩） |
| V3.2-384 | 4,831 真机 + 85 Gold (`12.6%`) | `384×640` ScaleFill | 5.89 MB | 0.2558 / 0.2741 | 0.150 / 0.375 (3/8) | 0.200 / 0.286 (4/14) | 0 / 0 | 拦截（Gold 被稀释） |

实证教训：
1. 端侧自适应 Letterbox 优于 `512×512` 正方形输入：竖屏 `9:19.5` 塞进 `512×512` 灰边后有效画面仅 `236×512`（像素减半），导致小图标掉点；端侧 `PGVisualIconDetector.m` 现已内置双向对称自适应 Letterbox（竖屏吃满 `384×640`，横屏/折叠屏/iPad 自动 Letterbox）。
2. 7B VLM 教师 + 85 帧 Gold 存在硬天花板（`~0.30`）：7B 教师自身稀有类精度仅 `0.40–0.625`，在不扩充 Gold 的前提下把自动标注从 2,029 扩到 4,831 反而稀释了 `gold_ratio`（`18.1% → 12.6%`），证明瓶颈已从「数据量」彻底转移到「教师精度与 Gold 规模」。

---

## V4 打穿天花板规划（目标：`macro_f1 ≥ 0.45–0.55`、Gate-4 `close P≥0.90 / R≥0.80`）

1. 阶段 1 — 旗舰教师替代 7B VLM（最高杠杆，先破教师上限）：
   - 将 `colab_crop_grid_refiner.py` 的 Pass-1/Pass-2 后端升级为 旗舰多模态教师（优先 Gemini 2.5 Pro / Flash Batch API，或在 Colab A100 上跑 Qwen2.5-VL-72B-AWQ / Int4），先把 66 张 Gold Val 教师盲测从 `0.4557` 拉到 `≥ 0.70+`（`close_icon P≥0.90, R≥0.80`）。
2. 阶段 2 — 主动学习扩充 Gold 训练集（85 帧 → 350–500 帧）：
   - 用 `V3.1-384` 与旗舰教师在 2,029 帧真机图上的高分歧样本（Disagreement Mining）自动生成高价值裁切拼图，人工仅需快速抽检 15–20 分钟即可将 `labels_gold/train/` 从 85 帧扩充到 350–500 帧（重点补齐 `close_icon` / `skip_icon` / `purchase_cta` / `ad_badge` / `more_menu` 与纯负样本硬负例）。
3. 阶段 3 — 骨干与分辨率升级（A100 剩余 370+ CCU）：
   - 在高纯度 V4 数据上对比 `EfficientNet-B0 (384×640)` vs `EfficientNetV2-S (448×768)`（`--backbone efficientnet_v2_s --img-w 448 --img-h 768`，ANE 延迟仍压在 ~18–22 ms，小图标像素面积 +36%），同时引入 Hard-Negative Mining 专门压低 `purchase_cta` / `close_icon` 误报。
4. 阶段 4 — Gate-4/5/6 严格验收与晋升：
   - 必须通过 66 张 Gold Val Gate-4（`close P≥0.90, R≥0.80`, `size ≤ 10 MB`）+ Gate-5 肉眼抽检 + Gate-6 真机双轨验证（含横屏/折叠屏自适应 Letterbox 实测），才替换 `Peregrine/peregrine-runner/resources/PGVisualIconDetector.mlmodelc`。

---

## V6 Pure-ANE + Native-Crop Icon Refiner V3 正式晋升记录（2026-12-27）

为同时解决 RetinaNet 瓶颈与 D-FINE Transformer Decoder 在 Apple Neural Engine 上的算子不兼容问题（`TopK` / `grid_sample` 触发 `ANECCompile() FAILED`，降级 CPU 62–63 ms / Metal GPU 37.5–47 ms），我们落地并正式晋升了 V6 Pure-ANE + Refiner V3 替代 V2.3：

1. 架构与协议合规（100% Apache-2.0 / BSD，零 AGPL，零 ONNX）：
   - 主检测器（`PGVisualIconDetector.mlmodelc`，6.21 MB INT8，`384×640`）：`HGNetv2-S + HybridEncoder`（由 V5 D-FINE 权重热启动）+ `SharedDecoupledDFLHead`（128-ch DWConv，TAL + CIoU + DFL 训练，零 `TopK` / 零 `grid_sample`，NMS 候选阈值 `0.15`，16 列 64B 对齐）；脚本 `tools/vision/train_v6_ane_detector.py`。
   - 原生分辨率图标精判器（`PGVisualIconRefiner.mlmodelc`，1.63 MB INT8，`64×64` 原图裁切，0.17 ms 纯 ANE）：`MobileNetV3-Small`，经置信学习清洗与合成数字/网格硬负例训练；脚本 `tools/vision/train_icon_refiner.py`。端侧为可选挂载（缺失时平滑降级单检测器），总打包体积 `7.84 MB`（≤ 10.0 MB 红线）。
2. 数据净化与同口径 Gate-4 验收（修复版 `GoldVal66`，端侧阈值 `det=0.35 / prop=0.15 / ref=0.92`）：
   - 2,715 个稀有/安全类候选框全量视觉复核，清洗 1,174 个噪声框（43.2%），构建 `dataset_v4_curated`（2,076 训练帧 + 85 Gold Train × 10，0 `VAL_APPS` 泄漏）。
   - V6 + Refiner V3 vs 现役 V2.3：
     - `gt_macro_f1`：`0.4010` vs `0.3365`（+6.45 pts；INT8 相对 FP16 `0.3959` 零精度损失）
     - `close_icon`：`P=0.900 / R=0.818`（TP=9, FP=1, FN=2） vs `P=0.273 / R=0.273`（严格通过 Gate-4 `≥0.90 / ≥0.80`）
     - `back_icon`：`P=0.909 / R=0.690` vs `P=0.731 / R=0.655`（误报降 71%）
     - `popup_modal` / `more_menu` / `button_text` / `tab_item` 全线显著提升；`ad_badge` / `purchase_cta` 误报分别从 9/18 压降至 0/1。
3. 29 款真机全场景验收（iPhone 15 Pro Max，iOS 18.6.2）：
   - 覆盖 `smoke-3apps`（3/3 PASS）+ `extended-6apps`（6/6 PASS）+ `soak-20apps-20m`（20 款 × 20 分钟、7h08m 长跑：11 PASS / 9 WARN / 0 FAIL）：
   - 0 次 `ANECCompile` / `MILCompiler` 报错（100% 纯 ANE 执行），真机视觉中位延迟 `9–20 ms`（DemoArt `12 ms` 优于 V2.3 的 `17.5 ms`，横屏游戏 贪吃蛇 / Among Us / UNO 走 Letterbox 仅 `9–13 ms`），28/29 款 0 次 `>= 100 ms` 尖刺；
   - 0 Crash / 0 Jetsam / 0 误购点击（累计准确框出 32 次 `purchase_cta` 且 0 次误点）。
4. 后续 V7 飞轮方向：
   - 从 29 款真机长跑截图继续定向挖掘 `ad_badge` / `purchase_cta` / `skip_icon` 真阳性样本，进一步补齐文字型长尾标签的纯视觉召回。
