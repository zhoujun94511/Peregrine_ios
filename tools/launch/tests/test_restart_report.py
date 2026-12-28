"""The report must distinguish lifecycle return from successful recovery."""
import importlib.util
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('restart_collect', ROOT / 'tools/crash/collect.py')
collect = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(collect)


class RestartReportTests(unittest.TestCase):
    def test_old_logs_do_not_invent_restart_zeroes(self):
        for value in (None, {}, {'action_timeout': 0}):
            self.assertEqual(collect.restart_rows(value), [])

    def test_counts_and_sources_remain_separate_from_recovery(self):
        summary = {'restart_attempts': 3, 'restart_commands_returned': 2,
                   'restart_execution_failures': 1, 'restart_source_form_exit': 1,
                   'restart_source_covering_screen': 2}
        rows = '\n'.join(collect.restart_rows(summary))
        self.assertIn('| 实际重启尝试 | 3 |', rows)
        self.assertIn('| 重启执行异常 | 1 |', rows)
        self.assertIn('| 来源：covering_screen | 2 |', rows)
        self.assertIn('不代表前台、业务恢复或缺陷', rows)
        self.assertNotIn('hang_recovered', rows)

    def test_bad_counts_are_unknown(self):
        for value in (True, -1, '2', 1.5, None):
            self.assertIn('| 实际重启尝试 | 未记录 |', '\n'.join(collect.restart_rows({'restart_attempts': value})))

    def test_actual_summary_log_reaches_production_parser(self):
        with tempfile.TemporaryDirectory() as directory:
            log = pathlib.Path(directory) / 'runner.log'
            log.write_text('anomaly summary restart_attempts 2 restart_commands_returned 1 restart_execution_failures 1\n')
            _, summary = collect.read_runner_log(log)
            self.assertEqual(summary['restart_attempts'], 2)
            self.assertIn('| 重启命令返回 | 1 |', '\n'.join(collect.restart_rows(summary)))
