"""Verify optional exploration counters through the production report writer."""
import importlib.util
import json
import pathlib
import platform
import shutil
import subprocess
import tempfile
import unittest
from datetime import datetime, timezone


ROOT = pathlib.Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("exploration_crash_collect", ROOT / "tools/crash/collect.py")
collect = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(collect)

MOMENT = datetime(2026, 10, 31, 2, tzinfo=timezone.utc)
HEADING = "## 普通探索反馈计量"
METRICS = (
    ("exploration_progress_observations", "后续语义树变化观察"),
    ("exploration_no_progress", "执行后无进展观察"),
    ("exploration_no_progress_reclassified", "外部返回后重分类观察"),
    ("exploration_outcome_interruptions", "结果归因中断"),
    ("exploration_protected_entries", "普通动作关联保护入口"),
    ("exploration_protected_returns", "保护场景往返观察"),
    ("exploration_protected_transitions", "保护后普通观察变化"),
    ("exploration_protected_avoided", "保护入口过滤目标数量"),
    ("exploration_avoided_targets", "过滤目标数量"),
    ("target_readiness_waits", "目标就绪等待观察"),
    ("target_readiness_ready", "目标局部稳定通过"),
    ("target_readiness_cancelled", "目标就绪取消计划"),
    ("target_readiness_interruptions", "目标就绪计划中断"),
    ("preparation_cancelled", "准备失败退避计划"),
    ("preparation_waits", "候选退避等待观察"),
    ("preparation_budget_exits", "准备预算退出请求"),
    ("preparation_retry_releases", "候选退避到期记录"),
    ("preparation_execution_resets", "执行反馈结束准备预算"),
)
RECOVERY_HEADING = "## 恢复后验验证计量"
RECOVERY_METRICS = (
    ("recovery_episodes_started", "恢复轮次开始"),
    ("recovery_episodes_recovered", "后验确认离开原状态"),
    ("recovery_episodes_not_recovered", "后验未恢复"),
    ("recovery_episodes_failed", "恢复执行失败"),
    ("recovery_episodes_unknown", "恢复结果未知"),
    ("recovery_episodes_interrupted", "恢复验证中断"),
    ("recovery_duration_ms", "恢复累计耗时（ms）"),
    ("recovery_verification_waits", "恢复后验验证等待观察"),
)


def summary_line(counts):
    pairs = " ".join("%s %d" % pair for pair in counts.items())
    return "2026-10-31 02:00:00 Runner[1:2] anomaly summary " + pairs


def raw_json(value):
    # Comparing serialized evidence distinguishes booleans from integers and
    # accommodates the NaN/Infinity values accepted by the existing JSON writer.
    return json.dumps(value, sort_keys=True, ensure_ascii=False)


NATIVE_TRAIL = platform.system() == "Darwin" and shutil.which("xcrun") is not None


