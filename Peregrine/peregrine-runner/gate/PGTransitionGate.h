#import "PGOverlayGate.h"

NS_ASSUME_NONNULL_BEGIN

// A readable public hierarchy may still be only navigation chrome. Unknown
// content is not a system-page classification or ordinary execution permission.
// Call after known scene gates and before every ordinary action source.
@interface PGTransitionGate : NSObject
@property (nonatomic, strong, nullable) PGEventLog *eventLog;
@property (nonatomic, assign, readonly) BOOL heldAfterBudget;
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock;
- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application;
// A known dedicated scene takes over. End the unknown attempt as interrupted,
// never recovered; a later shell starts its own waiting budget.
- (void)interruptForScene:(NSString *)scene;
// A generic unread/slow hold has no known scene evidence and must retain the
// unknown attempt's budget. Outside decisions and explicit outcome scenes can take over.
- (void)interruptForDecision:(PGOverlayDecision *)decision scene:(NSString *)scene;
@end

NS_ASSUME_NONNULL_END
