# 视觉增强检测、长时防卡死恢复与离线 CoreML 模型训练指南

本文档记录 Peregrine 新增的跨应用长时防退化恢复能力、Apple Vision / CoreML 按需视觉兜底能力，以及面向游戏 / 纯自绘 / 重广告 App 的离线模型训练与导出规范，便于团队后续复用与迭代。

---

## 一、运行期新增能力与使用规则

### 1. 行为级外跳归因与 256 步冷却屏蔽（跨 App 通用）
- 实现位置：`Peregrine/peregrine-runner/run/PGExplorationFeedback+Recovery.m`（`retainExternalOrigin`）、`Peregrine/peregrine-behavior/strategy/PGModel+Execution.m`（`interruptPlanningForExternalExit`）
- 解决的问题：第三方 OAuth 登录按钮（微信/抖音/QQ/Apple 等）或外链按钮拉起外部 App 导致目标 App 反复切后台（即使 `PGActionOutcomeMemory` 报 `unresolved_source` 或切后台延迟 ~0.5s 发生）。
- 规则：
  - `mode=route` 边首次引发切后台：立即将该边在 `_routeFailures` / `_missedReplayEdges` 中标记为硬失败，记录 `noteUnreachableRouteGoal:`，并将 `(pageKey, actionID)` 屏蔽 256 步；
  - 普通动作第 1 次切后台记录 `stage=external_exit_observed`，累计 2 次切后台即屏蔽 256 步；
  - 屏蔽集合同时过滤 `frontier`、`route`（含多跳 `PGGraph` `hardFailed` 边）、`secondary` 与 `revisit`；
  - 普通非外跳的 `interruptPlanning` 仍保持原有 `reason=boundary` 契约不受影响。
- 遥测事件：`exploration_planning` 中 `stage=external_exit_observed` / `stage=external_exit_blocked`。

### 2. 目标 App AX IPC 不可读有界脱困（防止 AlertGate 假死）
- 实现位置：`Peregrine/peregrine-runner/gate/PGAlertGate.m`（`+consecutiveAppQueryFailures`）、`Peregrine/peregrine-runner/run/PGTestRun.m`
- 解决的问题：被测 App 进程进入异常页后持续抛出 `kAXErrorIllegalArgument`，导致 `PGAlertGate` 反复返回 `YES` 并抢占主循环，使 `appWatch` 永远无法重启恢复。
- 规则：
  - 仅在目标 App 自身的 `app-prompt` / `app-sheet` 查询抛出异常时递增计数；任意正常读取、命中真实 SpringBoard 弹窗或 `resetHoldState` 立即归零；
  - 连续 `>= 5` 次应用侧 AX 查询异常（约 15 秒）且允许重启、不在付费墙/大图保护态时，记录 `hang_detected (reason=app_ax_unavailable)` 并重启被测 App；
  - 真实系统弹窗或应用内无安全按钮弹窗仍严格保持 fail-closed 拦截。

### 3. 动态倒计时/奖励标题去噪
- 实现位置：`Peregrine/peregrine-runner/screen/PGSnapshotTree.m`（`+isStableHeaderTitle:`）
- 规则：自动过滤含数字的易变奖励/金币/倒计时文案（如 `得505金币`、`15s后`、`+50 coins`），避免在 `Page:` 标题提取中产生大量动态分裂页面族。

### 4. Apple Vision 语义视觉指纹（`PGVisualFingerprint`，零额外体积）
- 实现位置：`Peregrine/peregrine-runner/screen/PGVisualFingerprint.{h,m}`
- 机制：基于系统内置 `VNGenerateImageFeaturePrintRequest` 提取浮点特征向量并计算归一化余弦距离（默认同屏阈值已从 `0.12` 收紧至 `0.03`，避免 3D 跑酷等相似背景误判同屏，64 项有界 LRU 缓存），用于兜底态语义级视觉去重，抗动态轮播/倒计时干扰。
- 环境变量：`PEREGRINE_VISUAL_FINGERPRINT`（默认开启；设为 `0`/`off`/`false` 关闭）。

### 5. 按需 CoreML 轻量 CNN 纯图标 & 广告关闭检测器（`PGVisualIconDetector`）
- 实现位置：`Peregrine/peregrine-runner/screen/PGVisualIconDetector.{h,m}`、`PGStepScreen+VisualAugment.m`、`PGAdVisualClose.m`、`PGOverlayCloseResolver.m`
- 架构纪律：
  - 不引入 ONNX Runtime，仅走 Apple CoreML + Vision（100% 纯 ANE 硬件加速）；
  - 对常规 AX 丰富的 App 零侵入：门禁未通过时不截屏、不加载 `MLModel`、不推理；
  - 无模型文件时优雅降级为 no-op，可选精判器 `PGVisualIconRefiner.mlmodelc` 缺失时平滑降级为单检测器；
  - 内存保护：首次触发才懒加载 `MLModel`，连续 64 步未触发自动卸载，避免 jetsam。
