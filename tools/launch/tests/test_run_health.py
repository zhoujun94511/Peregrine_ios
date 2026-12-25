from datetime import datetime, timezone
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from run_health import inflight_actions


class RunHealthTests(unittest.TestCase):
    def setUp(self):
        # Original DramaBox blockage chronology; no end exists at this poll.
        self.now = datetime(2026, 11, 5, 15, 29, 7, tzinfo=timezone.utc).timestamp()
        self.events = [dict(event_type='task_start', task_id='run'),
            dict(event_type='action_start', task_id='run', execution_id='A',
                 timestamp='2026-11-05T15:28:47Z', action={'type': 'CLICK'}),
            dict(event_type='action_phase', task_id='run', phase='inject_gesture')]

    def test_detects_blockage_before_action_end_without_claiming_app_hang(self):
        rows = inflight_actions(self.events, observed_at=self.now)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]['elapsed_seconds'], 20)
        self.assertTrue(rows[0]['over_budget'])
        self.assertEqual(rows[0]['phase'], 'inject_gesture')
        self.assertFalse(rows[0]['app_hang_confirmed'])

    def test_completed_and_task_end_do_not_stay_pending(self):
        for end in [dict(event_type='action_end', task_id='run', execution_id='A'),
                    dict(event_type='task_end', task_id='run')]:
            self.assertEqual(inflight_actions(self.events + [end], observed_at=self.now), [])

    def test_unrelated_end_cannot_clear_current_input_and_wrong_phase_cannot_bind(self):
        rows = inflight_actions(self.events + [
            dict(event_type='action_end', task_id='other', execution_id='A'),
            dict(event_type='action_phase', task_id='run', execution_id='B', phase='wrong')], observed_at=self.now)
        self.assertEqual(rows[0]['phase'], 'inject_gesture')

    def test_new_task_clears_old_pending_and_missing_start_is_not_attributed(self):
        self.assertEqual(inflight_actions(self.events + [dict(event_type='task_start', task_id='new')], observed_at=self.now), [])
        self.assertEqual(inflight_actions(self.events[1:], observed_at=self.now), [])

    def test_not_yet_expired_and_clock_errors(self):
        self.assertFalse(inflight_actions(self.events, observed_at=self.now - 15)[0]['over_budget'])
        self.assertEqual(inflight_actions(self.events, observed_at=self.now - 30), [])
        self.events[1]['timestamp'] = 'invalid'
        self.assertEqual(inflight_actions(self.events, observed_at=self.now), [])
        with self.assertRaises(ValueError):
            inflight_actions([], budget_seconds=float('nan'))

    def test_diagnose_run_log_detects_automation_gate_and_inflight_actions(self):
        import json
        import tempfile
        from core import diagnose_run_log

        with tempfile.TemporaryDirectory() as tmp:
            log_path = Path(tmp) / 'run.log'
            events_path = Path(tmp) / 'peregrine-events.jsonl'
            log_path.write_text('xcodebuild: Timed out while enabling automation mode.\n', encoding='utf-8')
            events_path.write_text('\n'.join(json.dumps(e) for e in self.events) + '\n', encoding='utf-8')
            diag = diagnose_run_log(str(log_path), events_path=str(events_path), test_exit_code=65, observed_at=self.now)
            self.assertEqual(diag['blocker'], 'system_automation_gate')
            self.assertEqual(diag['over_budget_actions'], 1)
            self.assertEqual(len(diag['inflight_actions']), 1)

    def test_collect_reports_parses_hang_and_cpu_resource_ips(self):
        import importlib.util
        import json
        import tempfile

        collect_path = Path(__file__).resolve().parents[2] / 'crash' / 'collect.py'
        spec = importlib.util.spec_from_file_location('peregrine_crash_collect', collect_path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        since = datetime(2026, 11, 5, 15, 0, 0, tzinfo=timezone.utc)
        until = datetime(2026, 11, 5, 16, 0, 0, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            hang_file = Path(tmp) / 'DemoApp-2026-11-05-152847.ips'
            header = {'bug_type': '225', 'timestamp': '2026-11-05 15:28:47.00 +0000',
                      'app_name': 'DemoApp', 'bundleID': 'com.example.demo'}
            hang_file.write_text(json.dumps(header) + '\nCommand: DemoApp\nDuration: 8.50s\nEvent: hang\n', encoding='utf-8')
            cpu_file = Path(tmp) / 'DemoApp-cpu-2026-11-05-153000.ips'
            cpu_header = {'bug_type': '202', 'timestamp': '2026-11-05 15:30:00.00 +0000',
                          'app_name': 'DemoApp', 'bundleID': 'com.example.demo'}
            cpu_file.write_text(json.dumps(cpu_header) + '\n' + json.dumps({'procName': 'DemoApp', 'cpuUsed': '92%', 'duration': 45}), encoding='utf-8')
            reports = mod.collect_reports(tmp, 'com.example.demo', 'DemoApp', since, until)
            self.assertEqual(len(reports), 2)
            self.assertEqual([r['kind'] for r in reports], ['hang', 'hang'])
            self.assertIn('225', reports[0]['type'])
            self.assertIn('Duration: 8.50s', reports[0]['message'])
            self.assertIn('CPU', reports[1]['type'])
            self.assertIn('92%', reports[1]['message'])

    def test_host_watchdog_wall_clock_pulse_stall_and_silence(self):
        from core import HostWatchdog, WATCHDOG_TIMEOUT_EXIT, diagnose_run_log
        import tempfile

        wd = HostWatchdog(duration_minutes=1, grace_seconds=30.0, stall_seconds=180.0, pulse_stall_grace=20.0, started_at=100.0)
        self.assertEqual(wd.check(150.0), '')
        wd.note_output('run pulse stalled 90s\n', now=155.0)
        self.assertEqual(wd.check(170.0), '')
        # Normal output clears pulse stall
        wd.note_output('ui source snapshot nodes 12\n', now=172.0)
        self.assertEqual(wd.check(185.0), '')
        # Wall-clock deadline: 100 + 60 + 30 = 190
        self.assertEqual(wd.check(190.0), 'wall_clock_deadline')

        wd_pulse = HostWatchdog(duration_minutes=10, grace_seconds=300.0, stall_seconds=180.0, pulse_stall_grace=25.0, started_at=0.0)
        wd_pulse.note_output('run pulse stalled 90s\n', now=10.0)
        self.assertEqual(wd_pulse.check(35.0), 'pulse_stalled')

        wd_silent = HostWatchdog(duration_minutes=10, grace_seconds=300.0, stall_seconds=40.0, started_at=0.0)
        self.assertEqual(wd_silent.check(39.0), '')
        self.assertEqual(wd_silent.check(40.0), 'output_silence')

        wd_disabled = HostWatchdog.from_environment(
            {'PEREGRINE_HOST_WATCHDOG_GRACE_SECONDS': '0', 'PEREGRINE_HOST_STALL_SECONDS': '0'},
            duration_minutes=1,
            started_at=0.0,
        )
        self.assertEqual(wd_disabled.check(10000.0), '')

        with tempfile.TemporaryDirectory() as tmp:
            log_path = Path(tmp) / 'watchdog.log'
            log_path.write_text('ui source snapshot\nhost watchdog timeout: pulse_stalled\n', encoding='utf-8')
            diag = diagnose_run_log(str(log_path), test_exit_code=WATCHDOG_TIMEOUT_EXIT)
            self.assertEqual(diag['blocker'], 'host_watchdog_timeout')
            self.assertEqual(diag['blocker_reason'], 'pulse_stalled')

    def test_runtest_forwards_scene_env_vars_and_cli_stream_enforces_watchdog(self):
        import os
        import tempfile
        from unittest import mock
        import cli
        from core import HostWatchdog, WATCHDOG_TIMEOUT_EXIT
        import runtest

        with mock.patch.dict(os.environ, {
            'PEREGRINE_BUNDLEID': 'com.example.demo',
            'SCENE_CALLBACK': 'https://cb.example/hook',
            'SCENE_CONFIG_URL': 'https://cfg.example/scenes.json',
            'ACTION_TIMEOUT_MS': '9000',
        }, clear=False):
            cmd = runtest.runtest_command('/usr/bin/ios', 'UDID1', 'explore', '/tmp/run.log')
            self.assertIn('--env=SCENE_CALLBACK=https://cb.example/hook', cmd)
            self.assertIn('--env=SCENE_CONFIG_URL=https://cfg.example/scenes.json', cmd)
            self.assertIn('--env=ACTION_TIMEOUT_MS=9000', cmd)

        if os.name != 'nt':
            with tempfile.TemporaryDirectory() as tmp:
                log_path = Path(tmp) / 'hung.log'
                wd = HostWatchdog(duration_minutes=0, grace_seconds=0.0, stall_seconds=0.2)
                code = cli.stream([sys.executable, '-c', 'import time; time.sleep(10)'], os.environ.copy(), str(log_path), '', wd)
                self.assertEqual(code, WATCHDOG_TIMEOUT_EXIT)
                self.assertIn('host watchdog timeout: output_silence', log_path.read_text(encoding='utf-8'))
