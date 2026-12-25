"""Delivery stall regression: real Feedback/Choice/Readiness/Player/Probe.

Compile exclusively from a recorded complete input copy. Concurrent workspace
changes are recorded separately, never confused with a behavior failure.
Run directly or with unittest discovery. No ignored baseline is required.
PEREGRINE_NATIVE_PRODUCTION_ROOT selects a complete tree's Peregrine directory;
its native helpers and fixtures are selected together. Optional
PEREGRINE_DELIVERY_STALL_BASELINE validates that tree against a frozen manifest.
PEREGRINE_DELIVERY_STALL_REPORT_DIR preserves copied inputs, hashes and results.
"""
import hashlib
import importlib.util
import json
import os
import pathlib
import platform
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
PRODUCTION = pathlib.Path(os.environ.get('PEREGRINE_NATIVE_PRODUCTION_ROOT', ROOT / 'Peregrine')).resolve()
COMPANIONS = (
    'target_readiness_scenarios.m', 'action_outcome_scenarios.m', 'visual_control_scenarios.m',
    'alert_choice_scenarios.m', 'recovery_probe_scenarios.m', 'device_boundary.m',
    'external_outcome_scenarios.m', 'execution_receipt_scenarios.m', 'external_feedback_scenarios.m',
    'injection_boundary_scenarios.m', 'clipped_geometry_scenarios.m', 'hit_test_evidence_scenarios.m',
    'source_diagnostics_scenarios.m', 'visibility_evidence_scenarios.m', 'source_integrity_scenarios.m',
    'anonymous_recovery_scenarios.m', 'verification_feedback_scenarios.m', 'input_readiness_scenarios.m',
)


def hashes(paths):
    return {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in paths.items()}


