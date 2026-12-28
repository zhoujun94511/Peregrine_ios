#import <XCTest/XCTest.h>
#import "PGOverlayGate.h"
#import "PGStepScreen.h"

NS_ASSUME_NONNULL_BEGIN

// Full-screen image zoom / preview. Close, back, foreground return, then at most
// one allowed restart. Commands never prove exit or rearm this episode.
// Exhaustion stays protected; the Runner must end instead of exploring it.
// The page text has to name a preview or gallery, unless the tree is only one or two nodes
// under a large image. A content page with a logo is left alone. The largest node must still
// cover most of the screen, or have letterboxed gallery evidence (large image,
// footer page counter and a named top close). Loading/content pages stay separate.
@interface PGImageGate : NSObject
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
@property (nonatomic, assign) BOOL allowsRestart;
@property (nonatomic, assign, readonly) BOOL protectingPreview;
@property (nonatomic, assign, readonly) BOOL exhausted;
// A known preview can be hidden by an unavailable/foreign observation before
// this gate runs. Charge the same episode without inspecting or exploring it.
- (BOOL)noteUnavailableObservation;
- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application;
@end

NS_ASSUME_NONNULL_END
