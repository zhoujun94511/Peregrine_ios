import datetime
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

LAUNCH_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CRASH_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "crash"))
for p in (LAUNCH_DIR, CRASH_DIR):
    if p not in sys.path:
        sys.path.insert(0, p)

import collect as crash_collect  # noqa: E402
import core as launch_core  # noqa: E402
import exploration_benchmark as launch_bench  # noqa: E402
import perf as launch_perf  # noqa: E402
import run_health as launch_health  # noqa: E402
import runtest as launch_runtest  # noqa: E402
import server as launch_server  # noqa: E402
import source_report as crash_source_report  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"

NATIVE_AUDIT_DRIVER = r'''
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGCommandPlayer.h"
#import "PGInputGenerator.h"
#import "PGNavigationCycleGuard.h"
#import "PGOperate.h"
#import "PGHitTestEvidence.h"
#import "PGVisibilityEvidence.h"
#import "PGExplorationState.h"
#import "PGActionOutcomeMemory.h"
#import "PGSourceDiagnostics.h"
#import "PGAnomalyTrail.h"

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"NativeAuditTestFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *MakeNode(NSString *type, NSString *ident, NSString *label, PGElementRect rect, BOOL clickable) {
    PGElementNode *n = [PGElementNode new];
    n.type = type;
    n.identifier = ident ?: @"";
    n.label = label ?: @"";
    n.value = @"";
    n.controller = @"DemoVC";
    n.path = @"0/1";
    n.rect = rect;
    n.visible = YES;
    n.enabled = @YES;
    n.clickable = clickable;
    n.interactive = clickable;
    n.children = @[];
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

        runCase(@"protected_scene_preserves_top_right_close_tap_at_exact_center", ^{
            CGSize screen = CGSizeMake(390, 844);
            PGElementNode *closeBtn = MakeNode(@"Button", @"ad_close", @"Close", (PGElementRect){348, 8, 32, 32}, YES);
            PGOperate *op = [PGOperate clickOnNode:closeBtn];
            BOOL guardedNormal = NO;
            for (NSInteger i = 0; i < 16; i++) {
                PGGesture *normal = [PGCommandPlayer gestureForOperate:op inNodes:@[closeBtn] screen:screen protectedScene:NO];
                if (normal.kind == PGGestureKindNone) { guardedNormal = YES; break; }
            }
            Check(guardedNormal, @"normal exploration must guard y<=44 status-bar tap");
            for (NSInteger i = 0; i < 16; i++) {
                PGGesture *prot = [PGCommandPlayer gestureForOperate:op inNodes:@[closeBtn] screen:screen protectedScene:YES];
                Check(prot.kind == PGGestureKindTap, @"protected-scene close tap must never be dropped by status-bar guard");
                Check(prot.start.left == 364 && prot.start.top == 24,
                      @"protected-scene close tap must target exact center without random jitter");
            }
        });

        runCase(@"stepper_and_segmented_avoid_center_divider_and_search_probe_is_short", ^{
            CGSize screen = CGSizeMake(390, 844);
            PGElementNode *stepper = MakeNode(@"Stepper", @"qty", @"Quantity", (PGElementRect){100, 300, 100, 40}, YES);
            PGOperate *op = [PGOperate clickOnNode:stepper];
            PGGesture *g = [PGCommandPlayer gestureForOperate:op inNodes:@[stepper] screen:screen protectedScene:NO];
            Check(g.kind == PGGestureKindTap && g.start.left == 175 && g.start.top == 320,
                  @"Stepper tap must target 75% offset instead of inactive center divider");
            PGElementNode *search = MakeNode(@"SearchField", @"food_search", @"Search", (PGElementRect){20, 120, 350, 40}, YES);
            PGInputGenerator *gen = [[PGInputGenerator alloc] initWithSeed:42 casesPerField:1 maxLength:64];
            PGInputCase *ic = [gen nextCaseForNode:search];
            Check(ic != nil && [ic.className isEqualToString:@"search_probe"] && ic.text.length == 1,
                  @"SearchField must prefer search_probe and generate a 1-char high-hit probe");
        });

        runCase(@"cycle_guard_tick_step_expires_blocks_without_new_transitions", ^{
            PGNavigationCycleGuard *guard = [[PGNavigationCycleGuard alloc] init];
            for (NSInteger i = 0; i < 4; i++) {
                [guard recordTransitionFromLoop:@"A" toLoop:@"B" physicalEdge:@"A|actA|B" semanticEdge:@"A|actA|B"];
                [guard recordTransitionFromLoop:@"B" toLoop:@"A" physicalEdge:@"B|actB|A" semanticEdge:@"B|actB|A"];
            }
            Check([guard isPhysicalEdgeBlocked:@"A|actA|B" semanticEdge:@"A|actA|B"], @"cycle must block A|actA|B");
            for (NSInteger i = 0; i < 41; i++) {
                [guard tickStep];
            }
            Check(![guard isPhysicalEdgeBlocked:@"A|actA|B" semanticEdge:@"A|actA|B"], @"tickStep must expire cycle block after TTL");
        });

        runCase(@"operate_source_node_type_preserves_hit_test_when_name_is_diagnostic_tag", ^{
            PGElementNode *btn = MakeNode(@"Button", @"cta_btn", @"Continue", (PGElementRect){40, 200, 200, 48}, YES);
            btn.geometry = [PGElementGeometry geometryFromFields:@{
                @"frame": @[@40.0, @200.0, @200.0, @48.0],
                @"clip": @[@0.0, @0.0, @390.0, @844.0],
            }];
            btn.hitTest = [PGHitTestEvidence evidenceFromFields:@{
                @"basis": @"uikit_hit_test",
                @"point": @[@140.0, @224.0],
                @"reachable": @NO,
            } geometry:btn.geometry];
            PGOperate *op = [PGOperate clickOnNode:btn];
            op.name = @"entry:cta_continue";
            Check([op.sourceNodeType isEqualToString:@"Button"], @"clickOnNode must preserve sourceNodeType");
            Check([PGHitTestEvidence denialForOperate:op nodes:@[btn]] != nil,
                  @"blocked hitTest must still deny operate even when operate.name carries a diagnostic tag");
        });

        runCase(@"stepper_and_picker_mute_self_value_action_key_explosion", ^{
            PGExplorationStateMemory *sm = [[PGExplorationStateMemory alloc] init];
            PGElementNode *s1 = MakeNode(@"Stepper", @"qty_stepper", @"Quantity", (PGElementRect){40, 240, 120, 36}, YES);
            s1.value = @"1";
            PGExplorationState *st1 = [sm observeNodes:@[s1] activity:@"DemoVC"];
            NSString *k1 = [st1 actionKeyForNode:s1];
            PGElementNode *s2 = MakeNode(@"Stepper", @"qty_stepper", @"Quantity", (PGElementRect){40, 240, 120, 36}, YES);
            s2.value = @"2";
            PGExplorationState *st2 = [sm observeNodes:@[s2] activity:@"DemoVC"];
            NSString *k2 = [st2 actionKeyForNode:s2];
            Check(k1.length > 0 && [k1 isEqualToString:k2], @"Stepper value increments must not mint distinct actionKeys");
        });

        runCase(@"action_outcome_memory_separates_content_cooldown_from_protected_cooldown", ^{
            PGActionOutcomeMemory *mem = [[PGActionOutcomeMemory alloc] initWithCapacity:32];
            PGElementNode *btn = MakeNode(@"Button", @"feed_more", @"More", (PGElementRect){40, 200, 160, 44}, YES);
            for (NSInteger step = 1; step <= 3; step++) {
                NSString *eid = [NSString stringWithFormat:@"e%ld", (long)step];
                if (step > 1) {
                    mem.planningOutcome = @{@"execution_id": [NSString stringWithFormat:@"e%ld", (long)(step - 1)], @"result": @"content_changed"};
                }
                [mem observeNodes:@[btn] activity:@"FeedVC" readable:YES];
                PGOperate *op = [PGOperate clickOnNode:btn];
                [mem noteExecution:op succeeded:YES sourceNodes:@[btn] executionID:eid];
            }
            mem.planningOutcome = @{@"execution_id": @"e3", @"result": @"content_changed"};
            [mem observeNodes:@[btn] activity:@"FeedVC" readable:YES];
            Check([mem shouldAvoidNode:btn], @"3 content-only changes must trigger content_changed_cooldown");
            NSArray<NSDictionary *> *events = [mem drainEvents];
            BOOL sawContentCooldown = NO;
            BOOL sawProtectedAvoided = NO;
            for (NSDictionary *ev in events) {
                if ([ev[@"stage"] isEqual:@"avoided"] && [ev[@"reason"] isEqual:@"content_changed_cooldown"]) {
                    sawContentCooldown = YES;
                }
                if ([ev[@"stage"] isEqual:@"protected_avoided"]) {
                    sawProtectedAvoided = YES;
                }
            }
            Check(sawContentCooldown && !sawProtectedAvoided,
                  @"content_changed_cooldown must emit ordinary avoided without masquerading as protected_avoided");
        });

        runCase(@"source_diagnostics_preserves_truncated_and_visited_nodes", ^{
            NSDictionary *obs = [PGSourceDiagnostics observationFieldsForSource:@"stub" rawTree:@[@{
                @"source_diagnostics": @{
                    @"version": @1,
                    @"scope": @"eligible_probe_requests",
                    @"truncated": @YES,
                    @"visited_nodes": @4096,
                    @"requests": @12,
                    @"attempts": @12,
                    @"hit_test_calls": @12,
                    @"target": @9,
                    @"blocked": @3,
                    @"unknown": @0,
                    @"unknown_reasons": @{},
                },
            }] nodes:@[] failed:NO durationMillis:4.0];
            NSDictionary *probe = obs[@"source_probe"];
            Check([probe[@"truncated"] isEqual:@YES], @"PGSourceProbe must preserve boolean truncated");
            Check([probe[@"visited_nodes"] isEqual:@4096], @"PGSourceProbe must preserve visited_nodes count");
        });

        runCase(@"anomaly_trail_closes_relaunch_window_on_finish_without_epoch_uptime_mix", ^{
            PGAnomalyTrail *trail = [[PGAnomalyTrail alloc] init];
            [trail noteEvent:@{@"event_type": @"app_restart", @"restart_id": @"r1", @"phase": @"attempt", @"uptime": @100.0, @"timestamp": @"2026-12-11T10:00:00Z"}];
            [trail noteEvent:@{@"event_type": @"exploration_outcome", @"stage": @"no_progress", @"page_key": @"p1"}];
            [trail finish];
            NSDictionary *anomalies = [trail fields][@"anomalies"];
            Check([anomalies[@"relaunch_yield_windows"] isEqual:@1], @"finish must close active relaunch window");
            Check([anomalies[@"relaunch_zero_yield_windows"] isEqual:@1], @"zero-yield relaunch window must be counted on finish");
        });

        NSData *json = [NSJSONSerialization dataWithJSONObject:results options:0 error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
        fwrite("\n", 1, 1, stdout);
    }
    return 0;
}
'''


