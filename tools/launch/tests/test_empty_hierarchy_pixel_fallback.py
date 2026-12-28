"""Source-level contract for the empty-hierarchy pixel fallback (games / canvas apps).

A readable but empty accessibility tree on a foreground app must not be treated only as a "covering
screen" (restart loop): the step must fall back to pixels (segmentation + OCR + visual detector) so the
blind grid and visual icon detector can work. A failed/unreadable tree keeps the old behaviour.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
STEP = (
    (ROOT / "Peregrine/peregrine-runner/screen/PGStepScreen.m").read_text(encoding="utf-8")
    + "\n"
    + (ROOT / "Peregrine/peregrine-runner/screen/PGStepScreen+VisualAugment.h").read_text(encoding="utf-8")
    + "\n"
    + (ROOT / "Peregrine/peregrine-runner/screen/PGStepScreen+VisualAugment.m").read_text(encoding="utf-8")
)
IMAGE_GATE = (ROOT / "Peregrine/peregrine-runner/gate/PGImageGate.m").read_text(encoding="utf-8")
TRANSITION_GATE = (ROOT / "Peregrine/peregrine-runner/gate/PGTransitionGate.m").read_text(encoding="utf-8")
ALERT_GATE = (ROOT / "Peregrine/peregrine-runner/gate/PGAlertGate.m").read_text(encoding="utf-8")
OVERLAY_GATE = (ROOT / "Peregrine/peregrine-runner/gate/PGOverlayGate.m").read_text(encoding="utf-8")
TEST_RUN = (ROOT / "Peregrine/peregrine-runner/run/PGTestRun.m").read_text(encoding="utf-8")


class EmptyHierarchyPixelFallbackContract(unittest.TestCase):
    def test_all_three_empty_tree_sites_try_pixel_fallback_only_for_readable_trees(self):
        calls = re.findall(r"if\(snapshot\.failure == nil\) \[self adoptPixelFallbackForEmptyHierarchyWithSegmentation:segmentation\];", STEP)
        self.assertEqual(len(calls), 3, "fast path, captureSnapshot and captureScreenshot must all call the fallback")

    def test_fallback_keeps_unread_verdict_when_pixels_give_nothing(self):
        body = STEP.split("- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("if(self.nodes.count == 0)", body)
        self.assertIn("return NO;", body)
        # Only a successful pixel read may clear the "unread" (covered) verdict.
        self.assertEqual(body.count("self.hierarchyUnread = NO;"), 1)
        self.assertLess(body.index("if(self.nodes.count == 0)"), body.index("self.hierarchyUnread = NO;"))

    def test_fallback_only_engages_after_a_persistent_empty_streak(self):
        # Baseline apps (DemoFood, \u756a\u8304) show at most 9 empty reads in a row; the fallback must stay out of that range.
        match = re.search(r"PGPixelFallbackEmptyStreak = (\d+);", STEP)
        self.assertIsNotNone(match)
        self.assertGreaterEqual(int(match.group(1)), 10)
        reentry = re.search(r"PGPixelFallbackReentryEmptyStreak = (\d+);", STEP)
        self.assertIsNotNone(reentry)
        self.assertLessEqual(int(reentry.group(1)), 4)
        self.assertIn("_pixelFallbackSeen = YES;", STEP)
        body = STEP.split("- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:", 1)[1].split("\n}\n", 1)[0]
        self.assertLess(body.index("_emptyHierarchyStreak += 1;"), body.index("ensureScreenshot"))
        self.assertIn("_emptyHierarchyStreak = 0;", STEP.split("observation_hit_test", 1)[0])

    def test_fallback_uses_all_pixel_evidence_sources(self):
        body = STEP.split("- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:", 1)[1].split("\n}\n", 1)[0]
        for needle in ("nodesFromGray:", "applyScreenOCRIfNeededWithGray:", "applyVisualIconDetectorIfNeededWithPixelSize:"):
            self.assertIn(needle, body)

    def test_pixel_fallback_flag_is_set_only_by_the_fallback_and_reset_each_capture(self):
        self.assertEqual(STEP.count("self.pixelFallback = YES;"), 1)
        self.assertIn("self.pixelFallback = NO;", STEP)

    def test_gates_that_re_read_the_ax_tree_do_not_swallow_pixel_fallback_steps(self):
        # Real runs 231846 / 233951: PGImageGate held on every frame (empty AX re-read) so no action ever started.
        hold = IMAGE_GATE.split("nodes = [self snapshotNodesForScreen:screen application:application];", 1)[1].split("points = YES;", 1)[0]
        self.assertIn("screen.pixelFallback && !_active", hold)
        self.assertIn("return decision;", hold)
        self.assertIn("return [self holdDecision];", hold)  # real previews / non-fallback screens keep holding
        self.assertIn("if(screen.pixelFallback)", TRANSITION_GATE)

    def test_pixel_fallback_skips_click_corrector_and_in_app_alert_query(self):
        # 开心消消乐 run-20261215-112922: pixelFallback clicks were rejected by PGClickCorrector
        # ("snapshot correct miss empty") and in-app descendantsMatchingType: hung for 60s+.
        self.assertIn("[PGAlertGate dismissBlockingAlertsInApplication:app checkInApp:!screens.pixelFallback]", TEST_RUN)
        self.assertIn("if(correctClicks && !screens.pixelFallback && [corrector allowsCorrectionForOperate:", TEST_RUN)

    def test_alert_gate_falls_back_to_element_tap_on_repeated_same_alert(self):
        # 贪吃蛇 run-20261215-113340 (landscape): SpringBoard coordinate tap missed 770x on the same alert.
        self.assertIn("PGAlertGateSameTapStreak", ALERT_GATE)
        self.assertIn("if(sameTapStreak >= 2)", ALERT_GATE)
        self.assertIn("container.buttons[buttonLabel]", ALERT_GATE)
        self.assertIn("PGAlertGateSameTapStreak <= PGAlertGateNoTargetEscalationLimit", ALERT_GATE)

    def test_image_gate_escalates_persistent_non_business_shell_instead_of_silent_exhaustion(self):
        # 番茄小说 run-20261215-104840: after 1st BACK, readable non-business shell ("保存") held
        # silently until _protectedSteps hit 12 without ever advancing to BACK repeat / foreground / RESTART.
        self.assertIn("_nonBusinessHoldSteps", IMAGE_GATE)
        self.assertIn("goto escalate_preview;", IMAGE_GATE)

    def test_tabbed_home_with_top_search_or_channel_chips_is_not_misclassified_as_form(self):
        # 七猫 run-20261214-222620 & 222043 / 河马 run-20261214-222949 / 每日短剧 run-20261214-225736:
        # primary bottom-tabbed home/feed screens and single wide top-bar search fields must not be forms.
        self.assertIn("nodesHaveBottomTabBar:nodes space:space", OVERLAY_GATE)
        self.assertIn("if(entryFields == 1 && topBarEntryFields == 1 && !submission && !taskPrompt)", OVERLAY_GATE)
        self.assertIn("if(entryFields == 1 && richEditorFields == 1 && !submission && !taskPrompt)", OVERLAY_GATE)
        self.assertIn("!(hasBottomTabBar && !taskPrompt && !submission)", OVERLAY_GATE)

    def test_pixel_fallback_filters_bottom_home_indicator_and_tiny_specks(self):
        # 开心消消乐 run-20261215-215026: clicking 11x8 Home Indicator speck at y=924 stalled inject_gesture.
        body = STEP.split("- (BOOL)adoptPixelFallbackForEmptyHierarchyWithSegmentation:", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("homeIndicatorTopPx", body)
        self.assertIn("minDimPx", body)
        self.assertIn('@"orientation": (self.screenSize.width > self.screenSize.height ? @"landscape" : @"portrait")', STEP)

    def test_ocr_and_visual_synthetic_nodes_do_not_trigger_ambiguous_word_bank(self):
        # 七猫 run-20261216-002633: 242/242 ambiguous_word_bank events came from ocr-button nodes
        # on dimmed background text behind a modal dialog matching [type containsString:@"button"].
        self.assertIn('BOOL syntheticVisual = [type hasPrefix:@"ocr-"] || [type hasPrefix:@"visual-"] ||', OVERLAY_GATE)
        self.assertIn('[node.rawType isEqualToString:@"VisualIcon"]', OVERLAY_GATE)
        self.assertIn("BOOL textControl = !syntheticVisual &&", OVERLAY_GATE)


if __name__ == "__main__":
    unittest.main()