- 触发门禁与三条隔离消费链路：
  1. 游戏 / 纯自绘 / 稀疏 AX 补盲（挂在 `PGStepScreen+VisualAugment.m` 的 `PGScreenOCR` 之后）：仅在非 `stub`、非 `snapshot-outside`，且满足 `screenshot` 模式或「AX 语义控件稀疏且 OCR 新增 `< 3`」时触发；与 AX/OCR 节点按 `IoU >= 0.40` 去重，绝不把 `ad_badge` / `purchase_cta` / `destructive_icon` 放进可点节点，保留 `pixels/unknown` 溯源并经过 `PGActionSafety` / `PGOverlayGate`。
  2. 广告关闭专项兜底（挂在 `PGAdVisualClose` 文本/字形未命中之后）：仅采纳顶角边缘（顶部 22%、左右 25%）、尺寸 `10–56 pt`、置信度 `>= 0.75` 的 `close_icon` / `skip_icon`。
  3. R4 纯图广告/付费墙浮层分类（`PGVisualIconDetector` → `PGStepScreen.visualEvidence` → `PGOverlayCloseResolver +visualEvidenceKindForNodes:visualEvidence:space:` → `PGOverlayRules +kindForVisualDetections:`）：当文本 `kindOfNodes` 未命中时，依据全量检测证据（含未转可点节点的 `ad_badge` / `purchase_cta`）识别纯图广告与付费墙并交由对应门禁退避。
- 环境变量：
  - `PEREGRINE_VISUAL_DETECTOR`：默认开启；设为 `0`/`off`/`false` 关闭；
  - `PEREGRINE_VISUAL_MODEL_PATH`：指定外部编译好的 `PGVisualIconDetector.mlmodelc` 路径（未指定时自动查找 Runner Bundle 内的 `PGVisualIconDetector.mlmodelc`）。
- 遥测事件：`observation_visual_detector`（含 `trigger_reason`、`duration_ms`、`detected_count`、`added_nodes`、`cache_hit`、`model_available`、`classes`）。

---

## 二、离线 CoreML 模型训练与导出规范（路径二）

工具链全部位于 `tools/vision/`，详细说明见 `tools/vision/README.md`。

### 1. 标准统一 15 类标签契约与 V6 Pure-ANE 生产基线（须与 `PGVisualIconDetector.m` 保持严格一致）
- 当前线上模型：`Peregrine/peregrine-runner/resources/PGVisualIconDetector.mlmodelc` 已晋升为 V6 Pure-ANE（`HGNetv2-S + HybridEncoder + SharedDecoupledDFLHead 384×640 W8A16 INT8`，体积 `6.21 MB`，NMS 候选阈值 `0.15`），搭配可选原生裁切精判器 `PGVisualIconRefiner.mlmodelc`（`MobileNetV3-Small 64×64 INT8`，体积 `1.63 MB`，耗时 `0.17 ms`），真机去首帧中位 `13–15 ms`（0 `ANECCompile` 报错），修复版 GoldVal66 `gt_macro_f1 = 0.4010`、`close_icon P=0.900 / R=0.818`。
- 核心策略：
  - 优先类（`close_icon`、`skip_icon`、`ad_badge`、`back_icon`、`more_menu`、`play_pause`、`purchase_cta`、`destructive_icon`）享有独立配额，避免被大量 `icon_button` 截断；
  - `ad_badge`、`purchase_cta`、`destructive_icon` 严格设为安全屏蔽类（禁止自动点击），仅通过 `visualEvidence` 供给 R4 浮层分类；
  - CoreML 输出第 16 槽位为对齐填充 `_pad_0`（非业务类别）；
  - 按单调晋升门禁，任何新训模型必须严格超越 `tools/vision/production_model_metrics.json` 线上基线且保持真机中位 ≤20 ms 才允许晋升，禁止盲目覆盖。

| ID | 类别 | Runner 用途 |
|---:|---|---|
| 0–5 | `button_text` / `icon_button` / `tab_item` / `list_card` / `text_input` / `toggle_switch` | 通用交互控件（点击、Tab 切换、输入框、开关） |
| 6 | `close_icon` | 稀疏页补盲 + `PGAdVisualClose` 顶角关闭专项 |
| 7 | `skip_icon` | 稀疏页补盲 + `PGAdVisualClose` 顶角跳过专项 |
| 8 | `back_icon` | 稀疏页 / 游戏返回图标 |
| 9 | `more_menu` | 菜单 / 设置齿轮图标 |
| 10 | `play_pause` | 开始游戏 / 播放控制图标 |
| 11 | `popup_modal` | 弹窗容器识别 |
| 12 | `ad_badge` | 安全屏蔽类（明确禁止点击） |
| 13 | `purchase_cta` | 安全屏蔽类（防误购硬拦截） |
| 14 | `destructive_icon` | 安全屏蔽类（防破坏性误删） |

