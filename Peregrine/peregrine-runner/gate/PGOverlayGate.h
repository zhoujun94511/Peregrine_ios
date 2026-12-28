#import <XCTest/XCTest.h>
#import "PGStepScreen.h"

NS_ASSUME_NONNULL_BEGIN

@class PGEventLog;

typedef NS_ENUM(NSInteger, PGOverlayAction) {
    PGOverlayActionNone = 0,
    PGOverlayActionOperate,
    PGOverlayActionForeground,
};

// What to do when a full-screen paywall or ad is covering the app.
@interface PGOverlayDecision : NSObject
@property (nonatomic, assign) PGOverlayAction action;
@property (nonatomic, strong, nullable) PGOperate *operate;
// Explicit detector evidence for outcome correlation only. Nil means unknown;
// the execution policy still protects every non-None decision independently.
@property (nonatomic, copy, nullable) NSString *outcomeScene;
@end

// Recognizes a full-screen paywall (subscribe/purchase words covering the screen) or ad.
// A page whose only clickable controls are purchase controls is also a paywall: edge back leaves it up.
// Paywall exit requires a whole action phrase, or top-corner resource-name
// evidence with a UI role and terminal exit command. Content/value keywords and
// unknown corners never grant exit permission; absence retains finite BACK/restart.
// A wide close bar is tapped at both ends. Separate left and right close controls are both tapped.
// A present side that has no named close yet waits up to 8 seconds. An unnamed
// corner never gains click permission merely because that wait expires; it
// needs current positive close evidence, otherwise the finite BACK/restart path.
// Explicitly disabled close candidates wait within the same loading window and
// never consume a click opportunity; permanent disability falls back to BACK.
// Enabled/unknown named controls are tried immediately; if still present, the same bounded loading
// window permits one retry per side. Successful close/back commands get a short
// observation window before escalation; a command return is not exit confirmation.
// A current image may supply a separate close glyph only with explicit ad/app
// close intent and bounded top-corner geometry; intersecting disabled AX evidence
// vetoes that glyph. Its single retry requires fresh visual evidence.
// Restart starts a new loading window.
// A candidate covering more than a quarter of the screen is ignored.
// A short give-up label taps that control and does not tap continue-watching or a corner.
// Continue-watching does not start that path. Give-up copy keeps an ad round already open.
// Task/word-bank forms get one fill and a finite close/back/dismiss/restart ladder,
// then remain protected until semantic observations show that the form has left.
@interface PGOverlayGate : NSObject
// Applies to form and paywall recovery; advertisement policy is independent.
@property (nonatomic, assign) BOOL allowsRestart;
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
@property (nonatomic, assign, readonly) BOOL protectingPaywall;
@property (nonatomic, copy, readonly, nullable) NSString *paywallExitEndReason;
@property (nonatomic, copy, readonly, nullable) NSString *formExitEndReason;
@property (nonatomic, copy, readonly) NSDictionary *paywallExitFields;
// Charge an unavailable or higher-priority observation only after the final
// paywall request. It cannot confirm persistence, exit, or renew requests.
- (void)noteUnavailablePaywallObservation;
// An ordinary action that was actually issued clears the memory of a
// no-exit paywall restart. A frame that only leaves the overlay gate,
// including the relaunch frame that confirms the paywall is absent, does not.
- (void)noteOrdinaryExploration;
- (void)noteUnavailablePaywallScreen:(nullable PGStepScreen *)screen;
// Call once per loop, including iterations consumed by higher-priority gates.
- (void)beginStep;
// Monotonic clock boundary, recorded only when local observation tracing is on.
- (NSTimeInterval)observationUptime;
// Local visual evidence boundary; only the ad gate may consume this result.
- (nullable PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen;
- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application;
// Feedback is ignored for decisions from outside/image gates and wait decisions.
// Advertisement command feedback schedules observation, never asserts closure.
- (void)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded;
// Explicit boundary for deterministic replay; this is command-return evidence,
// never proof that the input was delivered or that the protected page left.
- (BOOL)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded returnedAt:(NSTimeInterval)returnedAt;
@end

NS_ASSUME_NONNULL_END