class ExplorationReportTests(unittest.TestCase):
    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_back_gesture_transport_metrics_do_not_claim_page_exit(self):
        summary, markdown = self.report_events([
            {"event_type": "back_gesture", "phase": "prepared"},
            {"event_type": "back_gesture", "phase": "command_returned"},
            {"event_type": "back_gesture", "phase": "rejected", "reason": "invalid_window"},
            {"event_type": "back_gesture", "phase": "rejected", "reason": "window_changed"},
            {"event_type": "back_gesture", "phase": [], "reason": []},
            {"event_type": "exploration_planning", "stage": "cycle", "phase": "back_preparation_refused"},
        ])
        for key in ("back_gesture_prepared", "back_gesture_commands_returned",
                    "back_gesture_invalid_windows", "back_gesture_window_changes"):
            self.assertEqual(summary[key], 1)
        self.assertEqual(summary["hang_detected"], 0)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertEqual(summary.get("planning_navigation", 0), 0)
        self.assertEqual(summary["planning_back_preparation_refusals"], 1)
        self.assertIn("| 返回手势调用完成 | 1 |", markdown)
        self.assertIn("不代表返回成功，离页由后验确认", markdown)
        old, old_markdown = self.report_events([{"event_type": "task_start"}])
        for key in ("back_gesture_prepared", "back_gesture_commands_returned",
                    "back_gesture_invalid_windows", "back_gesture_window_changes"):
            self.assertNotIn(key, old)
        self.assertNotIn("| 返回手势准备 |", old_markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_undelivered_plans_are_diagnostic_counts_without_coverage_credit(self):
        summary, markdown = self.report_events([
            {"event_type": "preparation_budget", "stage": "cancelled", "reason": "candidate_scope_changed"},
            {"event_type": "preparation_budget", "stage": "cancelled", "reason": "execution_not_injected"},
            {"event_type": "preparation_budget", "stage": "waiting", "reason": "execution_not_injected"},
            {"event_type": "preparation_budget", "stage": "cancelled", "reason": []},
            {"event_type": "exploration_planning", "stage": "cycle", "phase": "ineffective_back"},
        ])
        self.assertEqual(summary["preparation_scope_cancellations"], 1)
        self.assertEqual(summary["preparation_delivery_failures"], 1)
        self.assertEqual(summary["preparation_cancelled"], 3)
        self.assertEqual(summary["planning_ineffective_fallback_backs"], 1)
        self.assertEqual(summary.get("planning_navigation", 0), 0)
        self.assertNotIn("visual_input_attempts", summary)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertEqual(summary["hang_detected"], 0)
        self.assertIn("| 候选变化中止等待计划 | 1 |", markdown)
        self.assertIn("| 执行入口确认未尝试输入 | 1 |", markdown)
        self.assertIn("不含重复、过期或缺失回执", markdown)
        old, old_markdown = self.report_events([{"event_type": "task_start", "preparation_budget_version": 1}])
        for key in ("preparation_scope_cancellations", "preparation_delivery_failures"):
            self.assertNotIn(key, old)
        self.assertNotIn("planning_ineffective_fallback_backs", old)
        self.assertNotIn("| 候选变化中止等待计划 |", old_markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_visual_uncertainty_attempts_do_not_become_coverage_recovery_or_hangs(self):
        summary, markdown = self.report_events([
            {"event_type": "visual_exploration", "phase": "attempt", "new_region": True},
            {"event_type": "visual_exploration", "phase": "attempt", "new_region": False},
            {"event_type": "visual_exploration", "phase": "diversion_requested"},
            {"event_type": "visual_exploration", "phase": "diversion_result", "attempted": True},
            {"event_type": "visual_exploration", "phase": "diversion_result", "attempted": False},
        ])
        expected = dict(visual_input_attempts=2, visual_repeated_input_attempts=1,
                        visual_diversion_requests=1, visual_diversion_attempts=1, visual_diversion_not_injected=1)
        for key, count in expected.items():
            self.assertEqual(summary[key], count)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertNotIn("planning_navigation", summary)
        self.assertEqual(summary["hang_detected"], 0)
        self.assertIn("可能来自不同页面，不据此认定卡死", markdown)
        self.assertIn("不代表送达成功、页面覆盖或业务成功", markdown)
        old, old_markdown = self.report_events([{"event_type": "task_start"}])
        for key in expected:
            self.assertNotIn(key, old)
        self.assertNotIn("视觉探索方向切换请求", old_markdown)
        for value in (1, 0, "true", None, [], {}):
            with self.subTest(value=value):
                invalid, _ = self.report_events([
                    {"event_type": "visual_exploration", "phase": "attempt", "new_region": value},
                    {"event_type": "visual_exploration", "phase": "diversion_result", "attempted": value},
                ])
                for key in expected:
                    self.assertNotIn(key, invalid)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_deferred_frontier_and_image_exhaustion_are_not_coverage_or_recovery(self):
        summary, markdown = self.report_events([
            {"event_type": "exploration_planning", "stage": "choice", "mode": "route", "deferred_frontier_actions": 2},
            {"event_type": "exploration_planning", "stage": "choice", "mode": "frontier", "deferred_frontier_actions": 0},
            {"event_type": "exploration_planning", "stage": "choice", "mode": "exhausted", "deferred_frontier_actions": 3},
            {"event_type": "image_preview_exhausted", "reason": "dedicated_recovery_budget_exhausted"},
        ])
        self.assertEqual(summary["planning_deferred_frontier_choices"], 2)
        self.assertEqual(summary["planning_max_deferred_frontier_actions"], 3)
        self.assertEqual(summary["image_preview_exhaustions"], 1)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertIn("未跑满时长", markdown)
        self.assertIn("不是累计独立目标数", markdown)
        old, old_markdown = self.report_events([{"event_type": "task_start"}])
        for key in ("planning_deferred_frontier_choices", "planning_max_deferred_frontier_actions", "image_preview_exhaustions"):
            self.assertNotIn(key, old)
        self.assertNotIn("大图专用退出耗尽终止", old_markdown)
        for value in (True, -1, 1.5, "3", None, {}, []):
            with self.subTest(value=value):
                invalid, _ = self.report_events([{"event_type": "exploration_planning", "stage": "choice", "deferred_frontier_actions": value}])
                self.assertNotIn("planning_deferred_frontier_choices", invalid)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_paywall_terminal_outcomes_are_distinct_from_waits_and_app_defects(self):
        summary, markdown = self.report_events([
            {"event_type": "paywall_exit", "phase": "exhausted"},
            {"event_type": "paywall_exit", "phase": "exhausted"},
            {"event_type": "paywall_exit_exhausted", "end_reason": "paywall_exit_exhausted"},
            {"event_type": "paywall_exit_unverified", "end_reason": "paywall_exit_unverified"},
        ])
        self.assertEqual(summary["paywall_exit_exhaustions"], 1)
        self.assertEqual(summary["paywall_exit_unverified_ends"], 1)
        self.assertEqual(summary["hang_detected"], 0)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertIn("不是恢复成功、覆盖完成或应用缺陷", markdown)
        old, _ = self.report_events([{"event_type": "task_start"}])
        self.assertNotIn("paywall_exit_exhaustions", old)
        self.assertNotIn("paywall_exit_unverified_ends", old)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_cycle_novelty_and_escape_requests_keep_distinct_meanings(self):
        summary, markdown = self.report_events([
            {"event_type": "task_capability", "exploration_cycle_version": 1},
            {"event_type": "exploration_planning", "stage": "novelty", "kind": "target", "stagnant_attempts": 2},
            {"event_type": "exploration_planning", "stage": "novelty", "kind": "page", "stagnant_attempts": 1},
            {"event_type": "exploration_planning", "stage": "outcome", "result": "navigation", "new_page": False, "new_edge": False, "stagnant_attempts": 8},
            {"event_type": "exploration_planning", "stage": "cycle", "phase": "escape", "act": "SWIPE_UP", "stagnant_attempts": 8},
            {"event_type": "exploration_planning", "stage": "cycle", "phase": "exhausted", "stagnant_attempts": 11},
        ])
        self.assertEqual(summary["exploration_novel_targets"], 1)
        self.assertEqual(summary["exploration_novel_pages"], 1)
        self.assertEqual(summary["exploration_novel_edges"], 0)
        self.assertEqual(summary["exploration_cycle_escapes"], 1)
        self.assertEqual(summary["exploration_cycle_exhausted"], 1)
        self.assertEqual(summary["exploration_max_stagnant_attempts"], 11)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertIn("不代表覆盖了整个应用", markdown)
        self.assertIn("重复旧路径不补充探索预算", markdown)

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="peregrine-exploration-report-test-")
        self.addCleanup(directory.cleanup)
        self.directory = pathlib.Path(directory.name)

    def report(self, summary, *, crashes=(), unmatched=(), timeouts=()):
        original = raw_json(summary)
        out = self.directory / "output"
        data = collect.write_report(
            out, "example.test", MOMENT, MOMENT, crashes, collect.group(crashes),
            unmatched, summary, timeouts,
            {"name": "Test phone", "model": "Test model", "system": "Test OS", "udid": "test-device"},
            {"name": "Test app", "bundle_id": "example.test", "version": "1.0", "build": "1"},
        )
        saved = json.loads((out / "crash-report.json").read_text(encoding="utf-8"))
        markdown = (out / "crash-report.md").read_text(encoding="utf-8")
        self.assertIs(data["runner"], summary)
        self.assertEqual(raw_json(summary), original)
        self.assertEqual(raw_json(saved), raw_json(data))
        self.assertEqual(raw_json(saved["runner"]), original)
        return saved, markdown

    def report_log(self, lines):
        log = self.directory / "runner.log"
        log.write_text("\n".join(lines) + "\n", encoding="utf-8")
        anomalies, summary = collect.read_runner_log(log)
        self.assertEqual(anomalies, [])
        return self.report(summary)

    def metric_rows(self, markdown):
        return [line for line in markdown.splitlines()
                if any(line.startswith("| %s |" % label) for _, label in METRICS)]

    def recovery_metric_rows(self, markdown):
        return [line for line in markdown.splitlines()
                if any(line.startswith("| %s |" % label) for _, label in RECOVERY_METRICS)]

    @classmethod
    def native_trail(cls):
        if not hasattr(cls, "_trail_binary"):
            directory = tempfile.TemporaryDirectory(prefix="peregrine-anomaly-trail-test-")
            cls.addClassCleanup(directory.cleanup)
            build = pathlib.Path(directory.name)
            source = build / "trail.m"
            # This is only an event consumer. Counts and summary text come from
            # production PGAnomalyTrail, never a replacement event generator.
            source.write_text('''
#import "PGAnomalyTrail.h"
#include <stdio.h>
int main(void) {
    @autoreleasepool {
        NSData *input = [[NSFileHandle fileHandleWithStandardInput] readDataToEndOfFile];
        id events = [NSJSONSerialization JSONObjectWithData:input options:0 error:NULL];
        if(![events isKindOfClass:NSArray.class]) return 2;
        PGAnomalyTrail *trail = [PGAnomalyTrail new];
        for(NSDictionary *event in events) [trail noteEvent:event];
        puts(trail.line.UTF8String);
        NSData *fields = [NSJSONSerialization dataWithJSONObject:trail.fields options:0 error:NULL];
        if(fields == nil) return 3;
        puts([[NSString alloc] initWithData:fields encoding:NSUTF8StringEncoding].UTF8String);
    }
    return 0;
}
''', encoding="utf-8")
            record = ROOT / "Peregrine/peregrine-runner/record"
            binary = build / "trail"
            compiled = subprocess.run([
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                "-fmodules-cache-path=" + str(build / "modules"),
                "-framework", "Foundation", "-I", str(record),
                str(source), str(record / "PGAnomalyTrail.m"), "-o", str(binary),
            ], capture_output=True, text=True, timeout=120)
            if compiled.returncode:
                raise AssertionError(compiled.stderr)
            cls._trail_binary = binary
        return cls._trail_binary

    def report_events(self, events):
        result = subprocess.run([str(self.native_trail())], input=json.dumps(events),
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(len(lines), 2, result.stdout)
        saved, markdown = self.report_log([lines[0]])
        self.assertEqual(saved["runner"], json.loads(lines[1])["anomalies"])
        return saved["runner"], markdown

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_ad_exit_requests_and_command_results_do_not_assert_recovery(self):
        summary, markdown = self.report_events([
            {"event_type": "task_start", "ad_exit_version": 1},
            {"event_type": "ad_exit", "phase": "close_requested", "retry": False},
            {"event_type": "ad_exit", "phase": "action_result", "succeeded": True},
            {"event_type": "ad_exit", "phase": "effect_wait"},
            {"event_type": "ad_exit", "phase": "loading_wait"},
            {"event_type": "ad_exit", "phase": "close_requested", "retry": True},
            {"event_type": "ad_exit", "phase": "action_result", "succeeded": False},
            {"event_type": "ad_exit", "phase": "back_requested"},
            {"event_type": "ad_exit", "phase": "restart_requested"},
        ])
        expected = {"ad_exit_close_requests": 2, "ad_exit_close_retries": 1,
                    "ad_exit_successful_commands": 1, "ad_exit_unsuccessful_commands": 1,
                    "ad_exit_effect_waits": 1, "ad_exit_loading_waits": 1,
                    "ad_exit_back_requests": 1, "ad_exit_restart_requests": 1}
        self.assertEqual({key: summary[key] for key in expected}, expected)
        self.assertEqual(summary["restart_attempts"], 0)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertIn("| 广告关闭请求 | 2 |", markdown)
        self.assertIn("命令返回成功，不代表广告已关闭或业务进展", markdown)
        self.assertIn("包含被取消或拒绝的命令", markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_ad_exit_known_zero_is_distinct_from_legacy_and_invalid_results(self):
        for events, known in (
            ([{"event_type": "task_start", "ad_exit_version": 1}], True),
            ([{"event_type": "task_start"}], False),
            ([{"event_type": "ad_exit", "phase": "action_result", "succeeded": value}
              for value in (None, "true", 1, [], {})], False),
        ):
            with self.subTest(events=events):
                summary, markdown = self.report_events(events)
                if known:
                    self.assertEqual(summary["ad_exit_close_requests"], 0)
                    self.assertEqual(summary["ad_exit_unsuccessful_commands"], 0)
                    self.assertIn("| 广告关闭请求 | 0 |", markdown)
                else:
                    self.assertFalse(any(key.startswith("ad_exit_") for key in summary))
                    self.assertNotIn("## 广告专用退出计量", markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_visual_ad_evidence_is_separate_from_execution_and_legacy_zeros(self):
        visual = ("ad_exit_visual_probes", "ad_exit_visual_close_requests")
        summary, markdown = self.report_events([
            {"event_type": "task_start", "ad_exit_version": 1, "ad_visual_close_version": 1},
            {"event_type": "ad_exit", "phase": "visual_probe", "found": False},
            {"event_type": "ad_exit", "phase": "visual_probe", "found": True},
            {"event_type": "ad_exit", "phase": "visual_close_requested"},
            {"event_type": "ad_exit", "phase": "close_requested", "retry": False},
        ])
        self.assertEqual([summary[key] for key in visual], [2, 1])
        self.assertEqual(summary["ad_exit_close_requests"], 1)
        self.assertEqual(summary["ad_exit_successful_commands"], 0)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertIn("| 广告视觉关闭请求 | 1 |", markdown)
        self.assertIn("关闭请求中的视觉证据子集", markdown)
        for events, known in (
            ([{"event_type": "task_start", "ad_visual_close_version": 1}], True),
            ([{"event_type": "task_start", "ad_exit_version": 1}], False),
            ([{"event_type": "ad_exit", "phase": "visual_unknown"}], False),
        ):
            with self.subTest(events=events):
                summary, markdown = self.report_events(events)
                if known:
                    self.assertEqual([summary[key] for key in visual], [0, 0])
                else:
                    self.assertFalse(any(key in summary for key in visual))

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_preparation_budget_reaches_report_without_becoming_execution_or_recovery(self):
        summary, markdown = self.report_events([
            {"event_type": "task_start", "preparation_budget_version": 1},
            {"event_type": "preparation_budget", "stage": "cancelled"},
            {"event_type": "preparation_budget", "stage": "cancelled"},
            {"event_type": "preparation_budget", "stage": "waiting"},
            {"event_type": "preparation_budget", "stage": "retry_allowed", "count": 3},
            {"event_type": "preparation_budget", "stage": "exhausted", "recovery": "BACK"},
            {"event_type": "preparation_budget", "stage": "execution"},
        ])
        expected = {"preparation_cancelled": 2, "preparation_waits": 1,
                    "preparation_budget_exits": 1, "preparation_retry_releases": 1,
                    "preparation_execution_resets": 1}
        self.assertEqual({key: summary[key] for key in expected}, expected)
        self.assertNotIn("exploration_no_progress", summary)
        self.assertNotIn("recovery_episodes_recovered", summary)
        self.assertEqual(summary["restart_attempts"], 0)
        self.assertIn("| 准备预算退出请求 | 1 |", markdown)
        self.assertIn("非已执行返回或恢复成功", markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_preparation_capability_distinguishes_known_zero_from_old_or_invalid_events(self):
        keys = ("preparation_cancelled", "preparation_waits", "preparation_budget_exits",
                "preparation_retry_releases", "preparation_execution_resets")
        for events, recorded in (
            ([{"event_type": "task_start", "preparation_budget_version": 1}], True),
            ([{"event_type": "task_start"}], False),
            ([{"event_type": "preparation_budget", "stage": value}
              for value in (None, True, 3, [], {}, "unknown")], False),
        ):
            with self.subTest(events=events):
                summary, markdown = self.report_events(events)
                if recorded:
                    self.assertEqual({key: summary[key] for key in keys}, dict.fromkeys(keys, 0))
                else:
                    self.assertFalse(any(key in summary for key in keys))
                    self.assertNotIn("| 准备预算退出请求 |", markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_preparation_return_and_confirmed_progress_are_separate(self):
        keys=("preparation_recovery_retained", "preparation_progress_resets")
        old, old_markdown=self.report_events([{"event_type":"task_start","preparation_budget_version":1}])
        self.assertFalse(any(key in old for key in keys))
        self.assertNotIn("| 返回后保留准备失败状态 |",old_markdown)
        summary, markdown=self.report_events([
            {"event_type":"task_start","preparation_recovery_version":1},
            {"event_type":"preparation_budget","stage":"recovery_retained"},
            {"event_type":"preparation_budget","stage":"recovery_retained"},
            {"event_type":"preparation_budget","stage":"progress"},
        ])
        self.assertEqual({key:summary[key] for key in keys},dict(zip(keys,(2,1))))
        self.assertIn("| 返回后保留准备失败状态 | 2 |",markdown)
        self.assertIn("| 确认进展后结束准备预算 | 1 |",markdown)
        self.assertEqual(summary["preparation_recovery_escalations"],0)
        self.assertNotIn("recovery_episodes_recovered",summary)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_candidate_preference_is_not_preparation_or_execution(self):
        keys=("candidate_preparation_prioritized", "candidate_preparation_fallbacks")
        for events, expected in (([{"event_type":"task_start"}], None),
            ([{"event_type":"candidate_preparation","stage":value} for value in (None,True,3,[],{},"unknown")],None),
            ([{"event_type":"task_start","candidate_preparation_version":1}],(0,0)),
            ([{"event_type":"candidate_preparation","stage":"prioritized"},
              {"event_type":"candidate_preparation","stage":"fallback"},
              {"event_type":"candidate_preparation","stage":"prioritized"}],(2,1))):
            summary, markdown=self.report_events(events)
            if expected is None:
                self.assertFalse(any(key in summary for key in keys))
                self.assertNotIn("| 准备约束参与候选优先选择 |",markdown)
            else:
                self.assertEqual({key:summary[key] for key in keys},dict(zip(keys,expected)))
            self.assertNotIn("target_readiness_ready",summary)
            self.assertNotIn("exploration_observed_progress",summary)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_common_planning_outcomes_keep_execution_content_and_navigation_separate(self):
        summary, markdown = self.report_events([
            {"event_type": "task_start", "exploration_planning_version": 1},
            {"event_type": "exploration_planning", "stage": "choice", "mode": "frontier"},
            {"event_type": "exploration_planning", "stage": "execution", "result": "not_injected"},
            {"event_type": "exploration_planning", "stage": "execution", "result": "awaiting_observation"},
            {"event_type": "exploration_planning", "stage": "outcome", "result": "content_changed"},
            {"event_type": "exploration_planning", "stage": "outcome", "result": "navigation"},
            {"event_type": "exploration_planning", "stage": "choice", "mode": "route"},
            {"event_type": "exploration_planning", "stage": "outcome", "result": "unknown", "route_failed": True},
        ])
        for key in ("planning_frontier_choices", "planning_not_injected", "planning_executed", "planning_content_changes",
                    "planning_navigation", "planning_route_choices", "planning_unknown", "planning_route_mismatches"):
            self.assertEqual(summary[key], 1, key)
        self.assertEqual(summary["planning_execution_failed"], 0)
        self.assertEqual(summary["planning_value_changes"], 0)
        self.assertNotIn("exploration_progress_observations", summary)
        self.assertIn("| 共同规划：确认结构转移 | 1 |", markdown)
        self.assertIn("| 共同规划：内容变化 | 1 |", markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_production_stages_reach_parser_and_report_independently(self):
        stages = {
            "no_progress_reclassified": "exploration_no_progress_reclassified",
            "protected_entered": "exploration_protected_entries",
            "protected_return": "exploration_protected_returns",
            "protected_transition": "exploration_protected_transitions",
            "protected_avoided": "exploration_protected_avoided",
            "interrupted": "exploration_outcome_interruptions",
        }
        for stage, metric in stages.items():
            with self.subTest(stage=stage):
                summary, markdown = self.report_events([
                    {"event_type": "exploration_outcome", "stage": stage, "count": 37},
                ])
                expected = {metric: 1}
                if stage == "protected_avoided":
                    expected["exploration_avoided_targets"] = 1
                self.assertEqual({key: summary[key] for key, _ in METRICS if key in summary}, expected)
                self.assertEqual(len(self.metric_rows(markdown)), len(expected))
                for key, label in METRICS:
                    if key in expected:
                        self.assertIn("| %s | 1 |" % label, markdown)
                self.assertEqual(summary["hang_detected"], 0)
                self.assertNotIn("hang_recovered", summary)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_production_overflow_and_live_events_count_each_stage_once(self):
        dropped = {
            "observed_progress": 2, "no_progress": 3, "interrupted": 5, "avoided": 7,
            "protected_entered": 11, "protected_return": 13,
            "protected_transition": 17, "protected_avoided": 19,
        }
        summary, markdown = self.report_events([
            {"event_type": "exploration_outcome", "stage": stage} for stage in dropped
        ] + [{"event_type": "exploration_outcome", "stage": "buffer_overflow", "dropped_counts": dropped}])
        expected = {
            "exploration_progress_observations": 3, "exploration_no_progress": 4,
            "exploration_outcome_interruptions": 6, "exploration_avoided_targets": 28,
            "exploration_protected_entries": 12, "exploration_protected_returns": 14,
            "exploration_protected_transitions": 18, "exploration_protected_avoided": 20,
        }
        self.assertEqual({key: summary[key] for key, _ in METRICS if key in summary}, expected)
        self.assertEqual(len(self.metric_rows(markdown)), len(expected))
        self.assertIn("| 过滤目标数量 | 28 |", markdown)
        self.assertIn("| 保护入口过滤目标数量 | 20 |", markdown)

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_production_partial_overflow_does_not_invent_missing_fields(self):
        for dropped, expected in (
            ({"observed_progress": 0, "no_progress": 0, "interrupted": 0, "avoided": 0}, {}),
            ({"avoided": 2, "interrupted": 3},
             {"exploration_avoided_targets": 2, "exploration_outcome_interruptions": 3}),
            ({"protected_avoided": 4},
             {"exploration_avoided_targets": 4, "exploration_protected_avoided": 4}),
            ({"protected_return": 5}, {"exploration_protected_returns": 5}),
        ):
            with self.subTest(dropped=dropped):
                summary, markdown = self.report_events([
                    {"event_type": "task_start", "exploration_outcome_version": 2},
                    {"event_type": "exploration_outcome", "stage": "buffer_overflow", "dropped_counts": dropped},
                ])
                self.assertEqual({key: summary[key] for key, _ in METRICS if key in summary}, expected)
                self.assertEqual(len(self.metric_rows(markdown)), len(expected))

    @unittest.skipUnless(NATIVE_TRAIL, "production aggregation requires macOS and Xcode")
    def test_production_invalid_overflow_and_stage_values_do_not_create_counts(self):
        events = []
        stages = ("protected_entered", "protected_return", "protected_transition", "protected_avoided", "interrupted")
        for value in (None, True, False, -1, 0, 1.5, "3", [], {}, {"count": 2}):
            events.append({"event_type": "exploration_outcome", "stage": "buffer_overflow",
                           "dropped_counts": {stage: value for stage in stages}})
        for value in (None, True, 3, [], {}, "protected_returns", "unknown"):
            events.append({"event_type": "exploration_outcome", "stage": value})
        for value in (None, True, 3, [], "protected_return"):
            events.append({"event_type": "exploration_outcome", "stage": "buffer_overflow", "dropped_counts": value})
        events.extend({"event_type": "target_readiness", "stage": stage} for stage in stages)
        events.append({"event_type": "exploration_outcome", "stage": "buffer_overflow",
                       "dropped_counts": {"protected_returns": 9, "unknown": 8}})
        summary, markdown = self.report_events(events)
        self.assertFalse(any(key in summary for key, _ in METRICS))
        self.assertEqual(self.metric_rows(markdown), [])

    def test_all_emitted_fields_reach_markdown_and_raw_runner_json(self):
        counts = {key: index + 1 for index, (key, _) in enumerate(METRICS)}
        summary = {
            "suspected_crash": 2, "suspected_crash_restart": 1,
            "action_timeout": 6, "hang_detected": 4, "hang_recovered": 2,
            "repeated_action": 8, **counts,
        }
        saved, markdown = self.report_log(["unrelated runner output", summary_line(summary)])
        self.assertEqual(saved["runner"], summary)
        self.assertEqual(markdown.count(HEADING), 1)
        self.assertEqual(len(self.metric_rows(markdown)), len(METRICS))
        for key, label in METRICS:
            self.assertIn("| %s | %d |" % (label, counts[key]), markdown)
        self.assertIn("| Runner 检测到进程退出 | 3 |", markdown)
        self.assertIn("| 动作超时 | 6 |", markdown)
        self.assertEqual(saved["crash_count"], 0)
        self.assertEqual(saved["jetsam_count"], 0)
        self.assertEqual(saved["groups"], [])
        self.assertEqual(saved["exits_without_report"], [])
        self.assertEqual(saved["timeouts"], [])

    def test_table_explains_each_distinct_measurement_scope(self):
        _, markdown = self.report({key: 1 for key, _ in METRICS})
        scopes = (
            "后续有效语义树发生变化的观察次数；不能证明点击因果或业务成功",
            "动作执行成功后，下一有效语义树不变的观察次数",
            "早期无变化观察在确认外部往返后重新归类的次数；仅校正对应执行的普通避让预算，保留原观察计数，不代表业务进展",
            "归因中断事件次数（含非普通动作、执行失败、专用 gate 打断、未知等）",
            "已执行成功的普通动作与随后识别的保护场景关联次数；非保护场景点击次数",
            "仅在后续 gate 放行后，可读普通观察确认回到原语义页且值状态相同的次数；不代表卡死或恢复成功",
            "后续 gate 放行后，保护场景之后出现不同可读普通观察的次数；不能证明点击因果或业务成功",
            "因保护往返退避被 selector 过滤的目标数量；每次普通观察每目标最多计一次，非实际点击次数；已计入过滤目标总数",
            "被 selector 过滤的目标总数（含保护入口过滤）；每次普通观察每目标最多计一次，非实际点击次数",
            "等待观察次数，非动作数",
            "目标连续两次局部稳定通过数，非执行成功数",
            "目标缺失、歧义、遮挡、身份变化、持续位移或超预算等取消的计划数",
            "专用场景、优先动作、来源丢失或运行结束等打断的未执行计划数",
        )
        rows = self.metric_rows(markdown)
        for (_, label), scope in zip(METRICS, scopes):
            self.assertIn("| %s | 1 | %s |" % (label, scope), rows)
        self.assertIn("缺失字段不补零", markdown)
        self.assertIn("不计为 App 缺陷或全局 hang_recovered", markdown)
        self.assertNotIn("成功率", markdown)

    def test_legacy_log_keeps_optional_table_and_fields_absent(self):
        summary = {"suspected_crash": 0, "action_timeout": 1, "hang_detected": 2}
        saved, markdown = self.report_log([
            "action_end result success",
            "screen change observed; avoided target; readiness ready",
            summary_line(summary),
        ])
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn(HEADING, markdown)
        self.assertEqual(self.metric_rows(markdown), [])
        for key, _ in METRICS:
            self.assertNotIn(key, saved["runner"])

    def test_missing_summary_does_not_infer_counts_from_observations(self):
        saved, markdown = self.report_log([
            "exploration_progress_observations 8 exploration_no_progress 9",
            "target_readiness_ready 12 target_readiness_waits 20",
            "exploration_protected_entries 4 exploration_protected_returns 3",
            'exploration_outcome {"stage":"protected_transition"}',
            'exploration_outcome {"stage":"protected_avoided"}',
            'action_end {"result":"success"}',
        ])
        self.assertEqual(saved["runner"], {})
        self.assertNotIn(HEADING, markdown)
        self.assertEqual(collect.exploration_feedback_rows({}), [])

    def test_version_two_task_start_without_outcomes_does_not_invent_zeros(self):
        for summary in ({}, {"action_timeout": 0, "hang_detected": 0}):
            with self.subTest(summary=summary):
                lines = ['task_start {"exploration_outcome_version":2}']
                if summary:
                    lines.append(summary_line(summary))
                saved, markdown = self.report_log(lines)
                self.assertEqual(saved["runner"], summary)
                self.assertNotIn(HEADING, markdown)
                self.assertEqual(self.metric_rows(markdown), [])

    def test_empty_or_missing_log_does_not_enable_table(self):
        for path in (None, self.directory / "missing.log"):
            with self.subTest(path=path):
                self.assertEqual(collect.read_runner_log(path), ([], {}))
        saved, markdown = self.report_log([])
        self.assertEqual(saved["runner"], {})
        self.assertNotIn(HEADING, markdown)

    def test_each_explicit_zero_is_displayed_without_filling_other_metrics(self):
        for key, label in METRICS:
            with self.subTest(metric=key):
                saved, markdown = self.report_log([summary_line({key: 0})])
                self.assertEqual(saved["runner"], {key: 0})
                self.assertIn(HEADING, markdown)
                self.assertEqual(len(self.metric_rows(markdown)), 1)
                self.assertIn("| %s | 0 |" % label, markdown)

    def test_each_protected_count_and_interruption_is_parsed_independently(self):
        for key, label in METRICS[2:7]:
            with self.subTest(metric=key):
                saved, markdown = self.report_log([summary_line({key: 9})])
                self.assertEqual(saved["runner"], {key: 9})
                self.assertEqual(len(self.metric_rows(markdown)), 1)
                self.assertIn("| %s | 9 |" % label, markdown)
                # Reports present recorded evidence; a protected subtotal alone
                # cannot manufacture a total or any sibling outcome.
                self.assertNotIn("exploration_avoided_targets", saved["runner"])
                self.assertNotIn("hang_recovered", saved["runner"])

    def test_malformed_protected_summary_does_not_replace_last_valid_summary(self):
        for value in ("-1", "1.5", "true", "null", "NaN", "inf", "1 trailing"):
            with self.subTest(value=value):
                saved, markdown = self.report_log([
                    summary_line({"exploration_protected_returns": 4}),
                    "anomaly summary exploration_protected_entries 9 exploration_protected_returns " + value,
                ])
                self.assertEqual(saved["runner"], {"exploration_protected_returns": 4})
                self.assertEqual(len(self.metric_rows(markdown)), 1)
                self.assertIn("| 保护场景往返观察 | 4 |", markdown)

    def test_partial_summary_keeps_counts_independent_and_does_not_infer_recovery(self):
        summary = {
            "exploration_progress_observations": 4,
            "exploration_no_progress": 3,
            "target_readiness_waits": 17,
            "target_readiness_ready": 2,
            "target_readiness_cancelled": 1,
        }
        saved, markdown = self.report(summary)
        self.assertEqual(saved["runner"], summary)
        self.assertEqual(len(self.metric_rows(markdown)), len(summary))
        for key, label in METRICS:
            if key in summary:
                self.assertIn("| %s | %d |" % (label, summary[key]), markdown)
            else:
                self.assertNotIn("| %s |" % label, markdown)
        self.assertNotIn("hang_recovered", saved["runner"])
        self.assertNotIn("hang_detected", saved["runner"])
        self.assertNotIn("成功率", markdown)

    def test_bad_values_are_unknown_for_every_metric_and_json_stays_raw(self):
        invalid_values = (
            None, True, False, -1, 0.0, 1.5, "0", "1", "", [], {}, {"count": 1},
            float("nan"), float("inf"), -float("inf"), "bad\n| injected | 999 |",
        )
        for key, label in METRICS:
            for value in invalid_values:
                with self.subTest(metric=key, value=value):
                    saved, markdown = self.report({key: value})
                    self.assertEqual(raw_json(saved["runner"]), raw_json({key: value}))
                    self.assertEqual(len(self.metric_rows(markdown)), 1)
                    self.assertIn("| %s | 未记录 |" % label, markdown)
                    self.assertNotIn("| %s | 0 |" % label, markdown)
                    self.assertNotIn("| %s | 1 |" % label, markdown)
                    self.assertNotIn("injected", markdown)

    def test_mixed_valid_invalid_and_unknown_fields_preserve_raw_evidence(self):
        summary = {
            "exploration_progress_observations": 0,
            "exploration_no_progress": -3,
            "exploration_outcome_interruptions": False,
            "exploration_avoided_targets": "12",
            "target_readiness_waits": 20,
            "target_readiness_ready": None,
            "unknown_nested": {"readiness": [True, -1, "8"]},
        }
        saved, markdown = self.report(summary)
        self.assertEqual(raw_json(saved["runner"]), raw_json(summary))
        self.assertEqual(len(self.metric_rows(markdown)), 6)
        self.assertIn("| 后续语义树变化观察 | 0 |", markdown)
        self.assertIn("| 目标就绪等待观察 | 20 |", markdown)
        for label in ("执行后无进展观察", "结果归因中断", "过滤目标数量", "目标局部稳定通过"):
            self.assertIn("| %s | 未记录 |" % label, markdown)
        self.assertNotIn("unknown_nested", markdown)

    def test_unknown_keys_do_not_enable_table_or_create_success_counts(self):
        summary = {
            "exploration_action_successes": 12, "exploration_unknown": 4,
            "exploration_protected_successes": 3, "exploration_protected_return": 2,
            "target_readiness_successes": 8, "hang_recovered": 2,
        }
        saved, markdown = self.report_log([summary_line(summary)])
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn(HEADING, markdown)
        self.assertEqual(self.metric_rows(markdown), [])

    def test_malformed_summary_containers_are_preserved_without_table(self):
        for summary in (None, [], ["target_readiness_ready"], "exploration_no_progress", 1, True):
            with self.subTest(summary=summary):
                _, markdown = self.report(summary)
                self.assertNotIn(HEADING, markdown)
                self.assertEqual(collect.exploration_feedback_rows(summary), [])
                self.assertNotIn(RECOVERY_HEADING, markdown)
                self.assertEqual(collect.recovery_verification_rows(summary), [])

    def test_latest_summary_does_not_merge_old_counts_or_replace_explicit_zero(self):
        saved, markdown = self.report_log([
            summary_line({"exploration_progress_observations": 8, "target_readiness_ready": 5,
                          "exploration_protected_entries": 6, "exploration_protected_returns": 4}),
            summary_line({"exploration_progress_observations": 0, "target_readiness_cancelled": 1,
                          "exploration_protected_returns": 0}),
        ])
        self.assertEqual(saved["runner"], {
            "exploration_progress_observations": 0, "target_readiness_cancelled": 1,
            "exploration_protected_returns": 0,
        })
        self.assertIn("| 后续语义树变化观察 | 0 |", markdown)
        self.assertIn("| 目标就绪取消计划 | 1 |", markdown)
        self.assertNotIn("| 目标局部稳定通过 |", markdown)
        self.assertIn("| 保护场景往返观察 | 0 |", markdown)
        self.assertNotIn("| 普通动作关联保护入口 |", markdown)

    def test_older_exploration_summary_does_not_invent_protected_zeros(self):
        summary = {"exploration_avoided_targets": 8, "exploration_outcome_interruptions": 3}
        saved, markdown = self.report_log([
            summary_line({key: 5 for key, _ in METRICS}), summary_line(summary),
        ])
        self.assertEqual(saved["runner"], summary)
        self.assertEqual(len(self.metric_rows(markdown)), 2)
        for key, label in METRICS:
            if key not in summary:
                self.assertNotIn(key, saved["runner"])
                self.assertNotIn("| %s |" % label, markdown)

    def test_later_legacy_summary_removes_earlier_optional_table(self):
        summary = {"action_timeout": 2, "hang_detected": 1}
        saved, markdown = self.report_log([
            summary_line({key: 7 for key, _ in METRICS}), summary_line(summary),
        ])
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn(HEADING, markdown)

    def test_recovery_all_integer_metrics_reach_parser_json_and_markdown(self):
        counts = dict(zip((key for key, _ in RECOVERY_METRICS), (17, 5, 4, 3, 2, 1, 12345, 29)))
        summary = {"recovery_outcome_version": 1, "action_timeout": 2, **counts}
        saved, markdown = self.report_log([
            '{"event_type":"task_start","recovery_outcome_version":1}',
            summary_line(summary),
        ])
        self.assertEqual(saved["runner"], summary)
        self.assertTrue(all(type(value) is int for value in saved["runner"].values()))
        self.assertEqual(markdown.count(RECOVERY_HEADING), 1)
        self.assertEqual(len(self.recovery_metric_rows(markdown)), len(RECOVERY_METRICS))
        for key, label in RECOVERY_METRICS:
            self.assertIn("| %s | %d |" % (label, counts[key]), markdown)
        self.assertIn("| 动作超时 | 2 |", markdown)
        self.assertNotIn("hang_recovered", saved["runner"])
        self.assertNotIn("hang_detected", saved["runner"])
        for key in ("crash_count", "jetsam_count"):
            self.assertEqual(saved[key], 0)
        for key in ("groups", "exits_without_report", "timeouts"):
            self.assertEqual(saved[key], [])

    def test_recovery_table_states_posterior_observation_and_non_defect_scope(self):
        _, markdown = self.report({key: 1 for key, _ in RECOVERY_METRICS})
        for explanation in (
            "recovery_outcome_version=1", "缺失字段不补零", "无效值显示为未记录",
            "recovered 仅表示后续连续有效观察显示离开原状态",
            "重启 commands_returned 不等于恢复成功",
            "旧 hang_detected.recovered 或 hang_recovered 不作为后验恢复成功依据",
            "不代表目标 App hang/crash", "不计为目标 App 缺陷",
            "单位为毫秒；非 App 卡死时长", "验证等待观察次数，非动作数或恢复成功数",
            "不能证明业务成功或动作因果",
        ):
            self.assertIn(explanation, markdown)
        self.assertNotIn("成功率", markdown)

    def test_recovery_legacy_version_only_and_events_do_not_invent_fields(self):
        events = [
            '{"event_type":"task_start","recovery_outcome_version":1}',
            '{"event_type":"recovery_outcome","phase":"recovered","recovered":true}',
            "recovery_episodes_recovered 99 recovery_duration_ms 1234",
        ]
        for summary in (
            {}, {"action_timeout": 0, "hang_detected": 3, "hang_recovered": 2},
            {"recovery_outcome_version": 1},
            {"recovery_successes": 9, "recovery_episodes": 8, "recovery_unknown": 7},
        ):
            with self.subTest(summary=summary):
                saved, markdown = self.report_log(events + ([summary_line(summary)] if summary else []))
                self.assertEqual(saved["runner"], summary)
                self.assertNotIn(RECOVERY_HEADING, markdown)
                self.assertEqual(self.recovery_metric_rows(markdown), [])
                for key, _ in RECOVERY_METRICS:
                    self.assertNotIn(key, saved["runner"])

    def test_recovery_legacy_hang_recovered_is_neither_success_nor_app_defect(self):
        legacy = {"kind": "hang_detected", "time": "2026-10-31T02:00:00Z", "recovered": True}
        summary = {"hang_detected": 3, "hang_recovered": 2}
        log = self.directory / "runner.log"
        log.write_text("peregrine anomaly " + json.dumps(legacy) + "\n" + summary_line(summary) + "\n",
                       encoding="utf-8")
        anomalies, parsed = collect.read_runner_log(log)
        self.assertEqual(parsed, summary)
        self.assertEqual(len(anomalies), 1)
        self.assertIs(anomalies[0]["recovered"], True)
        unmatched = collect.match_steps([], anomalies)
        self.assertEqual(unmatched, [])
        saved, markdown = self.report(parsed, unmatched=unmatched)
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn(RECOVERY_HEADING, markdown)
        self.assertNotIn("恢复成功", markdown)
        self.assertEqual(saved["crash_count"], 0)
        self.assertEqual(saved["jetsam_count"], 0)
        self.assertEqual(saved["groups"], [])
        self.assertEqual(saved["exits_without_report"], [])

    def test_recovery_restart_commands_returned_only_produce_restart_counts(self):
        summary = {"restart_attempts": 2, "restart_commands_returned": 2, "restart_execution_failures": 0}
        saved, markdown = self.report_log([
            '{"event_type":"app_restart","phase":"commands_returned","restart_id":"test-restart"}',
            summary_line(summary),
        ])
        self.assertEqual(saved["runner"], summary)
        self.assertIn("| 重启命令返回 | 2 |", markdown)
        self.assertNotIn(RECOVERY_HEADING, markdown)
        self.assertEqual(self.recovery_metric_rows(markdown), [])
        for key, _ in RECOVERY_METRICS:
            self.assertNotIn(key, saved["runner"])
        self.assertEqual(saved["crash_count"], 0)
        self.assertEqual(saved["jetsam_count"], 0)

    def test_recovery_explicit_zero_is_displayed_without_filling_sibling_metrics(self):
        for key, label in RECOVERY_METRICS:
            with self.subTest(metric=key):
                saved, markdown = self.report_log([summary_line({key: 0})])
                self.assertEqual(saved["runner"], {key: 0})
                self.assertIn(RECOVERY_HEADING, markdown)
                self.assertEqual(len(self.recovery_metric_rows(markdown)), 1)
                self.assertIn("| %s | 0 |" % label, markdown)

    def test_recovery_invalid_values_stay_raw_and_display_as_unknown(self):
        invalid_values = (None, True, False, -1, 0.0, 1.5, "0", [], {}, float("nan"),
                          float("inf"), "bad\n| injected | 999 |")
        for key, label in RECOVERY_METRICS:
            for value in invalid_values:
                with self.subTest(metric=key, value=value):
                    summary = {key: value, "restart_commands_returned": 3, "hang_recovered": 9}
                    saved, markdown = self.report(summary)
                    self.assertEqual(raw_json(saved["runner"]), raw_json(summary))
                    self.assertEqual(len(self.recovery_metric_rows(markdown)), 1)
                    self.assertIn("| %s | 未记录 |" % label, markdown)
                    self.assertNotIn("| %s | 0 |" % label, markdown)
                    self.assertNotIn("| %s | 1 |" % label, markdown)
                    self.assertNotIn("| 后验确认离开原状态 | 3 |", markdown)
                    self.assertNotIn("| 后验确认离开原状态 | 9 |", markdown)
                    self.assertNotIn("injected", markdown)

    def test_recovery_malformed_summary_does_not_replace_last_valid_evidence(self):
        previous = {"recovery_episodes_unknown": 3, "recovery_verification_waits": 7}
        for key, _ in RECOVERY_METRICS:
            for value in ("true", "false", "-1", "1.5", "null", "NaN", "1 trailing"):
                with self.subTest(metric=key, value=value):
                    malformed = "anomaly summary restart_commands_returned 9 %s %s" % (key, value)
                    for lines, expected in (([malformed], {}),
                                            ([summary_line(previous), malformed], previous)):
                        saved, markdown = self.report_log(lines)
                        self.assertEqual(saved["runner"], expected)
                        self.assertEqual(len(self.recovery_metric_rows(markdown)), len(expected))
                        self.assertNotIn("| 后验确认离开原状态 |", markdown)

    def test_recovery_partial_metrics_do_not_infer_success_from_other_outcomes(self):
        summary = {
            "recovery_episodes_started": 11, "recovery_episodes_not_recovered": 2,
            "recovery_episodes_failed": 3, "recovery_episodes_unknown": 1,
            "recovery_episodes_interrupted": 4, "recovery_duration_ms": 8000,
            "recovery_verification_waits": 17, "restart_commands_returned": 6, "hang_recovered": 8,
        }
        saved, markdown = self.report_log([summary_line(summary)])
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn("recovery_episodes_recovered", saved["runner"])
        self.assertNotIn("| 后验确认离开原状态 |", markdown)
        self.assertEqual(len(self.recovery_metric_rows(markdown)), 7)
        self.assertNotIn("成功率", markdown)

    def test_recovery_latest_summary_replaces_counts_and_legacy_removes_table(self):
        earlier = {"recovery_outcome_version": 1, **{key: 9 for key, _ in RECOVERY_METRICS}}
        for latest in ({"recovery_episodes_recovered": 0}, {"hang_detected": 2, "hang_recovered": 1}):
            with self.subTest(latest=latest):
                saved, markdown = self.report_log([summary_line(earlier), summary_line(latest)])
                self.assertEqual(saved["runner"], latest)
                if "recovery_episodes_recovered" in latest:
                    self.assertEqual(len(self.recovery_metric_rows(markdown)), 1)
                    self.assertIn("| 后验确认离开原状态 | 0 |", markdown)
                else:
                    self.assertNotIn(RECOVERY_HEADING, markdown)
                    self.assertEqual(self.recovery_metric_rows(markdown), [])

    def test_existing_defects_form_counts_and_report_content_stay_unchanged(self):
        crashes = []
        for kind, label in (("crash", "Example crash"), ("jetsam", "Example jetsam")):
            path = self.directory / (kind + ".ips")
            path.write_text("synthetic report fixture", encoding="utf-8")
            crashes.append({
                "kind": kind, "time": MOMENT, "file": path.name, "path": str(path),
                "type": label, "signature": label, "message": "test evidence", "frames": [], "steps": [],
            })
        unmatched = [{"kind": "suspected_crash_restart", "moment": MOMENT, "steps": []}]
        timeouts = [{"moment": MOMENT, "steps": [], "result": "execution_failed", "timeout_ms": 15000}]
        baseline = {
            "suspected_crash": 2, "suspected_crash_restart": 1, "action_timeout": 4,
            "hang_detected": 7, "hang_recovered": 2, "repeated_action": 3,
            "form_episodes": 8, "form_confirmed_exits": 1, "form_exhausted": 7,
        }
        before, before_md = self.report(baseline, crashes=crashes, unmatched=unmatched, timeouts=timeouts)
        summary = {**baseline, **{key: 101 + i for i, (key, _) in enumerate(METRICS)}}
        after, after_md = self.report(summary, crashes=crashes, unmatched=unmatched, timeouts=timeouts)
        self.assertEqual({key: value for key, value in before.items() if key != "runner"},
                         {key: value for key, value in after.items() if key != "runner"})
        self.assertEqual({key: after["runner"][key] for key in baseline}, baseline)
        section = "\n".join(collect.exploration_feedback_rows(summary)) + "\n"
        self.assertEqual(after_md.count(section), 1)
        self.assertEqual(after_md.replace(section, "", 1), before_md)
        self.assertEqual(collect.CRASH_KINDS, ("suspected_crash", "suspected_crash_restart"))
        self.assertEqual(after["crash_count"], 1)
        self.assertEqual(after["jetsam_count"], 1)
        for crash in crashes:
            copied = self.directory / "output" / "reports" / crash["file"]
            self.assertEqual(copied.read_bytes(), pathlib.Path(crash["path"]).read_bytes())
        recovery = {**summary, "recovery_outcome_version": 1,
                    **{key: 201 + i for i, (key, _) in enumerate(RECOVERY_METRICS)}}
        with_recovery, recovery_md = self.report(recovery, crashes=crashes, unmatched=unmatched, timeouts=timeouts)
        self.assertEqual({key: value for key, value in after.items() if key != "runner"},
                         {key: value for key, value in with_recovery.items() if key != "runner"})
        self.assertEqual({key: with_recovery["runner"][key] for key in summary}, summary)
        recovery_section = "\n".join(collect.recovery_verification_rows(recovery)) + "\n"
        self.assertEqual(recovery_md.count(recovery_section), 1)
        self.assertEqual(recovery_md.replace(recovery_section, "", 1), after_md)


if __name__ == "__main__":
    unittest.main(verbosity=2)
