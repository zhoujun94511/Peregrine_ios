"""Regression tests for long-run exploration anti-degradation (bounded revisit + restart backoff)."""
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
#import "PGModel.h"
#import "PGOperate.h"
#import "PGElementTree.h"
#import "PGActionOutcomeMemory.h"

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"LongRunFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *Btn(NSString *ident, NSString *label, NSString *path, NSInteger y) {
    PGElementNode *n = [PGElementNode new];
    n.type = @"Button"; n.identifier = ident; n.label = label; n.value = @"";
    n.controller = @"HomeVC"; n.path = path; n.rect = (PGElementRect){20, y, 160, 44};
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

        runCase(@"multi_control_root_hub_revisits_during_restart_cooldown_instead_of_back_spam", ^{
            PGModel *model = [PGModel new];
            model.selector.space = CGSizeMake(390, 844);
            NSArray<PGElementNode *> *home = @[
                Btn(@"tab.progress", @"Progress", @"0/0", 760),
                Btn(@"tab.profile", @"Profile", @"0/1", 760),
                Btn(@"tab.goals", @"Goals", @"0/2", 760),
            ];
            NSMutableArray<NSNumber *> *cooldowns = [NSMutableArray array];
            model.planningEventHandler = ^(NSDictionary *fields) {
                if ([fields[@"stage"] isEqual:@"cycle"] && [fields[@"phase"] isEqual:@"restart_cooldown"]) {
                    [cooldowns addObject:fields[@"cooldown_attempts"]];
                }
            };

            // Exhaust all 3 home controls once.
            for (int i = 0; i < 3; i++) {
                [model observePlanningNodes:home activity:@"HomeVC"];
                PGOperate *op = [model operateForNodes:home activity:@"HomeVC"];
                Check([op.act isEqual:@"CLICK"], @"initial frontier tap");
                [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"init-%d", i]];
                [model observePlanningNodes:home activity:@"HomeVC"];
            }

            // Simulate stagnant attempts until 1st restart, then verify cooldown=8 and bounded revisit clicks instead of BACK.
            NSUInteger revisitClicks = 0;
            NSUInteger backsAfterFirstRestart = 0;
            for (int step = 0; step < 60; step++) {
                [model observePlanningNodes:home activity:@"HomeVC"];
                PGOperate *op = [model operateForNodes:home activity:@"HomeVC"];
                if (cooldowns.count >= 1 && ![op.recoverySource isEqual:@"exploration_cycle"]) {
                    if ([op.act isEqual:@"CLICK"]) revisitClicks++;
                    if ([op.act isEqual:@"BACK"]) backsAfterFirstRestart++;
                }
                [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"s-%d", step]];
                [model observePlanningNodes:home activity:@"HomeVC"];
                if (cooldowns.count >= 2) break;
            }
            Check(cooldowns.count >= 2, @"should reach at least 2 consecutive restarts in synthetic unchanging hub");
            Check([cooldowns[0] unsignedIntegerValue] == 8, @"1st restart keeps 8-attempt cooldown contract");
            Check([cooldowns[1] unsignedIntegerValue] == 20, @"2nd consecutive restart backs off to 20 attempts (8 -> 20 -> 48 -> 96 -> 160)");
            Check(revisitClicks >= 6, @"cooldown on multi-control hub should perform bounded revisit clicks");
            Check(backsAfterFirstRestart == 0, @"multi-control hub during cooldown must not spam ineffective BACK");
        });

        runCase(@"pagination_swipe_does_not_open_recovery_episode_and_restart_clears_selector_blacklist", ^{
            PGModel *model = [PGModel new];
            model.selector.space = CGSizeMake(390, 844);
            PGElementNode *c1 = Btn(@"cell.1", @"Item 1", @"0/0", 120); c1.type = @"Cell";
            PGElementNode *c2 = Btn(@"cell.2", @"Item 2", @"0/1", 200); c2.type = @"Cell";
            PGElementNode *c3 = Btn(@"cell.3", @"Item 3", @"0/2", 280); c3.type = @"Cell";
            NSArray<PGElementNode *> *feed = @[c1, c2, c3];
            for (int i = 0; i < 3; i++) {
                [model observePlanningNodes:feed activity:@"FeedVC"];
                PGOperate *op = [model operateForNodes:feed activity:@"FeedVC"];
                [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"f-%d", i]];
                [model observePlanningNodes:feed activity:@"FeedVC"];
            }
            [model observePlanningNodes:feed activity:@"FeedVC"];
            PGOperate *pag = [model operateForNodes:feed activity:@"FeedVC"];
            Check([pag.act isEqual:@"SWIPE_UP"], @"exhausted 3-cell feed should emit pagination SWIPE_UP");
            Check(pag.recoverySource.length == 0, @"pagination SWIPE_UP must not set recoverySource");

            // Blacklisted selector action is cleared upon actual RESTART.
            [model.selector blacklistActionID:@"stale.tab"];
            NSSet *beforeBlocked = [model.selector valueForKey:@"blockedActionIDs"];
            Check([beforeBlocked containsObject:@"stale.tab"], @"blacklisted before restart");
            for (int step = 0; step < 30; step++) {
                [model observePlanningNodes:feed activity:@"FeedVC"];
                PGOperate *op = [model operateForNodes:feed activity:@"FeedVC"];
                [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"r-%d", step]];
                if ([op.act isEqual:@"RESTART"]) break;
            }
            NSSet *afterBlocked = [model.selector valueForKey:@"blockedActionIDs"];
            Check(![afterBlocked containsObject:@"stale.tab"], @"selector blacklist must clear on RESTART");
        });

        runCase(@"outcome_memory_softens_permanent_avoidance_on_restart", ^{
            PGActionOutcomeMemory *mem = [[PGActionOutcomeMemory alloc] initWithCapacity:16];
            PGElementNode *btn = Btn(@"hub.tab", @"Goals", @"0/0", 760);
            NSArray<PGElementNode *> *page = @[btn];
            for (int i = 0; i < 3; i++) {
                [mem observeNodes:page activity:@"HomeVC" readable:YES];
                PGOperate *op = [PGOperate clickOnNode:btn];
                [mem noteExecution:op succeeded:YES sourceNodes:page executionID:[NSString stringWithFormat:@"no-%d", i] finishedAt:100 + i];
                [mem observeNodes:page activity:@"HomeVC" readable:YES];
            }
            Check([mem shouldAvoidNode:btn], @"avoided after 3 unchanged outcomes");
            [mem softenAvoidedOnRestart];
            Check(![mem shouldAvoidNode:btn], @"permanent avoidance softens on cycle restart");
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
class LongRunExplorationTests(unittest.TestCase):
    def test_long_run_bounded_revisit_and_restart_backoff(self):
        with tempfile.TemporaryDirectory(prefix="pg-long-run-") as folder:
            build = Path(folder)
            driver = build / "driver.m"
            driver.write_text(DRIVER, encoding="utf-8")
            sources = sorted(
                p for p in (PRODUCTION / "peregrine-behavior").rglob("*.m")
            ) + [driver]
            command = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-framework", "Foundation", "-framework", "CoreGraphics",
            ]
            for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(inc)]
            command += [str(s) for s in sources] + ["-o", str(build / "long_run")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
            ran = subprocess.run([str(build / "long_run")], capture_output=True, text=True, timeout=30)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            rows = json.loads(ran.stdout)
            for row in rows:
                with self.subTest(case=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
