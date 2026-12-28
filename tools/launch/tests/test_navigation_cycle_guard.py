"""Unit tests for M2-1: PGNavigationCycleGuard (three-tier loop key & full-cycle circuit break)."""
import json
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "PGNavigationCycleGuard.h"

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"CycleGuardFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *Btn(NSString *ident, NSString *label, NSInteger y) {
    PGElementNode *n = [PGElementNode new];
    n.type = @"Button"; n.identifier = ident ?: @""; n.label = label ?: @""; n.value = @"";
    n.controller = @""; n.path = @"0"; n.rect = (PGElementRect){20, y, 160, 44};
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

        runCase(@"navigation_loop_key_ignores_dynamic_numbers_and_coordinates", ^{
            NSString *k1 = [PGNavigationCycleGuard navigationLoopKeyForNodes:@[Btn(@"item_1", @"Count 12", 100)] activity:@"FeedVC"];
            NSString *k2 = [PGNavigationCycleGuard navigationLoopKeyForNodes:@[Btn(@"item_99", @"Count 456", 240)] activity:@"FeedVC"];
            NSString *k3 = [PGNavigationCycleGuard navigationLoopKeyForNodes:@[Btn(@"item_99", @"Count 456", 240)] activity:@"DetailVC"];
            Check([k1 isEqual:k2], @"digit/coord drift keeps identical navigationLoopKey");
            Check(![k1 isEqual:k3], @"different activity yields distinct navigationLoopKey");
        });

        runCase(@"self_loop_and_two_cycle_and_three_cycle_full_edge_circuit_break", ^{
            // 1. Self-loop (period 1, 3 consecutive repeats)
            PGNavigationCycleGuard *g1 = [PGNavigationCycleGuard new];
            Check(![g1 recordTransitionFromLoop:@"A" toLoop:@"A" physicalEdge:@"e1" semanticEdge:@"s1"].detected, @"1st self");
            Check(![g1 recordTransitionFromLoop:@"A" toLoop:@"A" physicalEdge:@"e1" semanticEdge:@"s1"].detected, @"2nd self");
            PGNavigationCycleVerdict *v1 = [g1 recordTransitionFromLoop:@"A" toLoop:@"A" physicalEdge:@"e1" semanticEdge:@"s1"];
            Check(v1.detected && v1.period == 1 && [v1.reason isEqual:@"periodic_cycle"], @"3rd self-loop triggers period-1 break");
            Check([g1 isPhysicalEdgeBlocked:@"e1" semanticEdge:nil], @"physical edge blocked");

            // 2. Three-node cycle A->B->C->A repeated 3 times blocks ALL 3 edges
            PGNavigationCycleGuard *g3 = [PGNavigationCycleGuard new];
            // Initial discovery visits A, B, C cleanly without triggering
            Check(![g3 recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"ab" semanticEdge:@"sab"].detected, @"discover B");
            Check(![g3 recordTransitionFromLoop:@"B" toLoop:@"C" physicalEdge:@"bc" semanticEdge:@"sbc"].detected, @"discover C");
            PGNavigationCycleVerdict *last = nil;
            for (int rep = 0; rep < 3; rep++) {
                last = [g3 recordTransitionFromLoop:@"C" toLoop:@"A" physicalEdge:@"ca" semanticEdge:@"sca"];
                if (rep < 2) Check(!last.detected, @"not yet 3 repeats");
                if (last.detected) break;
                last = [g3 recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"ab" semanticEdge:@"sab"];
                if (last.detected) break;
                last = [g3 recordTransitionFromLoop:@"B" toLoop:@"C" physicalEdge:@"bc" semanticEdge:@"sbc"];
                if (last.detected) break;
            }
            Check(last.detected && last.period == 3, @"three-node cycle detected with period 3");
            Check([g3 isPhysicalEdgeBlocked:@"ab" semanticEdge:nil] &&
                  [g3 isPhysicalEdgeBlocked:@"bc" semanticEdge:nil] &&
                  [g3 isPhysicalEdgeBlocked:@"ca" semanticEdge:nil],
                  @"all three edges in the cycle are circuit-broken together");
            Check([g3 isPhysicalEdgeBlocked:nil semanticEdge:@"sab"], @"semantic edge also blocked");
        });

        runCase(@"progress_resets_window_and_intermittent_repetition_breaks_at_fourth", ^{
            PGNavigationCycleGuard *g = [PGNavigationCycleGuard new];
            // Seed known states A, B, X, Y
            [g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e_ab" semanticEdge:@"s_ab"];
            [g recordTransitionFromLoop:@"B" toLoop:@"X" physicalEdge:@"e_bx" semanticEdge:@"s_bx"];
            [g recordTransitionFromLoop:@"X" toLoop:@"Y" physicalEdge:@"e_xy" semanticEdge:@"s_xy"];
            // Interrupted A->B repeats 4 times inside same progress window
            Check(![g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e1" semanticEdge:@"s_ab"].detected, @"rep 1");
            Check(![g recordTransitionFromLoop:@"B" toLoop:@"X" physicalEdge:@"e_bx" semanticEdge:@"s_bx"].detected, @"noise 1");
            Check(![g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e2" semanticEdge:@"s_ab"].detected, @"rep 2");
            Check(![g recordTransitionFromLoop:@"X" toLoop:@"Y" physicalEdge:@"e_xy" semanticEdge:@"s_xy"].detected, @"noise 2");
            Check(![g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e3" semanticEdge:@"s_ab"].detected, @"rep 3");
            // Progress to brand-new state Z resets suspicion window!
            Check(![g recordTransitionFromLoop:@"Y" toLoop:@"Z" physicalEdge:@"e_yz" semanticEdge:@"s_yz"].detected, @"new state Z resets window");
            Check(![g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e4" semanticEdge:@"s_ab"].detected, @"reset means rep 1 again");
            // Now 3 more A->B with distractors hits 4th occurrence and breaks
            [g recordTransitionFromLoop:@"B" toLoop:@"X" physicalEdge:@"e_bx" semanticEdge:@"s_bx"];
            [g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e5" semanticEdge:@"s_ab"];
            [g recordTransitionFromLoop:@"X" toLoop:@"Y" physicalEdge:@"e_xy" semanticEdge:@"s_xy"];
            [g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e6" semanticEdge:@"s_ab"];
            [g recordTransitionFromLoop:@"Y" toLoop:@"Z" physicalEdge:@"e_yz" semanticEdge:@"s_yz"];
            PGNavigationCycleVerdict *v = [g recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"e7" semanticEdge:@"s_ab"];
            Check(v.detected && [v.reason isEqual:@"intermittent_cycle"] && v.repetitions == 4, @"4th intermittent repeat breaks");
        });

        runCase(@"ttl_expiry_and_restart_decay_unblock_hub_edges", ^{
            PGNavigationCycleGuard *g = [PGNavigationCycleGuard new];
            [g recordTransitionFromLoop:@"A" toLoop:@"A" physicalEdge:@"tab1" semanticEdge:@"s_tab1"];
            [g recordTransitionFromLoop:@"A" toLoop:@"A" physicalEdge:@"tab1" semanticEdge:@"s_tab1"];
            PGNavigationCycleVerdict *v = [g recordTransitionFromLoop:@"A" toLoop:@"A" physicalEdge:@"tab1" semanticEdge:@"s_tab1"];
            Check(v.detected && [g isPhysicalEdgeBlocked:@"tab1" semanticEdge:@"s_tab1"], @"blocked immediately after cycle");
            // Half TTL on restart: 40 -> 20
            [g decayBlocksOnRestart];
            Check([g isPhysicalEdgeBlocked:@"tab1" semanticEdge:@"s_tab1"], @"still blocked right after single restart decay");
            // Advance 20 transitions to expire remaining TTL
            for (int i = 0; i < 20; i++) {
                NSString *from = [NSString stringWithFormat:@"N%d", i];
                NSString *to = [NSString stringWithFormat:@"N%d", i + 1];
                [g recordTransitionFromLoop:from toLoop:to physicalEdge:@"step" semanticEdge:@"s_step"];
            }
            Check(![g isPhysicalEdgeBlocked:@"tab1" semanticEdge:@"s_tab1"], @"edge auto-unblocks after TTL expires");
            Check(g.blockedEdgeCount == 0, @"blockedEdgeCount drops to 0 after expiry");
        });

        NSData *json = [NSJSONSerialization dataWithJSONObject:results options:0 error:nil];
        puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
        for (NSDictionary *r in results) {
            if (![r[@"passed"] boolValue]) return 1;
        }
        return 0;
    }
}
'''


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang")
class NavigationCycleGuardTests(unittest.TestCase):
    def test_navigation_cycle_guard(self):
        with tempfile.TemporaryDirectory(prefix="pg-cycle-guard-") as folder:
            build = Path(folder)
            driver = build / "driver.m"
            driver.write_text(DRIVER, encoding="utf-8")
            sources = [
                PRODUCTION / "peregrine-behavior/screen/PGElementTree.m",
                PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m",
                PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m",
                PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m",
                PRODUCTION / "peregrine-behavior/strategy/PGNavigationCycleGuard.m",
                driver,
            ]
            command = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-framework", "Foundation", "-framework", "CoreGraphics",
            ]
            for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(inc)]
            command += [str(s) for s in sources] + ["-o", str(build / "cycle_guard")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
            ran = subprocess.run([str(build / "cycle_guard")], capture_output=True, text=True, timeout=30)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            rows = json.loads(ran.stdout)
            for row in rows:
                with self.subTest(case=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