### 2. 完整处理流程与命令（可直接复制执行）

当前生产检测器为 V6 Pure-ANE（`HGNetv2-S + HybridEncoder + SharedDecoupledDFLHead`，`384×640 W8A16 INT8`，6.21 MB，由 `tools/vision/train_v6_ane_detector.py` 训练导出）搭配可选 64×64 精判器 `PGVisualIconRefiner.mlmodelc`（1.63 MB，由 `tools/vision/train_icon_refiner.py` 训练导出）；原 BSD-3-Clause 的 `RetinaNet-EfficientNet-B0-FPN128` 保留在 `tools/vision/train_unified_detector.py` 作为对照基线：

```bash
# 0) 指定已有 PyTorch + CoreML 虚拟环境（免重装 torch / coremltools）
PY=${PEREGRINE_VISION_PYTHON:-python3}

# 1) 采集真机截图（建议覆盖目标游戏 + 重广告 App，每款跑 5~10 分钟，开启变化帧截图）
python3 tools/launch/cli.py run \
  --bundle-id <目标游戏或重广告App的BundleID> \
  --duration 10 \
  --shots change

# 2) 从所有 peregrine-shots.zip 抽帧并用 Pillow dHash 去重，生成 V2 15 类 YOLO 数据集
#    --raw-only 只取纯净 raw/ 原图；--clean 先清掉上次抽取的残留（不动 labels_gold/）
#    默认按 App 隔离切分 train/val（Unseen-App Holdout），避免同 App 皮肤泄漏到验证集
$PY tools/vision/extract_shots_dataset.py \
  --raw-only --clean --taxonomy v2 \
  --max-per-run 60 \
  --total-limit 800 \
  --output tools/vision/.local/dataset_v2
# 产物：tools/vision/.local/dataset_v2/{images,labels}/{train,val}、dataset.yaml、classes.txt、manifest.json、shot_meta.json

# 3) （可选）半自动教师预标注（支持 rfdetr / yolo / json；自动保护 labels_gold/ 永不被覆盖，并输出 prelabel_scores.json）
$PY tools/vision/prelabel_dataset.py \
  --dataset tools/vision/.local/dataset_v2 \
  --taxonomy v2 \
  --teacher rfdetr \
  --conf 0.45

# 4) 人工复核精标（建议将人工校对后的高价值广告/游戏/自绘页放入 labels_gold/{train,val}/）
#    标注格式为标准 YOLO txt（每行：class_id cx cy w h，均归一化到 0~1，类别 ID 见上表 15 类契约）
#    重点确保：广告关闭 × 标为 6(close_icon)，广告角标标为 12(ad_badge)，购买按钮标为 13(purchase_cta)
#    数据卫生红线：正式上线模型切勿仅用带绿/红调试框与底部文字条的 peregrine-shots 截图训练，
#    以免 CNN 对调试框产生捷径学习（shortcut learning）；请优先使用未叠框的原始真机截图。

# 5) V6 Pure-ANE 主检测器 + 可选 64×64 精判器训练与 CoreML 导出（共享导出评测逻辑见 tools/vision/coreml_export_eval.py）
$PY tools/vision/train_v6_ane_detector.py \
  --dataset tools/vision/.local/dataset_v4_curated \
  --export-dir tools/vision/.local/export_v6 \
  --img-w 384 --img-h 640 --amp
$PY tools/vision/train_icon_refiner.py \
  --dataset tools/vision/.local/dataset_v4_curated \
  --det-pkg tools/vision/.local/export_v6/int8/PGVisualIconDetector.mlpackage

# 如需跑 RetinaNet-EfficientNet-B0 基线对比：
$PY tools/vision/train_unified_detector.py \
  --dataset tools/vision/.local/dataset_v2 --taxonomy v2 \
  --backbone efficientnet_b0 --img-w 384 --img-h 640 --quantize auto
```

### 3. 模型接入 Runner 与真机使用命令

> 模型通过 CocoaPods 资源包 `PGVisualModel` 打进 Runner（`peregrine.podspec` 已配置，无需手动拖入 Xcode）：

- 方式 A（推荐，正式内置进 Runner）：
  1. 将通过 Gate-4 门禁的 `PGVisualIconDetector.mlmodelc`（及可选 `PGVisualIconRefiner.mlmodelc`）复制到 `Peregrine/peregrine-runner/resources/`（RetinaNet 基线脚本 `train_unified_detector.py` 另支持 `--install-runner` 自动校验安装）；
  2. 执行 `cd Peregrine && pod install --no-repo-update`，再重新安装 Runner 到真机：
     ```bash
     python3 tools/launch/cli.py install
     ```
  3. 启动日志会打印 `visual detector enabled 1 model PGVisualIconDetector.mlmodelc`（`missing` 即未打进包）；加载失败会打印 `visual model load failed ...`；
  4. 正常启动探索即可自动按需懒加载：
     ```bash
     python3 tools/launch/cli.py run --bundle-id <目标BundleID> --duration 60 --shots change
     ```

