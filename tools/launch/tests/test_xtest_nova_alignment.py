"""Regression tests for XTest-Nova exploration logic alignment (P0/P1/P2)."""
import json
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"
if str(ROOT / "tools" / "launch") not in sys.path:
    sys.path.insert(0, str(ROOT / "tools" / "launch"))

import run_health

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "PGModel.h"
#import "PGOperateSelector.h"
#import "PGOperate.h"
#import "PGElementTree.h"
#import "PGReuseModel.h"
#import "PGAnomalyTrail.h"

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"AlignmentFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *Node(NSString *type, NSString *ident, NSString *label, NSString *path, NSInteger y) {
    PGElementNode *n = [PGElementNode new];
    n.type = type; n.identifier = ident; n.label = label; n.value = @"";
    n.controller = @"TestVC"; n.path = path; n.rect = (PGElementRect){20, y, 200, 44};
    n.visible = YES; n.clickable = YES; n.interactive = YES; n.children = @[];
    return n;
}

int main(void) {
    @autoreleasepool {
        NSMutableArray *results = [NSMutableArray array];
        void (^runCase)(NSString *, void (^)(void)) = ^(NSString *name, void (^block)(void)) {
            @try {
                block();
                [results addObject:@{@"name": name, @"passed": @YES}];
            } @catch (NSException *ex) {
                [results addObject:@{@"name": name, @"passed": @NO, @"reason": ex.reason ?: ex.name}];
            }
        };

        runCase(@"selector_deterministic_seed_ucb_and_range_detection", ^{
            NSArray<PGElementNode *> *nodes = @[
                Node(@"Button", @"btn.a", @"Alpha", @"0/0", 100),
                Node(@"Button", @"btn.b", @"Beta", @"0/1", 160),
                Node(@"Button", @"btn.c", @"Gamma", @"0/2", 220),
            ];
            PGOperateSelector *s1 = [[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
            PGOperateSelector *s2 = [[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
            s1.randomSeed = 424242ULL;
            s2.randomSeed = 424242ULL;
            for (int i = 0; i < 12; i++) {
                PGOperate *o1 = [s1 operateForNodes:nodes activity:@"TestVC" reward:0.0];
                PGOperate *o2 = [s2 operateForNodes:nodes activity:@"TestVC" reward:0.0];
                Check([o1.actionID isEqualToString:o2.actionID], @"same seed must produce identical choice sequence");
            }
            Check([s1 isRangeControlNode:Node(@"Slider", @"sl.1", @"Vol", @"0/3", 280)], @"Slider is range control");
            Check([s1 isRangeControlNode:Node(@"PickerWheel", @"pk.1", @"Age", @"0/4", 340)], @"PickerWheel is range control");
            Check(![s1 isRangeControlNode:Node(@"Button", @"b.1", @"Go", @"0/5", 400)], @"Button is not range control");
        });

        runCase(@"reuse_model_build_version_isolation_and_back_filter", ^{
            NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGReuseModel *m1 = [PGReuseModel new];
            [m1 loadFromDirectory:tmpDir bundleID:@"com.example.align" buildVersion:@"100"];
            [m1 noteAction:@"act.open" reachedActivity:@"PageB"];
            [m1 noteAction:@"BACK" reachedActivity:@"PageA"];
            [m1 save];
            Check([m1 containsAction:@"act.open"], @"normal action recorded");
            Check(![m1 containsAction:@"BACK"], @"BACK must not pollute reuse memory");

            PGReuseModel *mSame = [PGReuseModel new];
            [mSame loadFromDirectory:tmpDir bundleID:@"com.example.align" buildVersion:@"100"];
            Check([mSame containsAction:@"act.open"], @"matching build version reloads memory");

            PGReuseModel *mUpgrade = [PGReuseModel new];
            [mUpgrade loadFromDirectory:tmpDir bundleID:@"com.example.align" buildVersion:@"101"];
            Check(![mUpgrade containsAction:@"act.open"], @"upgraded build version must isolate stale memory");
            [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
        });

        runCase(@"pagination_scroll_evidence_stops_on_zero_newly_visible_candidates", ^{
            PGModel *model = [PGModel new];
            model.selector.space = CGSizeMake(390, 844);
            NSArray<PGElementNode *> *feed = @[
                Node(@"Cell", @"c.1", @"Row One", @"0/0", 100),
                Node(@"Cell", @"c.2", @"Row Two", @"0/1", 180),
                Node(@"Cell", @"c.3", @"Row Three", @"0/2", 260),
            ];
            NSMutableArray<NSDictionary *> *scrollEvents = [NSMutableArray array];
            model.planningEventHandler = ^(NSDictionary *fields) {
                if ([fields[@"stage"] isEqual:@"scroll_evidence"]) {
                    [scrollEvents addObject:fields];
                }
            };
            for (int i = 0; i < 3; i++) {
                [model observePlanningNodes:feed activity:@"FeedVC"];
                PGOperate *op = [model operateForNodes:feed activity:@"FeedVC"];
                [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"f-%d", i]];
                [model observePlanningNodes:feed activity:@"FeedVC"];
            }
            [model observePlanningNodes:feed activity:@"FeedVC"];
            PGOperate *pag = [model operateForNodes:feed activity:@"FeedVC"];
            Check([pag.act isEqual:@"SWIPE_UP"], @"first pagination swipe issued");
            [model notePlanningExecution:pag succeeded:YES attempted:YES executionID:@"pag-1"];
            // Observe same feed (no new controls exposed)
            [model observePlanningNodes:feed activity:@"FeedVC"];
            Check(scrollEvents.count == 1, @"scroll_evidence event emitted");
            Check([scrollEvents[0][@"newly_visible_candidates"] unsignedIntegerValue] == 0, @"zero newly visible candidates recorded");
            Check([scrollEvents[0][@"progressed"] boolValue] == NO, @"empty scroll marked as not progressed");

            // Next decision should NOT issue another empty pagination swipe.
            PGOperate *after = [model operateForNodes:feed activity:@"FeedVC"];
            Check(![after.actionID hasPrefix:@"pagination:"], @"zero-yield scroll must cap further empty pagination");
        });

        runCase(@"anomaly_trail_tracks_relaunch_yield_and_replay_work", ^{
            PGAnomalyTrail *trail = [PGAnomalyTrail new];
            [trail noteEvent:@{@"event_type": @"app_restart", @"phase": @"attempt", @"restart_id": @"r1", @"source": @"exploration_cycle", @"timestamp": @"2026-12-11T10:00:00Z"}];
            // 35s later with zero novelty -> zero-yield window
            [trail noteEvent:@{@"event_type": @"app_restart", @"phase": @"attempt", @"restart_id": @"r2", @"source": @"exploration_cycle", @"timestamp": @"2026-12-11T10:00:35Z"}];
            // 5s after r2 -> novelty page -> productive window
            [trail noteEvent:@{@"event_type": @"exploration_planning", @"stage": @"novelty", @"kind": @"page", @"timestamp": @"2026-12-11T10:00:40Z"}];
            [trail noteEvent:@{@"event_type": @"exploration_planning", @"stage": @"replay_work", @"outcome": @"new_frontier", @"timestamp": @"2026-12-11T10:00:42Z"}];
            [trail noteEvent:@{@"event_type": @"exploration_planning", @"stage": @"replay_work", @"outcome": @"repeated", @"timestamp": @"2026-12-11T10:00:44Z"}];
            NSDictionary *anomalies = [trail fields][@"anomalies"];
            Check([anomalies[@"relaunch_yield_windows"] integerValue] == 2, @"expected 2 relaunch windows");
            Check([anomalies[@"relaunch_zero_yield_windows"] integerValue] == 1, @"expected 1 zero-yield window");
            Check([anomalies[@"relaunch_yield_novel_pages"] integerValue] == 1, @"expected 1 novel page in relaunch window");
            Check([anomalies[@"planning_replay_work_new_frontier"] integerValue] == 1, @"expected 1 replay new_frontier");
            Check([anomalies[@"planning_replay_work_repeated"] integerValue] == 1, @"expected 1 replay repeated");
        });

        NSData *out = [NSJSONSerialization dataWithJSONObject:results options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
        return 0;
    }
}
'''


class XTestNovaAlignmentTests(unittest.TestCase):
    @unittest.skipUnless(platform.system() == "Darwin", "Objective-C compilation requires macOS")
    def test_native_alignment_mechanisms(self):
        with tempfile.TemporaryDirectory() as tmp:
            driver_path = Path(tmp) / "driver.m"
            binary_path = Path(tmp) / "driver"
            driver_path.write_text(DRIVER, encoding="utf-8")
            sources = [
                str(driver_path),
                str(PRODUCTION / "peregrine-behavior/operate/PGOperate.m"),
                str(PRODUCTION / "peregrine-behavior/operate/PGActionSafety.m"),
                str(PRODUCTION / "peregrine-behavior/operate/PGInputGenerator.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGElementTree.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGElementExclusion.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGOverlayRules.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m"),
                str(PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m"),
                str(PRODUCTION / "peregrine-behavior/session/PGLexicon.m"),
                str(PRODUCTION / "peregrine-behavior/flow/PGBlockRecovery.m"),
                str(PRODUCTION / "peregrine-behavior/result/PGReuseModel.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGActionCycle.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGActionFilter.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGExplorationState.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGExploreStrategy.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGGestureMix.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGGraph.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGModel.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGModelInternal.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGModel+Observation.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGModel+Execution.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGModel+Decision.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGNavigationCycleGuard.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGOperateSelector.m"),
                str(PRODUCTION / "peregrine-behavior/strategy/PGRouteAction.m"),
                str(PRODUCTION / "peregrine-runner/record/PGAnomalyTrail.m"),
            ]
            include_dirs = [
                f"-I{PRODUCTION / 'peregrine-behavior'}",
                f"-I{PRODUCTION / 'peregrine-behavior/operate'}",
                f"-I{PRODUCTION / 'peregrine-behavior/screen'}",
                f"-I{PRODUCTION / 'peregrine-behavior/session'}",
                f"-I{PRODUCTION / 'peregrine-behavior/flow'}",
                f"-I{PRODUCTION / 'peregrine-behavior/result'}",
                f"-I{PRODUCTION / 'peregrine-behavior/strategy'}",
                f"-I{PRODUCTION / 'peregrine-runner/record'}",
            ]
            cmd = [
                "clang", "-fobjc-arc", "-Wall", "-Werror=implicit-function-declaration",
                "-framework", "Foundation", "-framework", "CoreGraphics",
                *include_dirs, *sources, "-o", str(binary_path),
            ]
            compiled = subprocess.run(cmd, capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, msg=f"clang failed:\n{compiled.stderr}")
            ran = subprocess.run([str(binary_path)], capture_output=True, text=True)
            self.assertEqual(ran.returncode, 0, msg=f"driver failed:\n{ran.stderr}")
            results = json.loads(ran.stdout)
            for case in results:
                self.assertTrue(case["passed"], msg=f"{case['name']} failed: {case.get('reason')}")

    def test_python_exploration_yield_summary(self):
        events = [
            {"event_type": "app_restart", "phase": "attempt", "timestamp": "2026-12-11T10:00:00Z"},
            {"event_type": "app_restart", "phase": "attempt", "timestamp": "2026-12-11T10:00:35Z"},
            {"event_type": "exploration_planning", "stage": "novelty", "kind": "page", "timestamp": "2026-12-11T10:00:40Z"},
            {"event_type": "exploration_planning", "stage": "novelty", "kind": "edge", "timestamp": "2026-12-11T10:00:42Z"},
            {"event_type": "exploration_planning", "stage": "replay_work", "outcome": "planned", "timestamp": "2026-12-11T10:00:43Z"},
            {"event_type": "exploration_planning", "stage": "replay_work", "outcome": "new_frontier", "timestamp": "2026-12-11T10:00:45Z"},
            {"event_type": "exploration_planning", "stage": "replay_work", "outcome": "repeated", "timestamp": "2026-12-11T10:00:46Z"},
            {"event_type": "exploration_planning", "stage": "replay_work", "outcome": "interrupted", "timestamp": "2026-12-11T10:00:47Z"},
            {"event_type": "task_end", "timestamp": "2026-12-11T10:01:00Z"},
        ]
        summary = run_health.exploration_yield_summary(events, window_seconds=30.0)
        self.assertEqual(summary["relaunch_yield"]["windows"], 2)
        self.assertEqual(summary["relaunch_yield"]["zero_yield_windows"], 1)
        self.assertEqual(summary["relaunch_yield"]["novel_pages"], 1)
        self.assertEqual(summary["relaunch_yield"]["novel_edges"], 1)
        self.assertEqual(summary["replay_target_work"]["total"], 4)
        self.assertAlmostEqual(summary["replay_target_work"]["productive_rate"], 0.5)


if __name__ == "__main__":
    unittest.main()
