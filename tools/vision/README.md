# Peregrine Visual Intelligence Pipeline (V6 Pure-ANE Detector + Optional Icon Refiner)

PeregrineRunner does not bundle ONNX Runtime and runs 100% pure Apple Neural Engine (ANE) CoreML models bundled inside `PGVisualModel.bundle`:

- Primary Detector (`PGVisualIconDetector.mlmodelc`, 6.21 MB W8A16 INT8, `384×640`, 13–15 ms median on iPhone 15 Pro Max ANE): V6 Pure-ANE (`HGNetv2-S + HybridEncoder + SharedDecoupledDFLHead`, zero `TopK` / zero `grid_sample`, built-in CoreML NMS `--nms-conf 0.15`, 16-column 64B-aligned output; trained via `tools/vision/train_v6_ane_detector.py`).
- Optional Native-Crop Refiner (`PGVisualIconRefiner.mlmodelc`, 1.63 MB W8A16 INT8, `64×64`, 0.17 ms ANE): `MobileNetV3-Small` verifying high-stakes icon proposals (`close_icon` `P=0.900 / R=0.818`, `gt_macro_f1 = 0.4010`; trained via `tools/vision/train_icon_refiner.py`). Gracefully degrades to single-detector mode if absent. Total bundle size 7.84 MB (≤ 10 MB budget).
- Legacy / Baseline Trainer: `tools/vision/train_unified_detector.py` (`EfficientNet-B0 + FPN128 + RetinaNet`, `--nms-conf 0.20`) shares CoreML export/eval helpers with `tools/vision/coreml_export_eval.py` (uses `torch.load(..., weights_only=True)` and manifest taxonomy verification).
- Self-describing thresholds: Export embeds `peregrine_class_thresholds` JSON inside CoreML `userDefined` metadata; `PGVisualIconDetector.m` parses it at load time and falls back to `defaultUnifiedClassMinimumConfidences`.
- Dense-screen protection & R4 visual overlay classification: Priority safety/escape classes (`close_icon`, `skip_icon`, `ad_badge`, `back_icon`, `play_pause`, `more_menu`, `purchase_cta`, `destructive_icon`) get dedicated slots ahead of generic controls; blocked safety classes (`ad_badge`, `purchase_cta`, `destructive_icon`) are never emitted as clickable nodes, while `visualEvidence` feeds `PGStepScreen` → `PGOverlayCloseResolver` → `PGOverlayRules` for R4 image-only ad/paywall classification.

> Mandatory Quality Contract: Enforce the 6 training quality gates ( raw-only + backup, `--split-by app` unseen-app holdout, visual contact-sheet audit before training, 5s tensor parity, `eval_gold_images > 0` gate, pre-install prediction check, and dual-track real-device regression).

## Canonical V2 Classes (`tools/vision/taxonomy.py`)
15-class 3-tier taxonomy (`--taxonomy v2`):
- Actionable UI: `button_text`, `icon_button`, `tab_item`, `list_card`, `text_input`, `toggle_switch`
- Navigation / Escape / Media: `close_icon`, `skip_icon`, `back_icon`, `more_menu`, `play_pause`, `popup_modal`
- Safety / Non-clickable: `ad_badge`, `purchase_cta`, `destructive_icon`

## Quickstart

Set `PY` to your Python 3.11+ environment with PyTorch + `coremltools` installed (e.g. `PY=${PEREGRINE_VISION_PYTHON:-python3}`):

```bash
PY=${PEREGRINE_VISION_PYTHON:-python3}

# 1. Extract clean raw/ frames with Unseen-App Holdout (--split-by app)
$PY tools/vision/extract_shots_dataset.py \
  --raw-only --clean --split-by app --taxonomy v2 --max-per-run 80 \
  --output tools/vision/.local/dataset_v2

# 2. Pre-label with teacher model + Apple Vision OCR upgrade (do NOT blindly add --semantic-classify without full visual audit!)
$PY tools/vision/prelabel_dataset.py \
  --dataset tools/vision/.local/dataset_v2 --taxonomy v2 --teacher rfdetr --ocr-upgrade

# 3. Optional: import modern public iOS/mobile UI datasets (iOS-1K / MobileViews)
$PY tools/vision/import_ios_1k.py --dataset tools/vision/.local/dataset_v2
$PY tools/vision/import_mobileviews.py --zip <MobileViews.zip> --dataset tools/vision/.local/dataset_v2 --max-images 800 --max-per-app 20

# 4. Gate-2 visual audit & local browser Gold Label Reviewer (never skip!)
$PY tools/vision/gold_candidates.py --dataset tools/vision/.local/dataset_v2 --taxonomy v2 --top 24 --out tools/vision/.local/gold_review_v2
python3 tools/vision/gold_reviewer.py --dataset tools/vision/.local/dataset_v2 --port 8787

# 5. Gate-3 tensor parity check (5 seconds)
$PY tools/vision/train_unified_detector.py --taxonomy v2 --backbone efficientnet_b0 --img-w 384 --img-h 640 --smoke-parity

# 6. Train & export V6 Pure-ANE CoreML detector + optional 64x64 refiner (or baseline RetinaNet via train_unified_detector.py)
$PY tools/vision/train_v6_ane_detector.py \
  --dataset tools/vision/.local/dataset_v4_curated \
  --export-dir tools/vision/.local/export_v6 \
  --img-w 384 --img-h 640 --amp
$PY tools/vision/train_icon_refiner.py \
  --dataset tools/vision/.local/dataset_v4_curated \
  --det-pkg tools/vision/.local/export_v6/int8/PGVisualIconDetector.mlpackage

# 7. Incremental flywheel orchestration (uses train_unified_detector.py with --unified; defaults to train_icon_detector.py)
$PY tools/vision/vision_flywheel.py --unified --taxonomy v2 --dataset tools/vision/.local/dataset_v2 --auto-prelabel --train
```