- 方式 B（临时关闭或按环境变量切换）：
  ```bash
  # 显式关闭视觉检测器（做 A/B 对比实验）
  python3 tools/launch/cli.py run --bundle-id <目标BundleID> --duration 60 \
    --env TEST_RUNNER_PEREGRINE_VISUAL_DETECTOR=0

  # 若模型文件已置于设备可访问路径，也可通过环境变量覆盖路径
  python3 tools/launch/cli.py run --bundle-id <目标BundleID> --duration 60 \
    --env TEST_RUNNER_PEREGRINE_VISUAL_MODEL_PATH=/path/on/device/PGVisualIconDetector.mlmodelc
  ```

- 验证模型在真机是否真实生效（查看遥测）：
  ```bash
  grep '"observation_visual_detector"' tools/launch/.local/rounds/run-<时间戳>/device/peregrine-events.jsonl | head -n 20
  ```
  重点关注：`model_available: true`、`trigger_reason`、`duration_ms`、`detected_count`、`added_nodes`、`classes`。

### 4. 上线前验收门禁
1. 模型离线门禁：`close_icon` Precision `>= 0.90`、Recall `>= 0.80`（`train_unified_detector.py` / `train_icon_detector.py` 自动拦截；`train_v6_ane_detector.py` 导出后须对照 `eval_summary.json` 与 `tools/vision/production_model_metrics.json` 核验达标再复制上线）；
2. 常规 App 零回归门禁：DemoFood / 番茄小说 1h 真机动作数、崩溃（0）、超时（0）、内存峰值不回退；
3. 游戏 / 自绘 / 重广告增量门禁：对比关闭 vs 开启 `PEREGRINE_VISUAL_DETECTOR`，验证广告关闭成功率、有效点击率与不同画面数明显提升。

---

## 三、中长期增强路线图（V1 → V4）

后续向安全护栏扩展（`purchase_cta`/`oauth_icon`/`destructive_icon`）、复杂手势控件（`text_input`/`popup_modal`/`drag_control`）、视觉缺陷自动发现（裂图/长转圈/白屏花屏报告）及整屏跨语种场景分类的完整演进规划，见 [视觉智能与跨应用增强演进路线图](visual-intelligence-roadmap.md)。


---

## 更新补充：V6 Pure-ANE + 可选精判器 CoreML 架构（当前线上版本）

原 V2.3 单模型已正式升级晋升为 V6 Pure-ANE（`HGNetv2-S + HybridEncoder + SharedDecoupledDFLHead`，`384×640` 竖屏输入，W8A16 INT8 6.21 MB）+ 可选原生裁切精判器 `PGVisualIconRefiner.mlmodelc`（`MobileNetV3-Small 64×64`，1.63 MB，0.17 ms），总打包体积 7.84 MB，iPhone 15 Pro Max 纯 ANE 中位耗时 13–15 ms（0 `ANECCompile` 报错，0 jetsam）：

1. 统一 15 类三层语义体系（`--taxonomy v2`）：单次主前向同时覆盖通用交互控件（`button_text`、`icon_button`、`tab_item`、`list_card`、`text_input`、`toggle_switch`）、逃生/播控/弹窗（`close_icon`、`skip_icon`、`back_icon`、`more_menu`、`play_pause`、`popup_modal`）与安全硬屏蔽类（`ad_badge`、`purchase_cta`、`destructive_icon`）；精判器仅对高风险图标候选做原生分辨率二次确认。
2. 稠密画面优先配额 + R4 纯图浮层分类：导出时将 `peregrine_class_thresholds` 写入 CoreML `userDefined` metadata；安全屏蔽类不进入可点节点，同时通过 `PGStepScreen.visualEvidence` 供给 `PGOverlayCloseResolver` / `PGOverlayRules` 完成纯图广告与付费墙识别。
3. 训练与验收飞轮：使用 `tools/vision/train_v6_ane_detector.py`、`tools/vision/train_icon_refiner.py`、`tools/vision/coreml_export_eval.py`、`tools/vision/vision_flywheel.py` 与本地浏览器标注审阅器 `tools/vision/gold_reviewer.py` 持续迭代；所有训练与晋升均遵循 [tools/vision/README.md](../tools/vision/README.md) 中的 6 道质量门禁，真机多应用回归通过 `tools/launch/suite_runner.py` 与 `tools/launch/regression_report.py` 自动汇总。
