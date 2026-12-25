# Peregrine 视觉智能与跨应用增强演进路线图（V1 → V4）

本文档规划 Peregrine 在 **V1 视觉基础设施落地之后** 的中长期演进方向，覆盖从“兜底图标检测”向 **Visual-First Hybrid 主探测架构**、视觉缺陷自动发现及整屏场景语义化的渐进升级。

---

## 一、核心架构原则（所有版本不可突破）

1. **纯 Apple 原生推理栈**：坚持 **Apple Vision + CoreML（ANE 硬件加速）**，**绝不引入 ONNX Runtime**；离线蒸馏与量化使用 PyTorch + `coremltools`，iOS 端只消费编译后的 `.mlmodelc`。
2. **吞吐与安全双底线（分阶段放量）**：
   - **V1 阶段（兜底模式）**：对 AX 界面树丰富且响应快的常规 App，视觉检测器保持按需触发（0 额外开销），不回退现有 1,000+ 动作/小时的吞吐基线；
   - **V2/V3 阶段（主探测演进）**：按 AX 响应耗时与可用性灰度切入 **Visual-First Hybrid 主探测**，以 10～18ms ANE 推理替代慢速 AX 树拉取，目标实现吞吐跃升与跨框架通用。
3. **模型只负责“看见”，规则与局部 OCR 负责“裁决”**：所有视觉检测结果保留视觉溯源标记，必须完整经过 `PGOverlayGate`、`PGActionSafety` 与 `PGTargetBinding`；高危安全护栏（付费/购买/删除/注销/外跳）只可收紧、绝不放松。
4. **严格的体积、精度与内存红线**：
   - 单模型通过 `--quantize auto` 在 **FP16** 与 **W8A16 INT8** 间自动优选（仅当 INT8 满足门禁且核心指标掉点 `< 1%` 时晋级 INT8，否则保留 FP16）；
   - V1 体积控制在 **2.5～7.5 MB**，主探测竖屏模型控制在 **6～10 MB**；按需懒加载并在连续空闲步数后自动卸载，确保不触发真机 jetsam。
5. **纯净数据、跨 App 泛化与许可合规红线**：
   - **纯净原图红线**：正式上线模型严禁仅用叠画了绿/红调试框和底部字幕条的截图训练（防止 shortcut learning），统一使用 `peregrine-shots/raw/` 无框原图（`--shots change/all` 已默认同步落盘）；
   - **跨 App 泛化验证（Unseen App Holdout）**：数据集除按 `run_id` 切分外，评测阶段须支持按 `bundle_id` 隔离留出未参与训练的 App 作为 `val/gold` 泛化验证集，避免模型只记住单款 App 皮肤；
   - **商用许可与架构边界**：模型骨干与训练代码坚持 **BSD-3-Clause / Apache-2.0 / MIT** 许可（不直接引入 AGPL-3.0 的 Ultralytics YOLO 权重/源码进闭源交付）；保留现有原生 XCTest Runner（不退回 WDA HTTP 桥接）；云端多模态模型绝不进入常规每步热循环。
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
- **目标**：打通游戏 / 纯自绘 / 重广告 App 的“看得见纯图标、关得掉纯图广告、不误点广告角标”。
- **模型规格**：当前线上模型为 `RetinaNet-EfficientNet-B0-FPN128`（BSD-3-Clause，`384×640` 竖屏输入，CoreML 内置动态 `shapeRange` NMS，`--quantize auto` 自动在 FP16 / W8A16 INT8 间优选）。
- **7 个标准类别**：
  - 可操作类：`close_icon`、`skip_icon`、`back_icon`、`icon_button`、`play_pause`、`more_menu`
  - 安全屏蔽类：`ad_badge`（强制不点击）
- **配套能力**：`PGVisualFingerprint`（Apple Vision 零体积语义去重）、`PGVisualIconDetector`（懒加载 + 64 步空闲卸载 + IoU 去重）、`PGAdVisualClose` 视觉关闭回退、`PEREGRINE_SHOTS_RAW` 默认纯净原图采集。
- **V1 随行工程底座（P0，随模型上线同步补齐）**：
  - **端侧推理遥测（`observation_visual`）**：对标 `observation_ocr`，结构化记录每次 CoreML 推理耗时、命中数、计算单元（ANE/GPU/CPU）及内存波动，汇总进 `perf-report.txt`，为 V2/V3 切主探测提供硬数据；
  - **方向与坐标系一等公民化**：在 `PGStepScreen` 与 `PGVisualIconDetector` 显式携带 `orientation` 与 `coordinate_space`，统一「像素 ↔ 点坐标 ↔ 横竖屏旋转」单一转换入口，避免横屏游戏/异形屏下视觉框与系统弹窗坐标错位；
  - **按 App（Bundle ID）隔离泛化验证**：在 `extract_shots_dataset.py` / 评估脚本中支持 Unseen App Holdout，确保离线指标真实反映跨 App 泛化能力。

