#import "PGExplorationFeedback.h"

NS_ASSUME_NONNULL_BEGIN

static const NSUInteger PGVisualHistoryLimit = 128;

@interface PGExplorationFeedback (Recovery)
- (void)observeForeground:(PGForegroundWatch)process state:(XCUIApplicationState)state recovery:(PGAppWatchRecovery)recovery;
- (void)holdForRecoveryVerification;
- (void)holdForRecoveryVerificationWithScreen:(PGStepScreen *)screen;
- (void)prepareForOrdinaryRecovery:(PGOperate *)operate;
- (void)noteOrdinaryRecoveryExecution:(PGOperate *)operate result:(PGOperateResult)result receipt:(nullable PGExecutionReceipt *)receipt;
- (void)interrupt;
- (void)finishStep;
- (void)retainExternalOrigin;
- (void)retainExternalStep;
- (BOOL)consumePlanningRecoveryObservation:(PGStepScreen *)screen;
- (void)clearOrdinaryPlanKeepingPreparation;
- (void)clearCandidatePreference;
- (void)recordOutcomes;
@end

NS_ASSUME_NONNULL_END
