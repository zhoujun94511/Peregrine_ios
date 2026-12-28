"""Host-side checks for the vision data pipeline (no torch/coremltools needed)."""
import json
import random
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
VISION = ROOT / "tools" / "vision"
sys.path.insert(0, str(VISION))

import extract_shots_dataset as ex  # noqa: E402
import prelabel_dataset as pre  # noqa: E402

JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 3000 + b"\xff\xd9"


class VisionPipelineTests(unittest.TestCase):
    def test_split_never_mixes_a_run_across_train_and_val(self):
        items = [(f"run{r}", f"{i:04d}") for r in range(4) for i in range(10)]
        splits = ex.assign_splits(items, 8, random.Random(3))
        val_runs = {items[i][0] for i, s in enumerate(splits) if s == "val"}
        train_runs = {items[i][0] for i, s in enumerate(splits) if s == "train"}
        self.assertTrue(val_runs)
        self.assertFalse(val_runs & train_runs)

    def test_single_run_uses_a_contiguous_tail_block_for_val(self):
        items = [("only", f"{i:04d}") for i in range(20)]
        splits = ex.assign_splits(items, 4, random.Random(1))
        self.assertEqual([i for i, s in enumerate(splits) if s == "val"], [16, 17, 18, 19])

    def test_unzipped_folder_of_an_aborted_run_is_discovered_and_extracted(self):
        with tempfile.TemporaryDirectory() as td:
            td = Path(td)
            device = td / "rounds" / "run-a" / "device"
            folder = device / "peregrine-shots"
            (folder / "raw").mkdir(parents=True)
            (folder / "index.jsonl").write_text(json.dumps(
                {"file": "0001-CLICK.jpg", "act": "CLICK", "target": [10, 10, 40, 40], "text": "Skip",
                 "screen_size": [430, 932]}) + "\n")
            (folder / "0001-CLICK.jpg").write_bytes(JPEG + b"A")
            (folder / "raw" / "0001-CLICK.jpg").write_bytes(JPEG + b"R")
            # A completed run next to it that has a zip: only the zip must be listed for that run.
            done = td / "rounds" / "run-b" / "device"
            (done / "peregrine-shots").mkdir(parents=True)
            with zipfile.ZipFile(done / "peregrine-shots.zip", "w") as zf:
                zf.writestr("peregrine-shots/raw/0001-CLICK.jpg", JPEG + b"Z")
            found = ex.discover_shot_sources(str(td / "rounds" / "*" / "device" / "peregrine-shots.zip"))
            self.assertEqual({p.name for p in found}, {"peregrine-shots", "peregrine-shots.zip"})
            self.assertEqual(len([p for p in found if p.is_dir()]), 1)

            out = td / "ds"
            subprocess.run([sys.executable, str(VISION / "extract_shots_dataset.py"), "--zips", str(folder),
                            "--output", str(out), "--raw-only"], check=True, capture_output=True)
            manifest = json.loads((out / "manifest.json").read_text())
            self.assertEqual(manifest["images_exported"], 1)
            self.assertTrue(manifest["items"][0]["raw"])

    def test_directory_source_rejects_path_traversal(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "peregrine-shots"
            root.mkdir()
            (Path(td) / "secret.txt").write_text("x")
            with self.assertRaises(ValueError):
                ex.open_shots(root).read("peregrine-shots/../secret.txt")

    def test_rule_labels_ignore_sentences_and_substrings(self):
        def meta(text, act="CLICK"):
            return {"act": act, "target": [350, 50, 60, 30], "text": text}

        for text in ("Read more", "download now", "display", "feedback", "playlist", "this is a long sentence that says skip"):
            self.assertIsNone(pre.infer_rule_box_from_meta(meta(text), 430, 932), text)
        self.assertIsNone(pre.infer_rule_box_from_meta(meta("Skip", act="SWIPE"), 430, 932))
        self.assertEqual(pre.infer_rule_box_from_meta(meta("Skip"), 430, 932)[0], pre.CLASS_TO_ID["skip_icon"])
        self.assertEqual(pre.infer_rule_box_from_meta(meta("关闭"), 430, 932)[0], pre.CLASS_TO_ID["close_icon"])

    def test_v2_taxonomy_maps_gui_controls_and_safety_rules(self):
        try:
            classes = pre.set_active_taxonomy("v2")
            self.assertEqual(len(classes), 15)
            # RF-DETR native GUI labels map cleanly to V2 classes
            self.assertEqual(pre.map_teacher_box("text", 0.5, 0.93, 0.12, 0.04), pre.CLASS_TO_ID["tab_item"])
            self.assertEqual(pre.map_teacher_box("text", 0.5, 0.50, 0.30, 0.05), pre.CLASS_TO_ID["button_text"])
            self.assertEqual(pre.map_teacher_box("image", 0.90, 0.12, 0.08, 0.04), pre.CLASS_TO_ID["icon_button"])
            self.assertEqual(pre.map_teacher_box("rectangle", 0.5, 0.5, 0.78, 0.45), pre.CLASS_TO_ID["popup_modal"])
            self.assertIsNone(pre.map_teacher_box("group", 0.5, 0.5, 0.9, 0.8))
            # Safety & input rules from shot_meta
            self.assertEqual(
                pre.infer_rule_box_from_meta({"act": "TYPE", "target": [60, 70, 260, 32], "text": "abc"}, 430, 932)[0],
                pre.CLASS_TO_ID["text_input"],
            )
            self.assertEqual(
                pre.infer_rule_box_from_meta({"act": "CLICK", "target": [120, 700, 160, 44], "text": "立即开通会员"}, 430, 932)[0],
                pre.CLASS_TO_ID["purchase_cta"],
            )
            self.assertEqual(
                pre.infer_rule_box_from_meta({"act": "CLICK", "target": [350, 80, 40, 32], "text": "删除"}, 430, 932)[0],
                pre.CLASS_TO_ID["destructive_icon"],
            )
        finally:
            pre.set_active_taxonomy("v1")

    def test_ios_visual_detector_hard_blocks_v2_safety_classes(self):
        src = (ROOT / "Peregrine/peregrine-runner/screen/PGVisualIconDetector.m").read_text(encoding="utf-8")
        self.assertIn("PGVisualBlockedSafetyClasses", src)
        self.assertIn('@"ad_badge", @"purchase_cta", @"destructive_icon"', src)
        self.assertIn("if([blocked containsObject:cls])", src)
        self.assertIn("if(![actionable containsObject:cls]) continue;", src)

    def test_unified_fcos_fpn_model_enforces_single_model_and_64_byte_alignment(self):
        import taxonomy as tax

        self.assertEqual(sorted(tax.TAXONOMIES.keys()), ["v1", "v2"])
        self.assertEqual(len(tax.get_classes("v2")), 15)
        src = (VISION / "train_unified_detector.py").read_text(encoding="utf-8") + "\n" + (VISION / "coreml_export_eval.py").read_text(encoding="utf-8")
        self.assertIn("BackboneWithFPN", src)
        self.assertIn('return_layers={"6": "p3", "12": "p4", "16": "p5"}', src)
        self.assertIn("padded_fg = ((num_fg + 15) // 16) * 16 if num_fg > 8 else num_fg", src)

    def test_detector_export_pads_over_8_class_heads_to_64_byte_stride_alignment(self):
        src = (VISION / "train_icon_detector.py").read_text(encoding="utf-8")
        self.assertIn("padded_fg = ((num_fg + 15) // 16) * 16 if num_fg > 8 else num_fg", src)
        self.assertIn("padded_classes = ((num_classes + 15) // 16) * 16 if num_classes > 8 else num_classes", src)
        self.assertIn("best_cls >= len(CANONICAL_CLASSES)", src)

    def test_unified_trainer_and_flywheel_enforce_gate4_and_single_model_retirement(self):
        unified = (VISION / "train_unified_detector.py").read_text(encoding="utf-8") + "\n" + (VISION / "coreml_export_eval.py").read_text(encoding="utf-8")
        self.assertIn("BLOCKED: Gate-4 failed", unified)
        self.assertIn('legacy_cls = res_dir / "PGVisualIconClassifier.mlmodelc"', unified)
        fly = (VISION / "vision_flywheel.py").read_text(encoding="utf-8")
        self.assertIn('"--unified"', fly)
        self.assertIn('verdict["min_gate_passed"]', fly)
        self.assertIn("train_unified_detector.py", fly)

    def test_mobileviews_importer_maps_native_controls_and_rejects_system_and_status_bar(self):
        import import_mobileviews as imv

        # Status bar rejected
        self.assertIsNone(imv.classify_mobileviews_node(
            {"visible": True, "enabled": True, "clickable": True, "class": "android.widget.ImageButton",
             "bounds": [[0, 0], [100, 80]]}, 1080, 2340))
        # EditText -> text_input
        res_in = imv.classify_mobileviews_node(
            {"visible": True, "enabled": True, "clickable": True, "editable": True, "class": "android.widget.EditText",
             "bounds": [[60, 400], [980, 520]]}, 1080, 2340)
        self.assertIsNotNone(res_in)
        self.assertEqual(res_in[0], imv.V2_ID["text_input"])
        # Switch -> toggle_switch
        res_sw = imv.classify_mobileviews_node(
            {"visible": True, "enabled": True, "clickable": True, "checkable": True, "class": "androidx.appcompat.widget.SwitchCompat",
             "bounds": [[880, 700], [1020, 790]]}, 1080, 2340)
        self.assertIsNotNone(res_sw)
        self.assertEqual(res_sw[0], imv.V2_ID["toggle_switch"])
        # FAB '+' with resource_id 'fab_menu' must NOT be misclassified as more_menu
        res_fab = imv.classify_mobileviews_node(
            {"visible": True, "enabled": True, "clickable": True, "class": "android.widget.ImageButton",
             "resource_id": "com.app:id/fab_menu", "content_description": "Add item",
             "bounds": [[880, 1900], [1020, 2040]]}, 1080, 2340)
        self.assertIsNotNone(res_fab)
        self.assertEqual(res_fab[0], imv.V2_ID["icon_button"])

    def test_app_splits_pinning_preserves_existing_val_apps_when_new_apps_arrive(self):
        import random
        import extract_shots_dataset as esd

        pinned = {
            "com.val.app1": "val",
            "com.val.app2": "val",
            "com.train.app1": "train",
            "com.train.app2": "train",
        }
        items = []
        for app in list(pinned.keys()) + [f"com.new.app{i}" for i in range(15)]:
            for k in range(10):
                items.append((app, f"shot_{k}"))
        splits = esd.assign_splits(items, val_count=35, rng=random.Random(42), pinned_splits=pinned)
        for (app, _stem), sp in zip(items, splits):
            if app in pinned:
                self.assertEqual(sp, pinned[app], f"Pinned app {app} drifted from {pinned[app]} to {sp}")
        # Every new app must be assigned consistently to one split (no intra-app leakage)
        new_app_splits = {}
        for (app, _stem), sp in zip(items, splits):
            if app not in pinned:
                new_app_splits.setdefault(app, set()).add(sp)
        for app, sp_set in new_app_splits.items():
            self.assertEqual(len(sp_set), 1, f"New app {app} leaked across splits: {sp_set}")

    def test_unified_dataset_and_collate_are_picklable_for_macos_spawn(self):
        import pickle
        import train_unified_detector as tud

        ds = tud._UnifiedDataset([], 384, 640, augment=True)
        self.assertIsInstance(pickle.loads(pickle.dumps(ds)), tud._UnifiedDataset)
        self.assertIs(pickle.loads(pickle.dumps(tud._collate_batch)), tud._collate_batch)

    def test_flywheel_source_has_no_events_path_nameerror_and_passes_taxonomy(self):
        fly = (VISION / "vision_flywheel.py").read_text(encoding="utf-8")
        self.assertIn("priority_step_indices_from_events(events_jsonl)", fly)
        self.assertIn("taxonomy=args.taxonomy", fly)

    def test_ocr_button_text_classifier_maps_rare_safety_classes_and_rejects_cancel_and_status_bar(self):
        import prelabel_dataset as pd

        self.assertEqual(pd.classify_ocr_button_text("跳过 5s", 0.88, 0.09, 0.14, 0.04), "skip_icon")
        self.assertEqual(pd.classify_ocr_button_text("Skip", 0.90, 0.10, 0.12, 0.04), "skip_icon")
        self.assertEqual(pd.classify_ocr_button_text("广告", 0.10, 0.82, 0.08, 0.03), "ad_badge")
        self.assertEqual(pd.classify_ocr_button_text("Sponsored", 0.16, 0.22, 0.18, 0.03), "ad_badge")
        self.assertEqual(pd.classify_ocr_button_text("立即开通VIP", 0.50, 0.78, 0.50, 0.06), "purchase_cta")
        self.assertEqual(pd.classify_ocr_button_text("¥18/月", 0.50, 0.75, 0.25, 0.05), "purchase_cta")
        # Cancel / restore must never be tagged as purchase_cta
        self.assertIsNone(pd.classify_ocr_button_text("取消订阅", 0.50, 0.75, 0.25, 0.05))
        self.assertIsNone(pd.classify_ocr_button_text("Restore Purchase", 0.50, 0.82, 0.30, 0.04))
        self.assertEqual(pd.classify_ocr_button_text("删除", 0.85, 0.60, 0.14, 0.04), "destructive_icon")
        self.assertEqual(pd.classify_ocr_button_text("Sign Out", 0.50, 0.85, 0.30, 0.05), "destructive_icon")
        # Status bar rejected
        self.assertIsNone(pd.classify_ocr_button_text("Skip", 0.90, 0.02, 0.12, 0.03))

    def test_unified_trainer_has_class_balanced_loss_and_copypaste_bank(self):
        src = (VISION / "train_unified_detector.py").read_text(encoding="utf-8") + "\n" + (VISION / "coreml_export_eval.py").read_text(encoding="utf-8")
        self.assertIn("def _install_class_balanced_focal_loss(", src)
        self.assertIn("def _build_rare_crop_bank(", src)
        self.assertIn("ios_strict_classes", src)
        self.assertIn("--init-weights", src)
        det = (ROOT / "Peregrine/peregrine-runner/screen/PGVisualIconDetector.m").read_text(encoding="utf-8")
        self.assertIn("_skipStage2Classifier = (classCount > 8)", det)
        self.assertIn("defaultUnifiedClassMinimumConfidences", det)
        self.assertIn("classMinimumConfidences:", det)
        self.assertIn("self.adCloseMinimumConfidence = 0.40f", det)
        self.assertIn("PGVisualPriorityClasses", det)
        self.assertIn("handleMemoryPressure", det)
        self.assertIn("UIApplicationDidReceiveMemoryWarningNotification", det)
        self.assertIn("PGVisualNodeTypeForClass", det)
        self.assertNotIn("ensureClassifierLoaded", det)
        self.assertIn("adCloseNodeInImage:(CGImageRef)image screenSize:(CGSize)screenSize fingerprint:(uint64_t)fingerprint", det)
        af = (ROOT / "Peregrine/peregrine-behavior/strategy/PGActionFilter.m").read_text(encoding="utf-8")
        self.assertIn('hasPrefix:@"visual-icon:"', af)
        vfp = (ROOT / "Peregrine/peregrine-runner/screen/PGVisualFingerprint.m").read_text(encoding="utf-8")
        self.assertIn("canonicalFingerprintForImage:", vfp)
        shots = (ROOT / "Peregrine/peregrine-runner/record/PGStepShots.m").read_text(encoding="utf-8")
        self.assertIn("com.peregrine.stepshots.write", shots)
        alert = (ROOT / "Peregrine/peregrine-runner/gate/PGAlertGate.m").read_text(encoding="utf-8")
        self.assertIn("alertStreaksWithinEscalationLimit", alert)
        self.assertIn("PGAlertGateNoTargetKind = nil;", alert)
        safety = (ROOT / "Peregrine/peregrine-behavior/operate/PGActionSafety.m").read_text(encoding="utf-8")
        self.assertIn("hasExplicitBox", safety)
        self.assertIn("rectOverlaps", safety)
        test_run = (ROOT / "Peregrine/peregrine-runner/run/PGTestRun.m").read_text(encoding="utf-8")
        self.assertIn("permanentSafetyBlock", test_run)

    def test_colab_vlm_teacher_and_no_coreml_flags(self):
        import colab_vlm_teacher as ct

        src = (ROOT / "tools/vision/train_unified_detector.py").read_text(encoding="utf-8") + "\n" + (ROOT / "tools/vision/coreml_export_eval.py").read_text(encoding="utf-8")
        self.assertIn("--no-coreml", src)
        self.assertIn("--export-only", src)

        raw = '```json\n{"boxes":[{"label":"close_icon","bbox":[900,50,960,110]},{"label":"purchase_cta","box_2d":[800,100,900,900]}]}\n```'
        parsed = ct.parse_vlm_boxes(raw)
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0][0], ct.CLASS_TO_ID["close_icon"])
        self.assertEqual(parsed[1][0], ct.CLASS_TO_ID["purchase_cta"])

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            gold = root / "gold"
            da = root / "a"
            db = root / "b"
            out = root / "cons"
            ct.write_yolo_file(gold / "f1.txt", [(6, 0.93, 0.08, 0.06, 0.06), (0, 0.50, 0.50, 0.40, 0.10)])
            ct.write_yolo_file(da / "f1.txt", [(6, 0.93, 0.08, 0.06, 0.06), (0, 0.50, 0.50, 0.40, 0.10), (13, 0.20, 0.80, 0.20, 0.08)])
            ct.write_yolo_file(db / "f1.txt", [(6, 0.925, 0.082, 0.06, 0.06)])
            summary = ct.merge_dual_teacher_consensus(da, db, out)
            self.assertEqual(summary["agreed_rare_boxes"], 1)
            self.assertEqual(summary["disagreed_rare_boxes"], 1)
            ev = ct.evaluate_predictions(out, gold)
            self.assertEqual(ev["per_class"]["close_icon"]["tp"], 1)
            self.assertEqual(ev["per_class"]["purchase_cta"]["fp"], 0)

    def test_colab_omniparser_som_helpers(self):
        import colab_omniparser_som as som
        import colab_vlm_teacher as ct

        props = som.filter_and_sort_proposals(
            [
                (0.88, 0.04, 0.96, 0.10, 0.92),
                (0.882, 0.041, 0.959, 0.099, 0.70),  # duplicate -> deduped
                (0.10, 0.80, 0.90, 0.90, 0.85),
                (0.01, 0.01, 0.012, 0.012, 0.99),  # too tiny -> dropped
            ]
        )
        self.assertEqual(len(props), 2)
        # Top-to-bottom sort puts top-right icon before bottom button
        self.assertLess(props[0][1], props[1][1])

        parsed = som.parse_som_labels('```json\n{"0": "close_icon", "1": "button_text", "99": "ad_badge"}\n```', 2)
        self.assertEqual(parsed, {0: ct.CLASS_TO_ID["close_icon"], 1: ct.CLASS_TO_ID["button_text"]})

        # Partial/truncated JSON salvage
        salvaged = som.parse_som_labels('{"0": "skip_icon", "1": "purchase_cta", "2": "but', 2)
        self.assertEqual(salvaged, {0: ct.CLASS_TO_ID["skip_icon"], 1: ct.CLASS_TO_ID["purchase_cta"]})

        with tempfile.TemporaryDirectory() as td:
            gold = Path(td) / "gold"
            ct.write_yolo_file(gold / "img1.txt", [(6, 0.92, 0.07, 0.08, 0.06)])
            rec = som.evaluate_proposal_recall({"img1": props}, gold)
            self.assertEqual(rec["overall_hit"], 1)
            self.assertEqual(rec["per_class"]["close_icon"]["recall"], 1.0)

    def test_colab_crop_grid_refiner_helpers(self):
        import colab_crop_grid_refiner as cg
        import colab_vlm_teacher as ct

        self.assertEqual(
            cg.parse_crop_grid_response('```json\n{"0": "close_icon", "1": "button_text", "2": "back_icon"}\n```', 3),
            {0: ct.CLASS_TO_ID["close_icon"], 2: ct.CLASS_TO_ID["back_icon"]},
        )
        self.assertTrue(cg.is_geometry_compatible(1, ct.CLASS_TO_ID["close_icon"], 0.08, 0.05))
        self.assertFalse(cg.is_geometry_compatible(0, ct.CLASS_TO_ID["close_icon"], 0.40, 0.08))
        self.assertTrue(cg.parse_yes_no("YES."))
        self.assertFalse(cg.parse_yes_no("No, ordinary icon"))
        self.assertEqual(cg.classify_ocr_text("跳过 3s", 0.88, 0.08, 0.14, 0.04), ct.CLASS_TO_ID["skip_icon"])
        self.assertEqual(cg.classify_ocr_text("广告", 0.12, 0.08, 0.08, 0.03), ct.CLASS_TO_ID["ad_badge"])
        self.assertEqual(cg.classify_ocr_text("Start Free Trial", 0.50, 0.80, 0.60, 0.06), ct.CLASS_TO_ID["purchase_cta"])

    def test_letterbox_roundtrip_and_ios_adaptive_preprocess(self):
        import train_unified_detector as tu

        # Verify iOS Runner adaptive Letterbox + metadata hook + CGImageRelease
        ios_src = (ROOT / "Peregrine/peregrine-runner/screen/PGVisualIconDetector.m").read_text(encoding="utf-8")
        self.assertIn("PGVisualShouldUseLetterbox", ios_src)
        self.assertIn("PGVisualCreateLetterboxedCGImage", ios_src)
        self.assertIn("PGVisualUnletterboxNormalizedRect", ios_src)
        self.assertIn('creatorMeta[@"preprocess"]', ios_src)
        self.assertIn("CGImageRelease(letterboxedImage)", ios_src)

        # Verify exact round-trip of YOLO -> letterbox canvas -> unletterbox for portrait, landscape, foldable
        with tempfile.TemporaryDirectory() as td:
            lbl = Path(td) / "f.txt"
            lbl.write_text("6 0.900000 0.080000 0.080000 0.060000\n", encoding="utf-8")
            for (src_w, src_h), (dst_w, dst_h) in [
                ((390, 844), (512, 512)),   # portrait -> 512x512 square
                ((844, 390), (512, 512)),   # landscape -> 512x512 square
                ((844, 390), (384, 640)),   # landscape -> current 384x640 V2.3
                ((1024, 1024), (384, 640)), # foldable 1:1 -> current 384x640 V2.3
            ]:
                boxes, labels = tu._parse_yolo_labels(lbl, dst_w, dst_h, letterbox=True, src_size=(src_w, src_h))
                self.assertEqual(len(boxes), 1)
                self.assertEqual(labels, [7])
                b = boxes[0]
                nb = [b[0] / dst_w, b[1] / dst_h, b[2] / dst_w, b[3] / dst_h]
                restored = tu.unletterbox_norm_box(nb, src_w, src_h, dst_w, dst_h)
                self.assertAlmostEqual(restored[0], 0.86, places=2)
                self.assertAlmostEqual(restored[1], 0.05, places=2)
                self.assertAlmostEqual(restored[2], 0.94, places=2)
                self.assertAlmostEqual(restored[3], 0.11, places=2)

    def test_shipped_mlmodelc_metadata_parity_with_v2_taxonomy(self):
        import taxonomy

        meta_path = ROOT / "Peregrine/peregrine-runner/resources/PGVisualIconDetector.mlmodelc/metadata.json"
        if not meta_path.is_file():
            self.skipTest("shipped mlmodelc metadata.json not present")
        raw = json.loads(meta_path.read_text(encoding="utf-8"))
        entry = raw[0] if isinstance(raw, list) and raw else raw
        user_meta = (entry.get("userDefinedMetadata") or {}) if isinstance(entry, dict) else {}
        classes_csv = str(user_meta.get("classes") or "")
        if classes_csv:
            shipped = tuple(c.strip() for c in classes_csv.split(",") if c.strip())
            self.assertEqual(shipped, tuple(taxonomy.V2_CLASSES))
        raw_thresh = user_meta.get("peregrine_class_thresholds")
        if raw_thresh:
            thresholds = json.loads(raw_thresh)
            self.assertTrue(all(0.0 < float(v) <= 1.0 for v in thresholds.values()))
            for k in thresholds:
                self.assertIn(k, taxonomy.V2_CLASSES)


if __name__ == "__main__":
    unittest.main()