@unittest.skipUnless(platform.system() == 'Darwin', 'requires macOS Foundation and clang')
class DeliveryStallTests(unittest.TestCase):
    def test_production_delivery_stall_chain(self):
        selected = PRODUCTION.parent
        report_root = os.environ.get('PEREGRINE_WHITEBOX_REPORT_DIR')
        report = pathlib.Path(os.environ.get('PEREGRINE_DELIVERY_STALL_REPORT_DIR') or
                              (str(pathlib.Path(report_root) / 'delivery-stall') if report_root else
                               tempfile.mkdtemp(prefix='delivery-stall-report-')))
        report.mkdir(parents=True, exist_ok=True)
        self.assertFalse((report / 'manifest.json').exists(), 'choose a new report directory to preserve earlier evidence')
        # Regular tests work from a clean checkout, without local audit files.
        # An explicit baseline can additionally validate an isolated old tree.
        baseline = os.environ.get('PEREGRINE_DELIVERY_STALL_BASELINE')
        frozen_manifest = json.loads(pathlib.Path(baseline).read_text()) if baseline else {}
        baseline_hashes = hashes({name: selected / name for name in frozen_manifest})
        paths = {name: selected / name for name in frozen_manifest}
        for pattern in ('Peregrine/peregrine-*/**/*.h', 'Peregrine/peregrine-*/**/*.m',
                        'tools/launch/tests/test_*.py', 'tools/launch/tests/native/**/*.h',
                        'tools/launch/tests/native/**/*.m', 'tools/launch/tests/stub_native/**/*',
                        'tools/launch/tests/fixtures/**/*'):
            for path in selected.glob(pattern):
                if path.is_file():
                    paths[str(path.relative_to(selected))] = path
        paths['tools/launch/tests/native/delivery_stall_scenarios.h'] = pathlib.Path(__file__).parent / 'native/delivery_stall_scenarios.h'
        paths['tools/launch/tests/native/frontier_escape_scenarios.h'] = pathlib.Path(__file__).parent / 'native/frontier_escape_scenarios.h'
        paths['tools/launch/tests/test_delivery_stall.py'] = pathlib.Path(__file__).resolve()
        for name in ('tools/launch/tests/native/dynamic_preparation_scenarios.h',
                     'tools/launch/tests/fixtures/dynamic-preparation-20261103.json'):
            paths[name] = ROOT / name
        manifest = {'production_root': str(PRODUCTION), 'complete_frozen_inputs': len(frozen_manifest),
                    'device_started': False, 'network_used': False, 'registration_modified': True,
                    'compile_from_input_copy': True,
                    'native_helpers_root': str(selected / 'tools/launch/tests/native'),
                    'native_helpers_selection': 'same complete tree as production; original delivery/frontier controls retained; current driver plus dynamic preparation cases/fixture overlaid'}
        manifest['additional_inputs'] = sorted(set(paths) - set(frozen_manifest))
        initial = hashes(paths)
        copied = {}
        try:
            # Keep every production/native/test input from the same selected
            # tree, including on red. Only this new test/header are overlaid.
            for name, path in paths.items():
                data = path.read_bytes()
                target = report / 'inputs' / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(data)
                copied[name] = hashlib.sha256(data).hexdigest()
            after_copy = hashes(paths)
            manifest['changed_while_copying'] = [name for name in paths
                if initial[name] != copied[name] or copied[name] != after_copy[name]]
            (report / 'inputs-sha256.json').write_text(json.dumps(copied, indent=2))
            manifest['frozen_manifest_differences'] = [name for name in frozen_manifest
                if baseline_hashes[name] != frozen_manifest[name]]
            if manifest['changed_while_copying']:
                manifest['result_classification'] = 'input_copy_race'
            self.assertEqual(manifest['changed_while_copying'], [], 'input copy raced with editing; rerun to collect a coherent snapshot')
            self.assertEqual(manifest['frozen_manifest_differences'], [], 'selected baseline inputs do not match the supplied frozen manifest')
            inputs = report / 'inputs'
            production = inputs / 'Peregrine'
            native = inputs / 'tools/launch/tests/native'
            spec = importlib.util.spec_from_file_location('delivery_selected_sources', inputs / 'tools/launch/tests/test_native_exploration.py')
            source_module = importlib.util.module_from_spec(spec)
            previous = os.environ.get('PEREGRINE_NATIVE_PRODUCTION_ROOT')
            os.environ['PEREGRINE_NATIVE_PRODUCTION_ROOT'] = str(production)
            try:
                spec.loader.exec_module(source_module)
            finally:
                if previous is None:
                    os.environ.pop('PEREGRINE_NATIVE_PRODUCTION_ROOT', None)
                else:
                    os.environ['PEREGRINE_NATIVE_PRODUCTION_ROOT'] = previous
            with tempfile.TemporaryDirectory(prefix='peregrine-delivery-stall-') as directory:
                build = pathlib.Path(directory)
                prefix = ('#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n'
                          '@class UIImage;\n@interface NSValue (PGHostCGPoint)\n'
                          '+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n- (CGPoint)CGPointValue;\n@end\n')
                driver = ('#include "preparation_feedback_scenarios.m"\n'
                          '#include "delivery_stall_scenarios.h"\n'
                          '#include "frontier_escape_scenarios.h"\n'
                          '#include "dynamic_preparation_scenarios.h"\n'
                          'int main(void) { @autoreleasepool {\n'
                          'NSMutableArray *rows=[NSMutableArray arrayWithArray:PGDeliveryStallScenarios()];\n'
                          '#ifndef PG_PREPARATION_INCLUDES_FRONTIER_SCENARIOS\n'
                          '[rows addObjectsFromArray:PGFrontierEscapeScenarios()];\n'
                          '[rows addObjectsFromArray:PGFrontierCycleContinuationScenarios()];\n'
                          '[rows addObjectsFromArray:PGFrontierSamePagePriorityScenarios()];\n'
                          '#endif\n'
                          '[rows addObjectsFromArray:PGPreparationFeedbackScenarios()];\n'
                          '[rows addObjectsFromArray:PGDynamicPreparationScenarios()];\n'
                          'puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:rows options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);\n'
                          'for(NSDictionary *r in rows) if(![r[@"passed"] boolValue]) return 1;\n'
                          '} return 0; }\n')
                runner = (production / 'peregrine-runner/run/PGTestRun.m').read_text()
                start = runner.index('if(modelClick && (result == PGOperateResultTargetNotFound')
                end = runner.index('if(modelClick) [feedback noteExecution:', start)
                failure = runner[start:end]
                start = runner.find('if(modelClick && model.explorationExhausted)')
                exhaustion = runner[start:runner.index('if(modelClick) operate = [feedback guardVisualOperate:', start)] if start >= 0 else ''
                generated = {'prefix.h': prefix, 'driver.m': driver,
                             'transport.m': '#define main PGUnusedExplorationMain\n#include "exploration_scenarios.m"\n',
                             'runner_model_failure.inc': failure, 'runner_exploration_exhaustion.inc': exhaustion}
                for name, content in generated.items():
                    (build / name).write_text(content)
                    (report / name).write_text(content)
                (report / 'generated-inputs-sha256.json').write_text(json.dumps({
                    name: hashlib.sha256(content.encode()).hexdigest() for name, content in generated.items()}, indent=2))
                command = ['xcrun', '--sdk', 'macosx', 'clang', '-fobjc-arc', '-fmodules',
                           f'-fmodules-cache-path={build / "modules"}', '-include', str(build / 'prefix.h'),
                           '-I', str(native), '-I', str(build), '-framework', 'Foundation', '-framework', 'CoreGraphics']
                for include in sorted({p.parent for p in production.glob('peregrine-*/*/*.h')}):
                    command.extend(['-I', str(include)])
                command.extend(['-I', str(production / 'peregrine-behavior')])
                command.extend(str(production / name) for name in source_module.SOURCES)
                command.extend(str(native / name) for name in COMPANIONS)
                command.extend([str(build / 'transport.m'), str(build / 'driver.m'), '-o', str(build / 'scenarios')])
                (report / 'compile-command.json').write_text(json.dumps(command, indent=2))
                compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
                manifest['compile_exit_code'] = compiled.returncode
                manifest['result_classification'] = 'compiled' if compiled.returncode == 0 else 'compile_failure'
                (report / 'compile.stdout.log').write_text(compiled.stdout)
                (report / 'compile.stderr.log').write_text(compiled.stderr)
                self.assertEqual(compiled.returncode, 0, compiled.stderr[-12000:])
                fixture_names = {
                    'EXTERNAL': 'external-run-20261101-063707.json',
                    'CANDIDATE_PREFERENCE': 'candidate-preference-20261102.json',
                    'COMMON_CORE': 'common-core-dynamic-20261102.json',
                    'FORM_ROLE': 'form-role-20261102.json',
                    'PLANNING_RECEIPT': 'planning-receipt-20261102.json',
                    'RECEIPT_ATTRIBUTION': 'receipt-attribution-20261104.json',
                    'PREPARATION_SCOPE': 'preparation-scope-20261105.json',
                    'POINT_DIVERSITY': 'point-diversity-20261105.json',
                    'CANDIDATE_REJECTION': 'candidate-rejection-20261105.json',
                    'ROW_CONTEXT': 'row-context-20261105.json',
                    'PREPARATION_CENTER': 'preparation-center-20261105.json',
                    'ROUTE_GOAL': 'route-goal-20261105.json',
                    'ANONYMOUS': 'anonymous-recovery-20261102.json',
                    'BINDING_QUERY': 'binding-query-20261102.json',
                    'PAYWALL_EXIT': 'paywall-exit-role-20261102.json',
                    'DYNAMIC_PREPARATION': 'dynamic-preparation-20261103.json',
                }
                fixture_env = {**os.environ, **{
                    f'PEREGRINE_{name}_FIXTURE': str(inputs / 'tools/launch/tests/fixtures' / file)
                    for name, file in fixture_names.items()}}
                ran = subprocess.run([str(build / 'scenarios')], capture_output=True, text=True, timeout=60, env=fixture_env)
                manifest['native_exit_code'] = ran.returncode
                manifest['result_classification'] = 'behavior_pass' if ran.returncode == 0 else 'behavior_failure'
                (report / 'native.stdout.log').write_text(ran.stdout)
                (report / 'native.stderr.log').write_text(ran.stderr)
                rows = json.loads(ran.stdout)
                (report / 'scenarios.json').write_text(json.dumps(rows, ensure_ascii=False, indent=2))
                delivery = [r for r in rows if r['name'].startswith('delivery_stall_')]
                dynamic = [r for r in rows if r['name'].startswith('dynamic_preparation_')]
                manifest.update(dynamic_scenarios=len(dynamic), dynamic_passed=sum(bool(r['passed']) for r in dynamic), scenarios=len(rows), passed=sum(bool(r['passed']) for r in rows),
                                delivery_scenarios=len(delivery), delivery_passed=sum(bool(r['passed']) for r in delivery),
                                failures=[{'name': r['name'], 'reason': r.get('reason')} for r in rows if not r['passed']])
                print(f"Delivery stall scenarios: {manifest['delivery_passed']}/{len(delivery)}; "
                      f"all production controls: {manifest['passed']}/{len(rows)}; report: {report}")
                self.assertGreaterEqual(len(delivery), 10)
                for row in rows:
                    with self.subTest(scenario=row['name']):
                        self.assertTrue(row['passed'], row.get('reason'))
                self.assertEqual(ran.returncode, 0, ran.stderr[-4000:])
        finally:
            final = hashes(paths)
            manifest['changed_inputs_during_run'] = [name for name in paths if final[name] != initial[name]]
            manifest['snapshot_sha256'] = hashlib.sha256(json.dumps(copied, sort_keys=True).encode()).hexdigest()
            manifest['source_changes_are_behavior_failures'] = False
            manifest['sourcehash_at_start'] = initial
            manifest['sourcehash_at_end'] = final
            (report / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    unittest.main()
