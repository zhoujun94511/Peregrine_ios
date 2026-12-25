#import <XCTest/XCTest.h>

NS_ASSUME_NONNULL_BEGIN

// Opt-in real UIKit regression suite. Without this TEST RUNNER environment
// variable, every method skips before constructing/launching an application:
//   PEREGRINE_BINDING_FIXTURE_BUNDLE_ID=com.peregrine.LiveBindingFixture
//   PEREGRINE_BINDING_REPORT_DIR=<parent output directory>/fixture (optional)
// Install the standalone tools/launch/tests/fixtures/live_binding_fixture.m app
// first. Requires iOS 16.4+ for direct XCUIApplication openURL:, no Safari.
// Parent verification only, after all whitebox suites pass, in one ae sim lease:
//   xcodebuild build-for-testing -workspace Peregrine/Peregrine.xcworkspace \
//     -scheme PeregrineRunner -destination 'platform=iOS Simulator,id=<leased UDID>' \
//     -derivedDataPath <parent build directory> CODE_SIGNING_ALLOWED=NO
// Set the variable in the generated .xctestrun's EnvironmentVariables for the
// PeregrineRunner entry (not the fixture's launchEnvironment or shared scheme).
// Then test-without-building using that .xctestrun and the SAME leased device:
//   -only-testing:PeregrineRunner/PGLiveTargetBindingTests
// Keep the result bundle: source/mutation/result trees, counters, injection
// attempts/points and the production event log are attached to each test.
// REPORT_DIR is created if needed and receives <test selector>-<UUID>/ with
// evidence.json, summary.json (completed tests only), all JSON attachments,
// and peregrine-events.jsonl. Parent monitoring may glob nested event logs.
// evidence.json includes source/mutation tokens, timestamps, readbacks, selected
// attributes and injection/taps/activations/traps/result. Without REPORT_DIR
// the same evidence remains available as XCTest attachments.
// The app's registered scheme must be peregrine-binding-fixture.
@interface PGLiveTargetBindingTests : XCTestCase
@end

NS_ASSUME_NONNULL_END
