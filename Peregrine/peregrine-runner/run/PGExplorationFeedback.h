#import "PGOperatePlayer.h"
#import "PGStepScreen.h"
#import "PGTargetReadiness.h"
#import "PGAppWatch.h"

NS_ASSUME_NONNULL_BEGIN
@class PGModel;
@class PGBlockRecovery;
@class PGOverlayDecision;
@class PGExecutionReceipt;
@class PGActionOutcomeMemory;
@class PGVisualAttemptGuard;
@class PGPreparationBudget;

// Connects ordinary decisions to outcomes/readiness. Gates carry only explicit
// scene evidence and execution status, never protected nodes or model decisions.
@interface PGExplorationFeedback : NSObject
{
@package
    PGModel *_model;
    PGEventLog *_log;
    PGActionOutcomeMemory *_outcomes;
    PGTargetReadiness *_readiness;
    PGVisualAttemptGuard *_visualAttempts;
    PGPreparationBudget *_preparation;
    NSTimeInterval (^_clock)(void);
    NSString *_preparationCancelReason;
    NSString *_ordinarySource;
    PGOperate *_boundaryCancelledOperate;
    BOOL _ordinaryStep;
    BOOL _recoveryOpportunity;
    BOOL _observedProgress;
    BOOL _externalOriginTrusted;
    NSString *_verificationEpisodeID;
    NSString *_ordinaryPlanningEpisodeID;
    NSString *_ordinaryPlanningExecutionID;
    NSString *_ordinaryPlanningObservationID;
    NSString *_protectedScene;
    NSString *_finishedBeforeProtectedExecution;
    BOOL _retainingPreparationRecovery;
    PGOperate *_ordinaryRecoveryOperate;
    NSString *_preparationRecoveryEpisodeID;
    NSString *_preparationEscalationKey;
    NSArray<PGElementNode *> *_candidateNodes;
    NSArray<PGElementNode *> *_candidateChoices;
    NSString *_candidateActivity;
    NSMapTable<PGElementNode *, NSDictionary *> *_candidateRejections;
    NSMutableArray<NSDictionary *> *_candidateRejectionSamples;
    NSUInteger _candidateRejectedCount;
    NSDictionary *_candidateObservation;
    PGTargetReadiness *_candidatePreview;
    NSUInteger _candidatePreviewCount;
    NSTimeInterval _candidatePreviewDuration;
    BOOL _visualContinuityActive;
    NSString *_visualSource;
    uint64_t _canvasStagnantFingerprint;
    NSUInteger _canvasStagnantClicks;
    NSUInteger _canvasStagnantEscapes;
    NSMutableOrderedSet<NSNumber *> *_canvasRecentFingerprints;
    NSUInteger _canvasGateMisses;
    NSUInteger _canvasDeadlockRestarts;
    NSTimeInterval _canvasLastDeadlockRestartAt;
    NSMutableOrderedSet<NSString *> *_visualRegions;
    NSMutableOrderedSet<NSString *> *_visualReceipts;
    NSUInteger _visualRepeatedAttempts, _visualDiversionStage;
    PGOperate *_visualDiversion;
    PGOperate *_visualReadyOperate;
    NSString *_visualVerificationEpisodeID;
    PGOperate *_executionReadyOperate;
    NSMutableOrderedSet<NSString *> *_executionReceipts;
    NSMutableDictionary<NSString *, NSNumber *> *_bindingTransportReobservations;
}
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
@end
NS_ASSUME_NONNULL_END

#import "PGExplorationFeedback+Recovery.h"
