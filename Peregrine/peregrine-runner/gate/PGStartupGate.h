#import <XCTest/XCTest.h>
#import "PGStepScreen.h"

NS_ASSUME_NONNULL_BEGIN
@class PGEventLog;

// A bounded grace period for a freshly launched app whose readable hierarchy
// still contains only decorative images/text/containers. Call after all special
// scene gates and before feeding an ordinary page into the model/recovery.
@interface PGStartupGate : NSObject
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
@property (nonatomic, readonly) NSUInteger launchGeneration;
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock;
- (void)noteLaunch;
- (BOOL)shouldWaitForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application;
@end
NS_ASSUME_NONNULL_END
