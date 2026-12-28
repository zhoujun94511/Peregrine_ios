"""Verify form recovery reporting through the real report writer, without a device."""
import importlib.util
import json
import pathlib
import tempfile
import unittest
from datetime import datetime, timezone


ROOT = pathlib.Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("form_crash_collect", ROOT / "tools/crash/collect.py")
collect = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(collect)

MOMENT = datetime(2026, 10, 31, 2, tzinfo=timezone.utc)
METRICS = (
    ("form_episodes", "表单恢复轮次"),
    ("form_fill_attempts", "填写尝试"),
    ("form_close_attempts", "关闭尝试"),
    ("form_back_attempts", "返回尝试"),
    ("form_dismiss_attempts", "收起尝试"),
    ("form_restart_attempts", "重启尝试"),
    ("form_action_failures", "动作执行失败"),
    ("form_confirmed_exits", "确认退出（恢复成功）"),
    ("form_unconfirmed_exits", "未确认退出（不计恢复成功）"),
    ("form_exhausted", "恢复耗尽（未解决）"),
)


def summary_line(counts):
    pairs = " ".join("%s %d" % pair for pair in counts.items())
    return "2026-10-31 02:00:00 Runner[1:2] anomaly summary " + pairs


class FormReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="peregrine-form-report-test-")
        self.addCleanup(directory.cleanup)
        self.directory = pathlib.Path(directory.name)

    def report(self, summary):
        original = json.dumps(summary, sort_keys=True)
        out = self.directory / "output"
        data = collect.write_report(
            out, "example.test", MOMENT, MOMENT, [], [], [], summary, [],
            {"name": "Test phone", "model": "Test model", "system": "Test OS", "udid": "test-device"},
            {"name": "Test app", "bundle_id": "example.test", "version": "1.0", "build": "1"},
        )
        saved = json.loads((out / "crash-report.json").read_text(encoding="utf-8"))
        markdown = (out / "crash-report.md").read_text(encoding="utf-8")
        # Preserve raw evidence in both the returned data and the saved JSON,
        # including malformed values; validation is only for Markdown display.
        self.assertEqual(json.dumps(summary, sort_keys=True), original)
        self.assertEqual(json.dumps(saved, sort_keys=True), json.dumps(data, sort_keys=True))
        self.assertEqual(json.dumps(saved["runner"], sort_keys=True), original)
        return saved, markdown

    def report_log(self, lines):
        log = self.directory / "runner.log"
        log.write_text("\n".join(lines) + "\n", encoding="utf-8")
        anomalies, summary = collect.read_runner_log(log)
        self.assertEqual(anomalies, [])
        return self.report(summary)

    def test_new_log_renders_all_counters_without_changing_crash_totals(self):
        counts = dict(zip((key for key, _ in METRICS), (9, 8, 7, 6, 5, 4, 3, 2, 1, 4)))
        summary = {
            "suspected_crash": 2, "suspected_crash_restart": 1,
            "action_timeout": 6, "hang_detected": 7, "repeated_action": 8,
            **counts,
        }
        saved, markdown = self.report_log(["unrelated output", summary_line(summary)])
        self.assertEqual(saved["runner"], summary)
        self.assertEqual(markdown.count("## 表单恢复计量"), 1)
        for key, label in METRICS:
            self.assertIn("| %s | %d |" % (label, counts[key]), markdown)
        self.assertIn("动作执行成功不等于恢复成功", markdown)
        self.assertIn("退出由后续页面观察确认", markdown)
        self.assertIn("耗尽属于未解决", markdown)
        self.assertIn("| Runner 检测到进程退出 | 3 |", markdown)
        self.assertIn("| 动作超时 | 6 |", markdown)
        self.assertEqual(saved["crash_count"], 0)
        self.assertEqual(saved["jetsam_count"], 0)
        self.assertEqual(saved["groups"], [])
        self.assertEqual(saved["exits_without_report"], [])
        self.assertEqual(saved["timeouts"], [])

    def test_old_logs_do_not_invent_form_counts_from_legacy_actions(self):
        summary = {"suspected_crash": 0, "action_timeout": 1, "hang_detected": 2}
        saved, markdown = self.report_log([
            "overlay form step 1 type",
            "overlay form step 2 back",
            'action_end {"result":"success"}',
            summary_line(summary),
        ])
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn("表单恢复计量", markdown)
        for _, label in METRICS:
            self.assertNotIn("| %s |" % label, markdown)

    def test_missing_summary_does_not_infer_success_from_raw_events(self):
        saved, markdown = self.report_log([
            '{"event_type":"form_recovery","phase":"action_result","result":"success"}',
            '{"event_type":"form_recovery","phase":"exited","recovered":true}',
        ])
        self.assertEqual(saved["runner"], {})
        self.assertNotIn("表单恢复计量", markdown)
        self.assertNotIn("恢复成功", markdown)

    def test_each_explicit_zero_is_displayed_and_absent_metrics_stay_absent(self):
        for key, label in METRICS:
            with self.subTest(metric=key):
                saved, markdown = self.report_log([summary_line({key: 0})])
                self.assertEqual(saved["runner"], {key: 0})
                self.assertIn("## 表单恢复计量", markdown)
                self.assertIn("| %s | 0 |" % label, markdown)
                for other_key, other_label in METRICS:
                    if other_key != key:
                        self.assertNotIn("| %s |" % other_label, markdown)

    def test_confirmed_success_unconfirmed_exit_and_exhaustion_stay_separate(self):
        _, markdown = self.report_log([summary_line({
            "form_episodes": 6, "form_close_attempts": 9, "form_action_failures": 0,
            "form_confirmed_exits": 2, "form_unconfirmed_exits": 1, "form_exhausted": 3,
        })])
        self.assertIn("| 确认退出（恢复成功） | 2 |", markdown)
        self.assertIn("| 未确认退出（不计恢复成功） | 1 |", markdown)
        self.assertIn("| 恢复耗尽（未解决） | 3 |", markdown)
        self.assertNotIn("| 确认退出（恢复成功） | 6 |", markdown)
        self.assertNotIn("| 确认退出（恢复成功） | 9 |", markdown)
        self.assertNotIn("成功率", markdown)

    def test_attempts_and_exhaustion_do_not_create_a_confirmed_exit(self):
        _, markdown = self.report_log([summary_line({
            "form_episodes": 1, "form_fill_attempts": 1, "form_action_failures": 0,
            "form_unconfirmed_exits": 0, "form_exhausted": 1,
        })])
        self.assertIn("| 动作执行失败 | 0 |", markdown)
        self.assertIn("| 恢复耗尽（未解决） | 1 |", markdown)
        self.assertNotIn("| 确认退出（恢复成功） |", markdown)

    def test_malformed_counts_are_unknown_without_coercion_or_losing_raw_evidence(self):
        invalid_values = (
            None, True, False, -1, 0.0, 1.5, "0", "1", "", [], {}, {"count": 1},
            float("nan"), float("inf"), -float("inf"), "bad\n| injected | 999 |",
        )
        for value in invalid_values:
            with self.subTest(value=value):
                _, markdown = self.report({
                    "form_confirmed_exits": value, "form_exhausted": 2, "form_action_failures": 0,
                })
                self.assertIn("| 确认退出（恢复成功） | 未记录 |", markdown)
                self.assertNotIn("| 确认退出（恢复成功） | 0 |", markdown)
                self.assertNotIn("| 确认退出（恢复成功） | 1 |", markdown)
                self.assertIn("| 恢复耗尽（未解决） | 2 |", markdown)
                self.assertIn("| 动作执行失败 | 0 |", markdown)
                self.assertNotIn("| 表单恢复轮次 |", markdown)
                self.assertNotIn("injected", markdown)

    def test_unknown_form_keys_do_not_enable_the_table(self):
        summary = {"form_unknown_attempts": 4, "form_action_successes": 12, "hang_detected": 2}
        saved, markdown = self.report_log([summary_line(summary)])
        self.assertEqual(saved["runner"], summary)
        self.assertNotIn("表单恢复计量", markdown)
        self.assertNotIn("恢复成功", markdown)

    def test_malformed_summary_containers_do_not_enable_the_table(self):
        for summary in (None, [], ["form_confirmed_exits"], "form_confirmed_exits", 1, True):
            with self.subTest(summary=summary):
                _, markdown = self.report(summary)
                self.assertNotIn("表单恢复计量", markdown)

    def test_latest_summary_zero_is_not_replaced_by_an_earlier_success(self):
        saved, markdown = self.report_log([
            summary_line({"form_confirmed_exits": 8, "form_exhausted": 0}),
            summary_line({"form_confirmed_exits": 0, "form_exhausted": 1}),
        ])
        self.assertEqual(saved["runner"], {"form_confirmed_exits": 0, "form_exhausted": 1})
        self.assertIn("| 确认退出（恢复成功） | 0 |", markdown)
        self.assertIn("| 恢复耗尽（未解决） | 1 |", markdown)
        self.assertNotIn("| 确认退出（恢复成功） | 8 |", markdown)


if __name__ == "__main__":
    unittest.main(verbosity=2)