class AuditFixesTests(unittest.TestCase):
    def test_runtest_command_includes_tunnel_info_port(self):
        cmd = launch_runtest.runtest_command("/usr/local/bin/ios", "UDID-1", "explore", "/tmp/r.log")
        self.assertIn("--tunnel-info-port", cmd)
        idx = cmd.index("--tunnel-info-port")
        self.assertEqual(cmd[idx + 1], str(launch_core.TUNNEL_INFO_PORT))

    def test_runtest_prepare_passes_tunnel_port_and_clean_env(self):
        captured = {}

        def fake_run(cmd, **kwargs):
            captured["cmd"] = cmd
            captured["env"] = kwargs.get("env")
            return mock.Mock(returncode=0, stdout="ok\n")

        with mock.patch.dict(os.environ, {"ENABLE_GO_IOS_AGENT": "1"}, clear=False), \
             mock.patch.object(launch_runtest, "go_ios", return_value="/bin/ios"), \
             mock.patch.object(launch_runtest, "ensure_tunnel"), \
             mock.patch.object(launch_runtest.subprocess, "run", side_effect=fake_run):
            launch_runtest.prepare("UDID-2")

        self.assertIn("--tunnel-info-port", captured["cmd"])
        self.assertNotIn("ENABLE_GO_IOS_AGENT", captured["env"] or {})

    def test_collect_header_prefilter_skips_full_read_for_out_of_window_ips(self):
        with tempfile.TemporaryDirectory() as tmp:
            old_ips = os.path.join(tmp, "old.ips")
            with open(old_ips, "w", encoding="utf-8") as handle:
                handle.write(json.dumps({
                    "bug_type": "309",
                    "bundleID": "com.demo.app",
                    "timestamp": "2020-01-01 00:00:00.00 +0000",
                }) + "\n" + "{\"huge\": true}")
            since = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
            until = datetime.datetime(2026, 1, 2, tzinfo=datetime.timezone.utc)
            with mock.patch.object(crash_collect, "_read_report_raw", side_effect=AssertionError("must not read body")):
                found = crash_collect.collect_reports(tmp, "com.demo.app", "Demo", since, until)
            self.assertEqual(found, [])

    def test_core_run_artifacts_does_not_create_directories(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(launch_core, "ROUNDS_DIR", tmp):
                paths = launch_core.run_artifacts("20990101-000000")
                self.assertTrue(paths)
                self.assertEqual(os.listdir(tmp), [])

    def test_core_backend_does_not_mutate_os_environ(self):
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("PEREGRINE_BACKEND", None)
            chosen = launch_core.backend()
            self.assertIn(chosen, launch_core.BACKENDS)
            self.assertNotIn("PEREGRINE_BACKEND", os.environ)

    def test_session_read_output_exception_still_closes_master_and_marks_collected(self):
        r_fd, w_fd = os.pipe()
        os.close(w_fd)
        session = launch_server.Session.__new__(launch_server.Session)
        session.lock = launch_server.threading.Lock()
        session.log_lock = launch_server.threading.Lock()
        session._log_file = None
        session._log_file_path = ""
        session._log_chunks = launch_server.deque()
        session._log_len = 0
        session.proc = None
        session.collecting = True
        session.exit_code = None
        session.prefs = {"collected": False, "logPath": ""}

        stopped = []
        marked = []

        class FakeSampler:
            def stop(self):
                stopped.append(True)

            def line(self):
                return "perf"

        session._begin_log_file = mock.Mock(side_effect=OSError("disk full"))
        session._close_log_file_unlocked = mock.Mock()
        session._write_log_file = mock.Mock()
        session._pull_device_files = mock.Mock(return_value=[])
        session._collect_crashes = mock.Mock(return_value=[])
        session._mark_collected = lambda errors=(), log_path=None, task_end=None: marked.append((list(errors), log_path))

        crash = {"hostPerf": FakeSampler(), "deviceOut": "/tmp", "perf": False}
        session._read_output(r_fd, "/tmp/nonexistent.log", None, crash, "")

        self.assertEqual(len(stopped), 1, "hostPerf must be stopped exactly once on exception")
        self.assertEqual(len(marked), 1, "_mark_collected must be called on exception")
        self.assertTrue(any("disk full" in err for err in marked[0][0]))
        with self.assertRaises(OSError):
            os.fstat(r_fd)

    def test_perf_step_growth_bisect_matches_exact_deltas(self):
        rows = [
            {"timestamp": "2026-12-10T10:00:00Z", "pid": 100, "physFootprint": 10},
            {"timestamp": "2026-12-10T10:00:05Z", "pid": 100, "physFootprint": 25},
            {"timestamp": "2026-12-10T10:00:10Z", "pid": 100, "physFootprint": 70},
            {"timestamp": "2026-12-10T10:00:15Z", "pid": 200, "physFootprint": 90},
        ]
        t0 = launch_perf.parse_time("2026-12-10T10:00:00Z")
        t1 = launch_perf.parse_time("2026-12-10T10:00:05Z")
        t2 = launch_perf.parse_time("2026-12-10T10:00:10Z")
        steps = [(t0, 1, "tap A"), (t1, 2, "tap B"), (t2, 3, "tap C")]
        growth = launch_perf.step_growth(rows, steps)
        # Step 1: 25-10=15; Step 2: 70-25=45; Step 3 crosses pid 100->200 so skipped.
        self.assertEqual(growth, [(45, 2, "tap B"), (15, 1, "tap A")])

    def test_source_report_accepts_reprobed_and_reconnected_reasons(self):
        self.assertIn("reprobed_after_restart", crash_source_report.SELECTION_REASONS)
        self.assertIn("restart_reprobe_failed", crash_source_report.SELECTION_REASONS)
        self.assertIn("reconnected", crash_source_report.SELECTION_REASONS)
        events = [
            {"event_type": "task_start", "task_id": "t1", "result": "com.demo.app", "timestamp": "2026-12-10T10:00:00Z"},
            {
                "event_type": "source_selection",
                "diagnostics_version": 1,
                "task_id": "t1",
                "timestamp": "2026-12-10T10:00:02Z",
                "selection_reason": "reprobed_after_restart",
                "stub_alive": True,
                "port_enabled": True,
            },
            {"event_type": "task_end", "task_id": "t1", "result": "duration_reached", "timestamp": "2026-12-10T10:01:00Z"},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            ev_path = os.path.join(tmp, "peregrine-events.jsonl")
            with open(ev_path, "w", encoding="utf-8") as handle:
                for row in events:
                    handle.write(json.dumps(row) + "\n")
            diag = crash_source_report.read_source_events(ev_path)
        self.assertEqual(len(diag["source_selections"]), 1)
        self.assertEqual(diag["source_selections"][0]["selection_reason"], "reprobed_after_restart")
        self.assertTrue(diag["source_selections"][0]["stub_alive"])

    def test_collect_iso_parse_time_jetsam_maxcomlen_and_hang_exact_match(self):
        dt = crash_collect.parse_time("2026-12-10T10:20:30.125+08:00")
        self.assertEqual(dt.utctimetuple()[:6], (2026, 12, 10, 2, 20, 30))
        dt_z = crash_collect.parse_time("2026-12-10T02:20:30.500Z")
        self.assertEqual(dt_z.utctimetuple()[:6], (2026, 12, 10, 2, 20, 30))

        # Substring false-positive must be rejected on hang reports:
        self.assertFalse(crash_collect._hang_matches(
            {"app_name": "MyAppService"}, None,
            "Command: MyAppService\nPath: /Applications/MyAppService.app/MyAppService\n",
            "com.demo.App", "App"
        ))
        self.assertTrue(crash_collect._hang_matches(
            {"app_name": "App"}, None,
            "Command: App\nPath: /private/var/containers/Bundle/Application/X/App.app/App\n",
            "com.demo.App", "App"
        ))

        # Jetsam MAXCOMLEN (16-char kernel truncation) must match long executable names:
        with tempfile.TemporaryDirectory() as tmp:
            jetsam_ips = os.path.join(tmp, "JetsamEvent-2026-12-10.ips")
            header = {"bug_type": "298", "timestamp": "2026-12-10 02:20:30.00 +0000"}
            long_exec = "SuperLongTargetApplication"
            trunc_exec = long_exec[:16]
            body = {
                "largestProcess": trunc_exec,
                "processes": [{"name": trunc_exec, "rpages": 65536, "reason": "per-process-limit"}],
                "pageSize": 16384,
            }
            with open(jetsam_ips, "w", encoding="utf-8") as handle:
                handle.write(json.dumps(header) + "\n" + json.dumps(body))
            since = datetime.datetime(2026, 12, 10, 0, 0, tzinfo=datetime.timezone.utc)
            until = datetime.datetime(2026, 12, 10, 4, 0, tzinfo=datetime.timezone.utc)
            found = crash_collect.collect_reports(tmp, "com.demo.superlong", long_exec, since, until)
            self.assertEqual(len(found), 1)
            self.assertEqual(found[0]["kind"], "jetsam")

    def test_exploration_yield_summary_isolates_latest_task_id(self):
        events = [
            {"event_type": "task_start", "task_id": "old_task"},
            {"event_type": "app_restart", "task_id": "old_task", "phase": "attempt", "timestamp": "2026-12-10T10:00:00Z"},
            {"event_type": "task_end", "task_id": "old_task", "timestamp": "2026-12-10T10:00:20Z"},
            {"event_type": "task_start", "task_id": "new_task"},
            {"event_type": "app_restart", "task_id": "new_task", "phase": "attempt", "timestamp": "2026-12-10T10:01:00Z"},
            {"event_type": "exploration_planning", "task_id": "new_task", "stage": "novelty", "kind": "page", "timestamp": "2026-12-10T10:01:05Z"},
            {"event_type": "task_end", "task_id": "new_task", "timestamp": "2026-12-10T10:01:20Z"},
        ]
        summary = launch_health.exploration_yield_summary(events)
        self.assertEqual(summary["relaunch_yield"]["windows"], 1)
        self.assertEqual(summary["relaunch_yield"]["novel_pages"], 1)
        self.assertEqual(summary["relaunch_yield"]["zero_yield_windows"], 0)

    def test_host_watchdog_ignores_non_runner_noise_during_pulse_stall_and_forwards_env(self):
        wd = launch_core.HostWatchdog(duration_minutes=10, grace_seconds=60.0, stall_seconds=180.0, pulse_stall_grace=20.0, started_at=0.0)
        wd.note_output("run pulse stalled 90s\n", now=10.0)
        wd.note_output("2026-12-10 xcodebuild background diagnostic line\n", now=15.0)
        self.assertEqual(wd.check(31.0), "pulse_stalled", "non-runner noise must not reset pulse_stalled_at")

        wd2 = launch_core.HostWatchdog(duration_minutes=10, grace_seconds=60.0, stall_seconds=180.0, pulse_stall_grace=20.0, started_at=0.0)
        wd2.note_output("run pulse stalled 90s\n", now=10.0)
        wd2.note_output("ui source snapshot nodes 18\n", now=15.0)
        self.assertEqual(wd2.check(31.0), "", "real runner progress output must clear pulse_stalled_at")

        with mock.patch.dict(os.environ, {"PEREGRINE_BACKEND": "goios"}, clear=False):
            env = launch_core.test_environment(
                "com.demo.app", 5, 300, 1234,
                extra={"PEREGRINE_SEED": "42", "PEREGRINE_BUILD_VERSION": "108", "SCENE_CALLBACK": "https://cb.example"},
            )
        self.assertEqual(env.get("TEST_RUNNER_PEREGRINE_SEED"), "42")
        self.assertEqual(env.get("TEST_RUNNER_PEREGRINE_BUILD_VERSION"), "108")
        self.assertEqual(env.get("TEST_RUNNER_SCENE_CALLBACK"), "https://cb.example")
        self.assertNotIn("TEST_RUNNER_PEREGRINE_BACKEND", env)

    def test_benchmark_events_yield_recognizes_swipeup_and_dedups_restart_phases(self):
        events = [
            {"event_type": "observation_source", "source": "snapshot"},
            {"event_type": "action_end", "execution_id": "e1", "action": {"type": "SWIPEUP", "state_id": "p1"}, "progressed": True},
            {"event_type": "blind_grid_action", "execution_id": "e2"},
            {"event_type": "action_end", "execution_id": "e2", "action": {"type": "CLICK", "state_id": "p1"}, "progressed": False},
            {"event_type": "app_restart", "phase": "attempt"},
            {"event_type": "app_restart", "phase": "terminate"},
            {"event_type": "app_restart", "phase": "activate"},
            {"event_type": "action_end", "execution_id": "e3", "action": {"type": "CLICK", "state_id": "p2"}, "progressed": True},
        ]
        metrics = launch_bench.compute_events_yield_breakdown(events)
        self.assertEqual(metrics["total_actions"], 3)
        self.assertAlmostEqual(metrics["scroll_yield"], 1.0)
        self.assertAlmostEqual(metrics["relaunch_yield"], 1.0)

    @unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang")
    def test_native_audit_contracts(self):
        with tempfile.TemporaryDirectory(prefix="pg-native-audit-") as folder:
            build = Path(folder)
            driver = build / "driver.m"
            driver.write_text(NATIVE_AUDIT_DRIVER, encoding="utf-8")
            prefix = build / "prefix.h"
            prefix.write_text("#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n", encoding="utf-8")
            sources = [
                PRODUCTION / "peregrine-behavior/screen/PGElementTree.m",
                PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m",
                PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m",
                PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m",
                PRODUCTION / "peregrine-behavior/screen/PGOverlayRules.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisualControlEvidence.m",
                PRODUCTION / "peregrine-behavior/operate/PGOperate.m",
                PRODUCTION / "peregrine-behavior/operate/PGCommandPlayer.m",
                PRODUCTION / "peregrine-behavior/operate/PGInputGenerator.m",
                PRODUCTION / "peregrine-behavior/operate/PGActionSafety.m",
                PRODUCTION / "peregrine-runner/run/PGTargetBinding.m",
                PRODUCTION / "peregrine-behavior/strategy/PGNavigationCycleGuard.m",
                PRODUCTION / "peregrine-behavior/strategy/PGExplorationState.m",
                PRODUCTION / "peregrine-behavior/strategy/PGActionFilter.m",
                PRODUCTION / "peregrine-behavior/flow/PGActionOutcomeMemory.m",
                PRODUCTION / "peregrine-behavior/flow/PGProtectedExcursion.m",
                PRODUCTION / "peregrine-behavior/session/PGSession.m",
                PRODUCTION / "peregrine-behavior/session/PGEnvironment.m",
                PRODUCTION / "peregrine-behavior/session/PGLexicon.m",
                PRODUCTION / "peregrine-runner/record/PGSourceDiagnostics.m",
                PRODUCTION / "peregrine-runner/record/PGAnomalyTrail.m",
                driver,
            ]
            command = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-include", str(prefix),
                "-I", str(ROOT / "tools/launch/tests/native"),
                "-framework", "Foundation", "-framework", "CoreGraphics",
            ]
            for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(inc)]
            command += [str(s) for s in sources] + ["-o", str(build / "native_audit")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
            ran = subprocess.run([str(build / "native_audit")], capture_output=True, text=True, timeout=30)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            rows = json.loads(ran.stdout)
            for row in rows:
                with self.subTest(case=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason"))


if __name__ == "__main__":
    unittest.main()
