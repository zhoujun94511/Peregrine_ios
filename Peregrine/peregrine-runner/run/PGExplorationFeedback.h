#import "PGOperatePlayer.h"
#import "PGStepScreen.h"
#import "PGTargetReadiness.h"
#import "PGAppWatch.h"

NS_ASSUME_NONNULL_BEGIN
@class PGModel;
@class PGBlockRecovery;
@class PGOverlayDecision;
@class PGExecutionReceipt;

// Connects ordinary decisions to outcomes/readiness. Gates carry only explicit
// scene evidence and execution status, never protected nodes or model decisions.
@interface PGExplorationFeedback : NSObject
- (instancetype)initWithModel:(PGModel *)model log:(nullable PGEventLog *)log;
- (instancetype)initWithModel:(PGModel *)model log:(nullable PGEventLog *)log clock:(NSTimeInterval (^)(void))clock;
@property (nonatomic, strong, readonly, nullable) PGOperate *pendingOperate;
@property (nonatomic, assign) BOOL allowsCanvasRestart;
- (void)beginStep;
- (void)observeScreen:(PGStepScreen *)screen;
- (void)observeProtectedDecision:(PGOverlayDecision *)decision;
- (void)noteProtectedExecution:(PGOperate *)operate result:(PGOperateResult)result;
- (nullable PGOperate *)recoveryForSignature:(NSString *)signature guard:(PGBlockRecovery *)guard allowsRestart:(BOOL)allowsRestart;
- (PGOperate *)guardVisualOperate:(PGOperate *)operate screen:(PGStepScreen *)screen signature:(nullable NSString *)signature;
- (PGTargetReadinessStatus)prepareOperate:(PGOperate *)operate screen:(PGStepScreen *)screen;
- (void)noteExecution:(PGOperate *)operate result:(PGOperateResult)result screen:(PGStepScreen *)screen;
- (void)noteExecution:(PGOperate *)operate result:(PGOperateResult)result screen:(PGStepScreen *)screen receipt:(nullable PGExecutionReceipt *)receipt;
// Known background + ACTIVATE may carry one bounded origin, never a queued tap.
- (void)observeForeground:(PGForegroundWatch)process state:(XCUIApplicationState)state recovery:(PGAppWatchRecovery)recovery;
- (void)holdForRecoveryVerification;
// The runner supplies the current ordinary-looking capture while Probe is still
// verifying. Retain no queued tap. A matching ordinary planning recovery may
// consume each Probe-qualified observation once for result attribution.
- (void)holdForRecoveryVerificationWithScreen:(PGStepScreen *)screen;
// Cancels queued plans/model edges but retains an unchanged ordinary failure
// episode across a bounded recovery attempt. Lifecycle/protected boundaries
// continue to use the full interruption contract.
- (void)prepareForOrdinaryRecovery:(PGOperate *)operate;
// Explicit recovery receives execution feedback without entering model history.
- (void)noteOrdinaryRecoveryExecution:(PGOperate *)operate result:(PGOperateResult)result receipt:(nullable PGExecutionReceipt *)receipt;
- (void)interrupt;
- (void)finishStep;
@end
NS_ASSUME_NONNULL_END
