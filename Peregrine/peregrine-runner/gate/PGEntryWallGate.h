#import <Foundation/Foundation.h>
#import "PGStepScreen.h"
#import "PGOperate.h"
#import "PGEntryWallRules.h"
@class PGEventLog;

NS_ASSUME_NONNULL_BEGIN

// Bounded runner gate that safely passes generic third-party entry blockers
// (privacy consent, update dismiss, onboarding, auth wall skip/back, load retry).
// Runs AFTER protected gates (outside/overlay/image/transition) and BEFORE
// generic model exploration. Never overrides immutable safety rules.
@interface PGEntryWallGate : NSObject
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
@property (nonatomic, assign, readonly) PGEntryWallKind lastKind;
- (nullable PGOperate *)operateForScreen:(PGStepScreen *)screen;
- (void)reset;
@end

NS_ASSUME_NONNULL_END
