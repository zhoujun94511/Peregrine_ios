"""Scoped XCTest compatibility adapter; no phone or external framework required."""
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]


@unittest.skipUnless(platform.system() == 'Darwin', 'requires Foundation and clang')
class IdleBudgetTests(unittest.TestCase):
    def test_scoped_runtime_budget_and_unsupported_versions(self):
        source = ROOT / 'Peregrine/peregrine-runner/run'
        with tempfile.TemporaryDirectory(prefix='peregrine-idle-budget-') as folder:
            executable = str(Path(folder) / 'checks')
            built = subprocess.run([
                'xcrun', '--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
                '-Wall', '-Wextra', '-Werror', '-framework', 'Foundation',
                '-I', str(source), str(source / 'PGXCTestIdleBudget.m'),
                str(Path(__file__).parent / 'native/idle_budget_scenarios.m'), '-o', executable,
            ], capture_output=True, text=True, timeout=60)
            self.assertEqual(built.returncode, 0, built.stderr)
            result = subprocess.run([executable], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == '__main__':
    unittest.main()
