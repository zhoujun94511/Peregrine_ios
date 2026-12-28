import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
RUNNER = ROOT / "Peregrine/peregrine-runner"
BEHAVIOR = ROOT / "Peregrine/peregrine-behavior"


def read(path):
    return path.read_text(encoding="utf-8")


class ExplorationContractTests(unittest.TestCase):
    def test_failed_model_action_feedback_is_bounded(self):
        source = read(RUNNER / "run/PGTestRun.m")
        self.assertIn("result == PGOperateResultTargetNotFound", source)
        self.assertIn("result == PGOperateResultExecutionFailed", source)
        self.assertIn("[model blacklistLastAction]", source)
        self.assertIn("[model discardLatestOperate]", source)
        self.assertNotIn("PGOperateResultTimedOut", source)

    def test_protected_gate_actions_are_coordinate_only(self):
        source = read(RUNNER / "run/PGTestRun.m")
        self.assertGreaterEqual(source.count("resolveElement:NO"), 3)
        self.assertIn("Keep overlay actions coordinate-only", source)

    def test_corrected_observation_returns_to_gates_before_injection(self):
        source = read(RUNNER / "run/PGTestRun.m")
        correction = source[source.index("if(correction.corrected)"):source.index("else if(!correction.slow)")]
        self.assertIn('[execution holdForScene:@"corrected_observation"]', correction)
        self.assertIn("[feedback interrupt]", correction)
        self.assertIn("continue;", correction)

    def test_external_pages_are_guarded_before_model_selection(self):
        source = read(RUNNER / "run/PGTestRun.m")
        external = source.index("BOOL externalStorePage")
        model = source.index("PGOperateChoice operateForNodes", external)
        self.assertLess(external, model)
        self.assertIn("ProductPageExtension.", source)
        self.assertIn("JetUI.", source)
        guard_block = source[external:model]
        self.assertIn("for(PGElementNode *node in [PGElementNode flattenedNodes:screens.nodes])", guard_block)
        self.assertIn('[ident hasPrefix:@"ProductPageExtension."]', guard_block)
        self.assertIn('[path containsString:@"ProductPageExtension."]', guard_block)

    def test_page_signature_keeps_activity_semantics(self):
        source = read(BEHAVIOR / "flow/PGBlockRecovery.m")
        header = read(BEHAVIOR / "flow/PGBlockRecovery.h")
        self.assertIn("activity:(nullable NSString *)activity", header)
        self.assertIn("stableActivityComponent", source)
        self.assertIn("activity:activity keptKeys", source)

    def test_image_gate_remains_before_generic_model(self):
        source = read(RUNNER / "run/PGTestRun.m")
        overlay = source.index("PGOverlayDecision *overlay")
        image = source.index("overlay = [imageGate decisionForScreen", overlay)
        model = source.index("PGOperateChoice operateForNodes", image)
        self.assertLess(image, model)

    def test_no_target_app_branch_in_changed_runner_logic(self):
        source = read(RUNNER / "run/PGTestRun.m")
        self.assertNotIn("com.newdramas", source)

    def test_action_timeout_keeps_failure_feedback_separate(self):
        source = read(RUNNER / "run/PGOperatePlayer.m")
        self.assertIn('"latency_class"', source)
        self.assertIn('"over_budget"', source)
        self.assertIn('"timeout_ms"', source)
        # A slow action is diagnostic evidence; it must not become a new
        # PGOperateResult value or be silently treated as target failure.
        self.assertNotIn("PGOperateResultTimedOut", source)

    def test_form_gate_uses_generic_structure_before_model_actions(self):
        source = read(RUNNER / "gate/PGOverlayGate.m")
        self.assertIn("formEvidenceInNodes:nodes space:space", source)
        self.assertIn("entryFields", source)
        self.assertIn("compactTextCells", source)
        self.assertIn("structuredForm", source)
        self.assertNotIn("com.newdramas", source)

    def test_repeat_guard_uses_semantic_identity_across_gestures(self):
        source = read(RUNNER / "run/PGTestRun.m")
        self.assertNotIn("PGSemanticActionKey", source)
        self.assertNotIn("semanticActionAttempts", source)
        self.assertIn("[feedback noteExecution:operate result:result screen:screens receipt:receipt]", source)
        self.assertIn("feedback.pendingOperate ?: (screens.usePoints", source)
        self.assertIn("@finally", source)
        self.assertIn("[feedback finishStep]", source)
        coordinator = read(RUNNER / "run/PGExplorationFeedback.m")
        self.assertIn("shouldAvoidNode:node", coordinator)
        self.assertIn("result == PGOperateResultSuccess", coordinator)
        # Selector filtering is exercised by the native cooldown, permanent
        # eligibility and frontier scenarios; its call spelling is not a
        # behavioral contract. The assertions above check Runner wiring.

    def test_fresh_semantic_tree_precedes_cached_pixel_regions(self):
        source = read(RUNNER / "screen/PGStepScreen.m")
        snapshot = source[source.index("- (void)captureSnapshot:"):source.index("- (NSArray<PGElementNode *> *)operableSnapshotNodes:")]
        self.assertNotIn("self.nodes = _cachedNodes", snapshot)
        screenshot = source[source.index("- (void)captureScreenshot:"):]
        self.assertLess(screenshot.index("adoptOperableSnapshot:snapshot.nodes"), screenshot.index("reuseCacheFor:fingerprint"))
        self.assertIn("!_cachedPointTree", screenshot)

    def test_startup_grace_follows_protected_gates_and_precedes_recovery(self):
        source = read(RUNNER / "run/PGTestRun.m")
        image = source.index("overlay = [imageGate decisionForScreen")
        startup = source.index("[startup shouldWaitForScreen:")
        recovery = source.index("[feedback recoveryForSignature:")
        self.assertLess(image, startup)
        self.assertLess(source.index("[overlayGate noteDecision:"), startup)
        self.assertLess(startup, recovery)
        self.assertIn('if(operate.restartID.length > 0)', source)
        self.assertLess(source.index('PGOperateResult result = [PGOperatePlayer traceOperate:', recovery), source.index('[block confirmRestartIssued]', recovery))

    def test_recovery_finalizer_encloses_loop_and_precedes_success_summary(self):
        source = read(RUNNER / "run/PGTestRun.m")
        loop = source.index("while(![session timeIsUp])")
        self.assertIn("@try", source[source.index("startup.eventLog = events;"):loop])
        finalizer = source.index("[recoveryProbe finish];", loop)
        self.assertIn("@finally", source[finalizer - 45:finalizer])
        self.assertLess(finalizer, source.index('[events recordEventType:@"task_end"'))

    def test_visual_control_evidence_uses_current_pixels_after_exclusion(self):
        source = read(RUNNER / "screen/PGStepScreen.m")
        self.assertLess(source.index("_stepGray = nil"), source.index("_stepGray = gray"))
        snapshot = source[source.index("- (PGStepSnapshot *)snapshotInApplication:"):source.index("- (BOOL)reuseCacheFor:")]
        self.assertLess(snapshot.index("pointNodesClearOfExcluded:"), snapshot.index("PGVisualControlEvidence nodes:"))
        self.assertIn("gray:_stepGray", snapshot)
        self.assertIn("if(!outside)", snapshot)
        self.assertIn('@"visual_control_evidence"', snapshot)


if __name__ == "__main__":
    unittest.main(verbosity=2)