## Installing into PeregrineRunner
Copy the gate-passing `PGVisualIconDetector.mlmodelc` (and optional `PGVisualIconRefiner.mlmodelc`) into `Peregrine/peregrine-runner/resources/`,
then run `cd Peregrine && pod install --no-repo-update` and rebuild `PeregrineRunner`.

## 踩坑记录与防复发清单 (Lessons Learned — V2.4–V2.6 Postmortem)

以下问题曾在 V2.4–V2.6 造成连续 3 轮训练无效回退，后续每次加数据或改训练脚本前必须逐条核对：

1. 禁止未经逐框视觉抽检直接开启 `--semantic-classify`（CLIP 零样本分类）或导入外部数据集稀有类
   - 教训：CLIP 零样本在真实 App 截图上系统性错标（VIP 皇冠 → `back_icon`、游戏 App 图标/小说封面 → `close_icon`/`play_pause`）；外部 `ios1k__` 把 142 个四宫格“Services”/头像/`+` 标成 `more_menu`，Ball Run 把 27 个 3D 数字球标成 `close_icon`。由于训练器对稀有类开启了 `2.5×–8.0×` 正样本 Focal 权重 + `WeightedRandomSampler`，少量脏标会被放大几十倍，直接导致 `more_menu` 误报从 5 暴涨到 37、`close_icon` 误报暴涨。
   - 防复发：新增真机数据默认只用 `RF-DETR + --ocr-upgrade`；任何稀有类（`close_icon`/`skip_icon`/`back_icon`/`more_menu`/`play_pause`/`ad_badge`/`purchase_cta`/`destructive_icon`）合入 `dataset_v2` 前必须出拼图肉眼抽检，确认纯净后才合并。
2. 开训前必须先验“尺子”（`labels_gold/val/` 的对齐度与覆盖度）
   - 教训：旧 52 张 `val` 金标里 8 个 `ad_badge` 框有 6 个物理偏移（飘在“广告”文字上方或只框半字），导致 V2.3–V2.6 全部评测为 `0/8`；且 4 个类 `gt = 0`、`close_icon` 仅 5 个框且存在重复帧，单框抖动即可扭曲 `macro_f1`。
   - 防复发：每次扩容 `labels_gold/val/` 必须输出带类名标注的高清图逐帧复核，确保框体死对齐目标、覆盖活跃类并保留纯负样本主页/游戏帧；评估同时看 `gt_macro_f1`（仅 `gt > 0` 类）与 `empty_class_fp`。
3. 金标帧（`is_gold=True`）禁止开启层级负样本屏蔽
   - 教训：`train_unified_detector.py` 原本把 `icon_button`/`button_text` 对稀有类的负样本屏蔽（`neg_mask = 0`）也作用在了金标帧上。自动标帧没标稀有类需要屏蔽，但金标帧所有稀有类都已标全，普通图标正是最关键的难负样本；屏蔽后模型压不住 `close_icon`/`more_menu`/`play_pause` 误报。
   - 防复发：已在 `train_unified_detector.py` 中限定层级负样本屏蔽仅对 `is_gold=False` 生效，改动相关损失函数后必须用烟测确认 `loss_gold > loss_auto`。
4. 先在 `staging_<date>/` 隔离挖掘与审图，再合并进 `dataset_v2`
   - 防复发：新增真机跑次先在独立 `staging` 目录完成全局 SHA-256 + dHash 去重、预标注和肉眼审核，再合并到 `dataset_v2`，避免污染主训练集或覆盖 `manifest.json`/`labels_gold/`。
5. 严禁对 `labels_gold/val/` 批量复制粘贴坐标；扩金标后必须输出全类 crop 拼图逐框复核（V2.7 教训）
   - 教训：`labels_gold/val/` 中 11 个 `close_icon` 真值框有 6 个损坏（4 张小红书帧被写入完全相同的 `(0.955, 0.635)` 坐标，其中 3 张图对应位置根本没有 `×`、1 张偏移；另 2 张偏移到 `×` 下方），直接导致 V2.7 评测 `close_icon` 掉成 `0/11`、V2.3 被低估为 `2/11`（修完尺子后 V2.3 实为 `3/8 = 37.5%`）。
   - 防复发：每次改动 `labels_gold/val/` 后，必须把所有稀有类真值框导出带红/绿框的局部放大拼图逐框确认像素级居中，杜绝重复坐标与空框。
6. 区分外部数据集的平台域偏移：Android `mv__` 禁止混入 iOS `close_icon`（V2.7 教训）
   - 教训：逐框抽检发现 `ios1k__` 的 `close_icon` 约 92% 为纯净 iOS `×` 按钮，但 Android 来源的 `mv__` 有 ~25% 脏标（帆船/书架/白框/返回箭头 `←`/`<`），在 170 框规模与高 Focal 权重叠加下严重拉低了 iOS 真机 `close_icon` 召回。
   - 防复发：`mv__` 仅保留通用布局类（`button_text` / `icon_button` / `list_card` / `tab_item`），剔除其 `close_icon`；`close_icon` 训练严格限定为逐框审核过的 `real_ios` + `ios1k__` + `labels_gold/train`。
   - 同时留意 OCR 价格误标：估价类 App（如 DemoArt `$3,900`、DemoCard `$31.99`）的价格文本易被 OCR 升格为 `purchase_cta`，合入 `staging` 前必须在拼图中人工剔除。
