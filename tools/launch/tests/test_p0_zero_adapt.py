"""White-box regression tests for Peregrine P0 zero-adaptation generalization."""

from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
PEREGRINE = ROOT / "Peregrine"
BEHAVIOR = PEREGRINE / "peregrine-behavior"
RUNNER = PEREGRINE / "peregrine-runner"


class P0ZeroAdaptationTests(unittest.TestCase):
    def test_stage1_idle_budget_coverage_and_doc_sync(self) -> None:
        alert_src = (RUNNER / "gate" / "PGAlertGate.m").read_text(encoding="utf-8")
        self.assertGreaterEqual(alert_src.count("performWithLimit:"), 3)

        grab_h = (RUNNER / "screen" / "PGScreenGrab.h").read_text(encoding="utf-8")
        grab_m = (RUNNER / "screen" / "PGScreenGrab.m").read_text(encoding="utf-8")
        self.assertIn("uprightScreenshotOfApplication:", grab_h)
        self.assertIn("idleWaitLimit:", grab_h)
        self.assertIn("PGXCTestIdleBudget", grab_m)

        step_m = (RUNNER / "screen" / "PGStepScreen.m").read_text(encoding="utf-8")
        self.assertIn("self.snapshotIdleWaitLimit > 0", step_m)
        self.assertIn("PGXCTestIdleBudget", step_m)

        player_m = (RUNNER / "run" / "PGOperatePlayer.m").read_text(encoding="utf-8")
        self.assertIn("CLICK_ID", player_m)
        self.assertIn("CLICK_TEXT", player_m)

        doc = (ROOT / "Doc" / "execution-wait-20261106.md").read_text(encoding="utf-8")
        self.assertIn("2.0", doc)
        self.assertIn("PEREGRINE_IDLE_WAIT_SECONDS=0", doc)

    def test_stage2_outside_and_target_binding_contracts(self) -> None:
        outside_m = (RUNNER / "gate" / "PGOutsideGate.m").read_text(encoding="utf-8")
        self.assertIn("systemSheetControllers", outside_m)
        self.assertIn("systemBundles", outside_m)

        overlay_m = (RUNNER / "gate" / "PGOverlayGate.m").read_text(encoding="utf-8")
        self.assertIn("adControllerMarkers", overlay_m)
        self.assertIn("formExitEndReason", overlay_m)

        transition_m = (RUNNER / "gate" / "PGTransitionGate.m").read_text(encoding="utf-8")
        self.assertIn("topLeftBackControlInNodes:", transition_m)
        self.assertIn("released_after_exhaustion", transition_m)

        binding_m = (RUNNER / "run" / "PGTargetBinding.m").read_text(encoding="utf-8")
        ocr_pos = binding_m.find('hasPrefix:@"ocr-"')
        btn_pos = binding_m.find('containsString:@"button"')
        self.assertGreater(ocr_pos, 0)
        self.assertLess(ocr_pos, btn_pos)

    @unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang")
    def test_native_behavior_and_runner_p0_scenarios(self) -> None:
        harness = r"""
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"
#import "PGOperate.h"
#import "PGLexicon.h"
#import "PGOverlayRules.h"
#import "PGActionSafety.h"
#import "PGActionFilter.h"
#import "PGEntryWallRules.h"
#import "PGFormRecovery.h"
#import "PGKeyboardEscape.h"
#import "PGBlindGridFallback.h"
#import "PGExplorationState.h"
#import "PGActionOutcomeMemory.h"
#import "PGCommandPlayer.h"

@interface PGEventLog : NSObject
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields;
@end
@implementation PGEventLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields {}
@end

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        fprintf(stderr, "FAIL: %s\n", msg.UTF8String);
        exit(1);
    }
}

static PGElementNode *MakeNode(NSString *type, NSString *ident, NSString *label, NSString *val,
                               NSInteger l, NSInteger t, NSInteger w, NSInteger h, BOOL click) {
    PGElementNode *n = [PGElementNode new];
    n.type = type;
    n.identifier = ident ?: @"";
    n.label = label ?: @"";
    n.value = val ?: @"";
    n.rect = (PGElementRect){l, t, w, h};
    n.visible = YES;
    n.enabled = @YES;
    n.clickable = click;
    n.interactive = click;
    return n;
}

int main(void) {
    @autoreleasepool {
        CGSize screen = CGSizeMake(390, 844);

        // 1. EntryWallRules: Privacy Consent
        {
            NSArray *nodes = @[
                MakeNode(@"StaticText", @"", @"Please review our Privacy Policy and Terms of Service", @"", 20, 200, 350, 80, NO),
                MakeNode(@"Button", @"agree_btn", @"Agree and Continue", @"", 40, 520, 310, 48, YES),
            ];
            PGEntryWallDecision *d = [PGEntryWallRules decisionForNodes:nodes screenSize:screen];
            Check(d.kind == PGEntryWallKindConsent && d.action == PGEntryWallActionClickNode &&
                  [d.targetNode.identifier isEqual:@"agree_btn"], @"consent dialog must choose safe Agree button");
        }

        // 2. EntryWallRules: Update prompt must click Later, never Update
        {
            NSArray *nodes = @[
                MakeNode(@"StaticText", @"", @"New version available", @"", 40, 280, 310, 40, NO),
                MakeNode(@"Button", @"update_now", @"Update Now", @"", 40, 400, 140, 44, YES),
                MakeNode(@"Button", @"later_btn", @"Later", @"", 200, 400, 140, 44, YES),
            ];
            PGEntryWallDecision *d = [PGEntryWallRules decisionForNodes:nodes screenSize:screen];
            Check(d.kind == PGEntryWallKindUpdatePrompt && [d.targetNode.identifier isEqual:@"later_btn"],
                  @"update prompt must choose Later");
        }

        // 3. EntryWallRules: Auth wall prefers Skip/Guest; forced auth falls back to BACK
        {
            NSArray *skippable = @[
                MakeNode(@"StaticText", @"", @"Sign in to your account", @"", 40, 120, 310, 40, NO),
                MakeNode(@"TextField", @"email", @"Email", @"", 40, 220, 310, 44, YES),
                MakeNode(@"SecureTextField", @"pwd", @"Password", @"", 40, 280, 310, 44, YES),
                MakeNode(@"Button", @"guest_btn", @"Continue as Guest", @"", 40, 460, 310, 44, YES),
            ];
            PGEntryWallDecision *d1 = [PGEntryWallRules decisionForNodes:skippable screenSize:screen];
            Check(d1.kind == PGEntryWallKindAuthWall && d1.action == PGEntryWallActionClickNode &&
                  [d1.targetNode.identifier isEqual:@"guest_btn"], @"auth wall must prefer Guest/Skip");

            NSArray *forced = @[
                MakeNode(@"StaticText", @"", @"Log in with phone number", @"", 40, 120, 310, 40, NO),
                MakeNode(@"TextField", @"phone", @"Phone", @"", 40, 220, 310, 44, YES),
                MakeNode(@"Button", @"submit", @"Sign in", @"", 40, 300, 310, 44, YES),
            ];
            PGEntryWallDecision *d2 = [PGEntryWallRules decisionForNodes:forced screenSize:screen];
            Check(d2.kind == PGEntryWallKindAuthWall && d2.action == PGEntryWallActionBack,
                  @"forced auth wall without skip must BACK instead of blind typing");
        }

        // 4. EntryWallRules: Negative guardrail - Paywall with price MUST NEVER be handled here
        {
            NSArray *paywall = @[
                MakeNode(@"StaticText", @"", @"Privacy Policy applies. Upgrade to Premium $9.99/month", @"", 20, 160, 350, 80, NO),
                MakeNode(@"Button", @"continue", @"Continue", @"", 40, 520, 310, 50, YES),
            ];
            PGEntryWallDecision *d = [PGEntryWallRules decisionForNodes:paywall screenSize:screen];
            Check(d.kind == PGEntryWallKindNone, @"paywall/price screen must stay strictly isolated from EntryWallRules");
        }

        // 5. PGOverlayRules topLeftBackControlInNodes:
        {
            PGElementNode *icon = MakeNode(@"Button", @"", @"", @"", 12, 50, 36, 36, YES);
            PGElementNode *body = MakeNode(@"StaticText", @"", @"Loading...", @"", 80, 400, 200, 30, NO);
            PGElementNode *found = [PGOverlayRules topLeftBackControlInNodes:@[icon, body] screenSize:screen];
            Check(found == icon, @"must find unique unlabeled top-left back icon");

            PGElementNode *second = MakeNode(@"Button", @"", @"", @"", 52, 50, 32, 32, YES);
            Check([PGOverlayRules topLeftBackControlInNodes:@[icon, second, body] screenSize:screen] == nil,
                  @"ambiguous multiple top-left icons must not match");
        }

        // 6. PGFormRecovery exhaustion settles cleanly instead of infinite WAIT
        {
            PGFormRecovery *rec = [PGFormRecovery new];
            NSArray *form = @[
                MakeNode(@"TextField", @"ans", @"Answer", @"", 30, 200, 300, 44, YES),
                MakeNode(@"Button", @"sub", @"Submit", @"", 30, 280, 120, 44, YES),
            ];
            for (int i = 1; i <= 15; i++) {
                NSString *obs = [NSString stringWithFormat:@"obs-%d", i];
                [rec observeNodes:form activity:@"FormVC" recognized:YES readable:YES
                    hasEmptyEntry:(i == 1) hasClose:NO allowsRestart:NO observationID:obs preFormContextObserved:NO];
            }
            Check([rec.endReason isEqual:@"form_exit_exhausted"], @"exhausted form must settle with form_exit_exhausted");
        }

        // 7. PGActionSafety externalRisk deprioritization in PGActionFilter
        {
            PGElementNode *normal = MakeNode(@"Button", @"open_detail", @"Explore Detail", @"", 20, 200, 140, 44, YES);
            PGElementNode *external = MakeNode(@"Button", @"sync_cloud", @"Cloud Sync", @"", 20, 260, 140, 44, YES);
            Check([PGActionSafety nodeIsExternalRisk:external], @"Cloud Sync should be flagged external risk");
            Check(![PGActionSafety nodeIsExternalRisk:normal], @"Explore Detail should not be flagged external risk");
            Check([PGActionFilter priorityForNode:normal] > [PGActionFilter priorityForNode:external],
                  @"ordinary button must have higher priority than external-risk handoff button");
        }

        // 8. PGBlindGridFallback semi-blind content rect (1 Back + full-screen WebView)
        {
            PGElementNode *back = MakeNode(@"Button", @"nav_back", @"Back", @"", 12, 48, 44, 44, YES);
            PGElementNode *web = MakeNode(@"WebView", @"", @"", @"", 0, 96, 390, 748, NO);
            Check(![PGBlindGridFallback shouldActivateForSource:@"snapshot" nodes:@[back, web] ocrAddedNodes:0 screenSize:screen],
                  @"full-blind should stay false when nav Back exists");
            CGRect semi = [PGBlindGridFallback semiBlindContentRectForSource:@"snapshot" nodes:@[back, web] ocrAddedNodes:0 screenSize:screen];
            Check(!CGRectIsEmpty(semi) && semi.origin.y >= screen.height * 0.14, @"semi-blind content rect must exclude top nav bar");
            PGBlindGridFallback *grid = [PGBlindGridFallback new];
            grid.enabled = YES;
            PGOperate *op = [grid proposeOperateForSceneKey:@"WebPage" nodes:@[back, web] ocrAddedNodes:0
                                                     source:@"snapshot" screenSize:screen gray:nil pixelSize:CGSizeZero];
            Check(op != nil && op.rect.top >= (NSInteger)(screen.height * 0.15) &&
                  op.rect.top + op.rect.height <= (NSInteger)(screen.height * 0.86),
                  @"semi-blind grid tap must stay strictly inside main content band");
        }

        // 9. PGKeyboardEscape: toolbar Done first, blank dismiss tap fallback, bounded per page
        {
            PGKeyboardEscape *esc = [PGKeyboardEscape new];
            PGElementNode *done = MakeNode(@"Button", @"kb_done", @"Done", @"", 310, 480, 64, 36, YES);
            Check([esc operateForNodes:@[done] fingerprint:42 keyboardVisible:YES keyboardTopY:520 keyboardHasSubmit:NO screenSize:screen] == nil,
                  @"first step should wait before dismissing keyboard");
            PGOperate *op1 = [esc operateForNodes:@[done] fingerprint:42 keyboardVisible:YES keyboardTopY:520 keyboardHasSubmit:NO screenSize:screen];
            Check(op1 != nil && [op1.name isEqual:@"keyboard:toolbar_dismiss"], @"second step should tap toolbar Done");

            PGKeyboardEscape *esc2 = [PGKeyboardEscape new];
            PGElementNode *field = MakeNode(@"TextField", @"q", @"Search", @"", 20, 120, 350, 44, YES);
            [esc2 operateForNodes:@[field] fingerprint:99 keyboardVisible:YES keyboardTopY:520 keyboardHasSubmit:NO screenSize:screen];
            PGOperate *op2 = [esc2 operateForNodes:@[field] fingerprint:99 keyboardVisible:YES keyboardTopY:520 keyboardHasSubmit:NO screenSize:screen];
            Check(op2 != nil && [op2.name isEqual:@"keyboard:blank_dismiss"] && op2.rect.top < 520,
                  @"keyboard without toolbar Done must tap safe blank area above keyboard");
        }

        // 10. Stage 4: Independent Switch on dense non-form Settings page must NOT drift sibling button actionKey
        {
            PGExplorationStateMemory *tracker = [PGExplorationStateMemory new];
            PGElementNode *sw1 = MakeNode(@"Switch", @"mute_sw", @"Mute", @"0", 280, 180, 51, 31, YES);
            PGElementNode *btn1 = MakeNode(@"Button", @"about_btn", @"About", @"", 20, 260, 200, 44, YES);
            PGElementNode *btn1b = MakeNode(@"Button", @"help_btn", @"Help", @"", 20, 320, 200, 44, YES);
            PGElementNode *btn1c = MakeNode(@"Button", @"cache_btn", @"Clear Cache", @"", 20, 380, 200, 44, YES);
            PGExplorationState *s1 = [tracker observeNodes:@[sw1, btn1, btn1b, btn1c] activity:@"SettingsVC"];
            NSString *k1 = [s1 actionKeyForNode:btn1];

            PGElementNode *sw2 = MakeNode(@"Switch", @"mute_sw", @"Mute", @"1", 280, 180, 51, 31, YES);
            PGElementNode *btn2 = MakeNode(@"Button", @"about_btn", @"About", @"", 20, 260, 200, 44, YES);
            PGElementNode *btn2b = MakeNode(@"Button", @"help_btn", @"Help", @"", 20, 320, 200, 44, YES);
            PGElementNode *btn2c = MakeNode(@"Button", @"cache_btn", @"Clear Cache", @"", 20, 380, 200, 44, YES);
            PGExplorationState *s2 = [tracker observeNodes:@[sw2, btn2, btn2b, btn2c] activity:@"SettingsVC"];
            NSString *k2 = [s2 actionKeyForNode:btn2];
            Check(k1.length > 0 && [k1 isEqualToString:k2],
                  @"toggling standalone Switch on non-form Settings page must NOT rewrite sibling button actionKey");

            // On a real form page WITH a TextField, Switch DOES remain part of form context
            PGExplorationStateMemory *formTracker = [PGExplorationStateMemory new];
            PGElementNode *tf1 = MakeNode(@"TextField", @"name", @"Name", @"Alice", 20, 120, 300, 44, YES);
            PGElementNode *fsw1 = MakeNode(@"Switch", @"agree_sw", @"Agree", @"0", 280, 180, 51, 31, YES);
            PGElementNode *sub1 = MakeNode(@"Button", @"sub_btn", @"Continue", @"", 20, 260, 200, 44, YES);
            PGExplorationState *fs1 = [formTracker observeNodes:@[tf1, fsw1, sub1] activity:@"FormVC"];
            NSString *fk1 = [fs1 actionKeyForNode:sub1];

            PGElementNode *tf2 = MakeNode(@"TextField", @"name", @"Name", @"Alice", 20, 120, 300, 44, YES);
            PGElementNode *fsw2 = MakeNode(@"Switch", @"agree_sw", @"Agree", @"1", 280, 180, 51, 31, YES);
            PGElementNode *sub2 = MakeNode(@"Button", @"sub_btn", @"Continue", @"", 20, 260, 200, 44, YES);
            PGExplorationState *fs2 = [formTracker observeNodes:@[tf2, fsw2, sub2] activity:@"FormVC"];
            NSString *fk2 = [fs2 actionKeyForNode:sub2];
            Check(fk1.length > 0 && fk2.length > 0 && ![fk1 isEqualToString:fk2],
                  @"Switch on a real TextField form page must still update sibling form context actionKey");
        }

        // 11. Stage 4: Reversible Switch ping-pong enters 8-step cooldown after 2 value_changed outcomes
        {
            PGActionOutcomeMemory *mem = [PGActionOutcomeMemory new];
            PGElementNode *sw = MakeNode(@"Switch", @"dark_mode", @"Dark Mode", @"0", 280, 180, 51, 31, YES);
            [mem observeNodes:@[sw] activity:@"SettingsVC" readable:YES];
            PGOperate *op = [PGOperate clickOnNode:sw];

            // Flip 0 -> 1
            [mem noteExecution:op succeeded:YES sourceNodes:@[sw] executionID:@"exec-1"];
            sw.value = @"1";
            mem.planningOutcome = @{@"execution_id": @"exec-1", @"result": @"value_changed"};
            [mem observeNodes:@[sw] activity:@"SettingsVC" readable:YES];
            Check(![mem shouldAvoidNode:sw], @"first value_changed toggle must not yet enter ping-pong cooldown");

            // Flip 1 -> 0 (ping-pong!)
            [mem noteExecution:op succeeded:YES sourceNodes:@[sw] executionID:@"exec-2"];
            sw.value = @"0";
            mem.planningOutcome = @{@"execution_id": @"exec-2", @"result": @"value_changed"};
            [mem observeNodes:@[sw] activity:@"SettingsVC" readable:YES];
            Check([mem shouldAvoidNode:sw], @"second value_changed toggle within 6 steps must trigger ping-pong cooldown");
        }

        // 12. PGCommandPlayer safe inset tap core & modern 44pt status-bar guard
        {
            PGElementNode *pill = MakeNode(@"Button", @"", @"", @"", 40, 200, 200, 48, YES);
            PGOperate *op = [PGOperate clickOnNode:pill];
            for (int i = 0; i < 60; i++) {
                PGGesture *g = [PGCommandPlayer gestureForOperate:op inNodes:@[pill] screen:screen];
                Check(g.kind == PGGestureKindTap, @"pill click must produce tap");
                Check(g.start.left >= 90 && g.start.left <= 190 && g.start.top >= 212 && g.start.top <= 236,
                      @"random tap must stay inside central 50%% core of button");
            }

            PGElementNode *notchBar = MakeNode(@"Button", @"", @"", @"", 140, 32, 100, 12, YES);
            NSInteger dropped = 0;
            for (int i = 0; i < 40; i++) {
                PGGesture *g = [PGCommandPlayer gestureForOperate:[PGOperate clickOnNode:notchBar] inNodes:@[notchBar] screen:screen];
                if (g.kind == PGGestureKindNone) dropped++;
            }
            Check(dropped > 0, @"modern notch/Dynamic Island status-bar strip (y<=44, x>60) must be guarded");

            PGElementNode *topLeft = MakeNode(@"Button", @"", @"", @"", 12, 32, 36, 12, YES);
            for (int i = 0; i < 10; i++) {
                PGGesture *g = [PGCommandPlayer gestureForOperate:[PGOperate clickOnNode:topLeft] inNodes:@[topLeft] screen:screen];
                Check(g.kind == PGGestureKindTap, @"top-left back control (x<=60) must never be dropped as status bar");
            }
        }

        printf("P0 zero-adaptation native scenarios: 12/12 passed\n");
    }
    return 0;
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            prefix_h = tmp_path / "p0_prefix.h"
            prefix_h.write_text(
                "#import <Foundation/Foundation.h>\n"
                "#import <CoreGraphics/CoreGraphics.h>\n"
                "@interface NSValue (PGHostCGPoint)\n"
                "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
                "- (CGPoint)CGPointValue;\n"
                "@end\n",
                encoding="utf-8",
            )
            main_m = tmp_path / "p0_harness.m"
            binary = tmp_path / "p0_harness"
            main_m.write_text(harness, encoding="utf-8")

            sources = [
                main_m,
                BEHAVIOR / "session/PGLexicon.m",
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGOverlayRules.m",
                BEHAVIOR / "operate/PGOperate.m",
                BEHAVIOR / "session/PGSession.m",
                BEHAVIOR / "operate/PGCommandPlayer.m",
                BEHAVIOR / "operate/PGActionSafety.m",
                BEHAVIOR / "strategy/PGActionFilter.m",
                BEHAVIOR / "strategy/PGExplorationState.m",
                BEHAVIOR / "flow/PGEntryWallRules.m",
                BEHAVIOR / "flow/PGFormRecovery.m",
                BEHAVIOR / "flow/PGKeyboardEscape.m",
                BEHAVIOR / "flow/PGProtectedExcursion.m",
                BEHAVIOR / "flow/PGActionOutcomeMemory.m",
                RUNNER / "screen/PGBlindGridFallback.m",
            ]
            include_dirs = [
                ROOT / "tools/launch/tests/native",
                BEHAVIOR,
                BEHAVIOR / "session",
                BEHAVIOR / "screen",
                BEHAVIOR / "operate",
                BEHAVIOR / "strategy",
                BEHAVIOR / "flow",
                BEHAVIOR / "scene",
                BEHAVIOR / "result",
                RUNNER / "record",
                RUNNER / "screen",
                RUNNER / "gate",
                RUNNER / "run",
            ]
            cmd = [
                "clang",
                "-fobjc-arc",
                "-include", str(prefix_h),
                "-framework", "Foundation",
                "-framework", "CoreGraphics",
            ]
            for inc in include_dirs:
                cmd.extend(["-I", str(inc)])
            cmd.extend(str(src) for src in sources)
            cmd.extend(["-o", str(binary)])

            compiled = subprocess.run(cmd, capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)

            ran = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(ran.returncode, 0, ran.stderr + "\n" + ran.stdout)
            self.assertIn("12/12 passed", ran.stdout)


if __name__ == "__main__":
    unittest.main()