### V1.5：离线多模态提效（P1，端侧快感知 + 离线慢思考）
- **目标**：发挥云端多模态 VLM 的复杂语义理解优势，同时对真机探索热循环保持 **0 延迟侵入**。
- **核心能力**：
  - **离线半自动金标**：对 `gold_review/` 难例截图（特别是 `ad_badge / close_icon / skip_icon`）用 VLM 做初筛与类别核验，大幅压缩人工精标耗时；
  - **跑后疑难自动归因**：针对单轮运行中出现的 `cycle_recovery`、`form_exit_exhausted`、`pulse_stalled` 关键帧离线聚合诊断，直接产出「卡在什么页面、为什么卡住」的可执行根因摘要；
  - **（可选 V2.5）极低频在线脱困**：仅当 Runner 连续多轮重启/常规脱困仍死锁在未知引导页时，才由宿主侧异步触发一次 VLM 脱困建议，绝不进入常规步进循环。

---

### V2：主探测类别扩充、竖屏分辨率升级 & 慢 AX 页面灰度接管
- **目标**：解决两个核心瓶颈——① 纯图/自绘页面上的**防踩雷与手势区分**；② 为切换主探测模型补齐**通用交互控件**与**竖屏小目标精度**。
- **输入比例与单一统一模型架构（One-Model-Only）**：
  - 由正方形 `320×320` 升级为贴合 iPhone 9:19.5 屏幕的**竖屏输入（`384×640`）**，避免高度被过度压缩导致列表项与顶栏小图标粘连；
  - **严格坚持单一统一模型（禁止多小模型拼凑）**：采用原生 BSD-3-Clause `RetinaNet-EfficientNet-B0-FPN128`（`P3=stride-8` / `P4=stride-16` / `P5=stride-32` / `P6=stride-64`，`384×640` 竖屏输入，W8A16 INT8 约 `5.89 MB`，ANE 推理约 `13–20 ms`），**1 个 `.mlmodelc`、1 次前向推理**同时覆盖全屏宏观控件、角落小图标与安全护栏；V2 单模型过 Gate-4/5/6 后同步下线 V1 过渡期的 Stage-2 裁剪分类器 `PGVisualIconClassifier.mlmodelc`。
- **类别体系升级至三层 14 类**：
  | 层级 | 新增/保留类别 | Runner 侧消费策略 |
  |---|---|---|
  | **通用交互层（主力探索）** | `button_text`、`icon_button`、`tab_item`、`list_card`、`text_input`、`toggle_switch` | 独立支撑全屏点击、Tab 广度切换、输入框 `TYPE` 与开关切换 |
  | **导航脱困层** | `close_icon`、`skip_icon`、`back_icon`、`more_menu`、`play_pause`、`popup_modal`、`drag_control` | 优先弹窗内脱困、关闭插屏广告、滑块/摇杆映射为有界 `SWIPE`/`DRAG` |
  | **安全护栏层（硬拦截）** | `ad_badge`、`purchase_cta`、`oauth_icon`、`destructive_icon` | 接入 `PGOverlayGate` / `PGActionSafety` 直接拦截或降权，防纯图误购与外跳 |
- **灰度接管策略**：优先在**无 AX 节点**或**AX 拉取耗时 > 400ms** 的页面自动切换为视觉主探测，做 1h A/B 对比验证。
- **Unified UI State 统一观测层与跨平台中立**：
  - 将 `PGStepScreen` 中分散的 AX 节点、`pixelFallback`、OCR 文本与 CoreML 检测框收敛为统一观测契约（`source: ax / ocr / vision / ax+vision`、`confidence`、`role`、`bounds`、`orientation`），使 `PGModel` 与各 Gate 面向 UIKit / SwiftUI / WebView / Unity / Cocos2d 消费同一套数据结构，持续降低单 App 规则补丁成本；
  - 训练脚本、标注 Schema 与门禁评估保持平台中立（iOS 导出 `.mlmodelc`，未来如扩展 Android 可复用同一套数据资产导出 LiteRT / TFLite）。
- **验收标准**：`close_icon` P≥0.90 / R≥0.80；`purchase_cta` / `destructive_icon` R≥0.85；纯图付费墙与充值弹窗误触率为 `0`。

---

