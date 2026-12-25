#import <XCTest/XCTest.h>
#import "PGOverlayGate.h"
#import "PGStepScreen.h"

NS_ASSUME_NONNULL_BEGIN

// After the foreground watch has waited, an isolated photo/document picker uses
// its unique navigation Cancel when available; other covering sheets drag down.
// Edge back leaves it open. decisionForScreen does not swipe on the first sighting of that sheet.
// A share sheet is different: its destinations are not explored. Close and cancel are tapped;
// Done is left alone because it sends the share, and the sheet is dragged down when neither is
// present. After the sheet has been seen once, share controls in the app are left out.
@interface PGOutsideGate : NSObject
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen;
- (PGOperate *)dismissCoveringScreen:(CGSize)screen;
// Uses only the current capture's isolated snapshot; never queries picker content.
- (PGOperate *)dismissCoveringScreen:(CGSize)screen snapshot:(nullable PGStepSnapshot *)snapshot;
@end

NS_ASSUME_NONNULL_END
