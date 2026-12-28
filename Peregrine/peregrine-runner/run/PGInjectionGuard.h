#import <XCTest/XCTest.h>
@class PGOperate, PGElementNode, PGExecutionPolicy, PGEventLog, PGActionTiming;

NS_ASSUME_NONNULL_BEGIN
// One action's final ownership boundary. Coordinate/query preparation and
// synchronous phase diagnostics must finish before this check. It cannot cancel
// a public XCTest call after entry or make the state read and injection atomic.
@interface PGInjectionGuard : NSObject
@property (nonatomic, readonly) BOOL injectionAttempted;
// Named binding only. Zero disables it. The first input starts a different
// phase (for example TYPE readiness), which retains its own existing budget.
@property (nonatomic, assign) NSInteger preparationLimitMillis;
@property (nonatomic, readonly) BOOL preparationBudgetExpired;
- (BOOL)preparationBudgetAvailable;
// The same qualification with a refusal event; never marks input as attempted.
- (BOOL)checkPreparationBudget;
- (instancetype)initWithApplication:(XCUIApplication *)application
                            policy:(PGExecutionPolicy *)policy
                            timing:(PGActionTiming *)timing
                               log:(PGEventLog *)log
                            action:(NSDictionary *)action;
- (BOOL)beginPhase:(NSString *)phase operate:(PGOperate *)operate
             nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement;
// Optional read-only prerequisite, after phase diagnostics and before the
// final foreground/policy check. A refusal must not count as attempted input.
- (BOOL)beginPhase:(NSString *)phase operate:(PGOperate *)operate
             nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement
         preflight:(nullable BOOL (^)(void))preflight;
- (BOOL)allowsPreparationForOperate:(PGOperate *)operate
                              nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement;
@end
NS_ASSUME_NONNULL_END