### V3：Visual-First Hybrid 主探测管线 & 视觉缺陷自动发现
- **目标**：在 V2 精度达标后，正式将视觉模型升格为常规主探测路径，并在探索过程中同步产出 UI 视觉缺陷报告。
- **Visual-First 三档自适应主探测管线**：
  1. **Fast Path（~80% 常规步骤，~15ms）**：截屏 → `PGVisualFingerprint` 判重 → **主视觉模型（ANE）直接输出全屏可交互节点** → `PGModel` 决策点击，**跳过慢速全量 AX 树拉取**；
  2. **Verify Path（首次进入新屏 / 命中 `purchase_cta`、`destructive_cta` 或疑似付费墙）**：仅对关键候选框做**局部裁剪 + Apple Vision OCR**（~30ms）做文字安全二次核验，保住 0 误购/0 破坏性操作红线；
  3. **System Path**：`SpringBoard` 系统权限弹窗、系统分享/支付 Sheet 仍由 `PGAlertGate` 走 AX 处理（极快且稳定）。
- **视觉缺陷自动发现（与 `crash-report.md`、`perf-report.txt` 组成三合一报告）**：
  | 缺陷类 | 触发条件与判定规则 | 产出证据 |
  |---|---|---|
  | `broken_image` | 检出裂图 / 加载失败占位图标（置信度 ≥ 0.80） | `visual_defect_detected` + 证据截图 |
  | `loading_spinner` | 连续 ≥ 3 步（约 10s）同屏检出加载菊花且无推进 | `visual_defect_detected (kind=infinite_loading)` |
  | `error_illustration` | 检出纯图 404 / 断网 / 空态报错插画 | `visual_defect_detected (kind=error_surface)` |
  | `blank_or_glitch` | 结合黑白屏占比 + 视觉异常特征判定白屏/花屏 | `visual_defect_detected (kind=blank_or_glitch)` |

---

### V4：单骨干多任务整屏场景分类 & 跨语种零词库泛化
- **目标**：摆脱对多语种关键词表的强依赖，一次前向同时产出控件检测与整屏语义场景。
- **架构设计**：
  - 在主视觉骨干上挂一个极轻量全局分类头（增加体积 `< 0.2 MB`、额外耗时 `< 1ms`），整屏输出场景概率：
    `normal` / `paywall` / `ad_interstitial` / `onboarding` / `login_wall` / `loading_or_blank` / `error_broken`。
  - **双轨融合原则**：
    - 高置信度（≥ 0.85）视觉场景概率作为 `PGOverlayGate` / `PGEntryWallGate` 的增量正信号；
    - **绝不用视觉分类覆盖或放宽已有 AX/OCR 词库命中的高危拦截**。

---

## 三、自动化数据飞轮与持续迭代闭环

由 `tools/vision/vision_flywheel.py`（及 `.agents/skills/peregrine-vision-flywheel/SKILL.md`）驱动以下 6 步正循环：

1. **纯净原图采集**：真机跑测开启 `--shots change` 即可默认同步保存 `peregrine-shots/raw/` 无框原图与 `index.jsonl`。
2. **困难帧挖掘与去重入库**：`extract_shots_dataset.py --raw-only` / `vision_flywheel.py` 优先抽取 `raw/` 帧（结合 `app_ax_unavailable` / `cycle_recovery` / `blind_grid` 事件高优排序），用 Pillow dHash 去重并导出 `shot_meta.json`。
3. **教师蒸馏 + 规则融合 + 金标保护**：`prelabel_dataset.py` 用教师模型（`rfdetr` / `yolo` / `json`）预标并自动融合 `shot_meta.json` 规则框，输出 `prelabel_scores.json` 软置信度；人工精标存入 `labels_gold/{train,val}/`，永不被自动覆盖。
4. **业务加权蒸馏与 `--quantize auto` 导出**：`train_unified_detector.py` 按金标、安全类与低置信教师样本加权训练，并同时导出验证 FP16 与 W8A16 INT8 CoreML 模型自动择优。
5. **单调晋级与自动收敛停止**：仅当新模型通过 `close_icon` 门禁且 `macro_f1` 净提升 `>= +0.5%` 才晋级；连续收敛达标（`macro_f1 >= 0.88`、`close_icon F1 >= 0.90`）后自动停止重训。
6. **真机双盘回归验收**：
   - **常规 App 盘**（DemoFood + 番茄小说）：确认动作数、0 崩溃、0 超时、内存峰值无回退；
   - **增量目标盘**（游戏 / 自绘 / 重广告 App）：确认覆盖页面族、有效点击率与广告关闭成功率明确提升。
