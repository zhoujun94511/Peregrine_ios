#import <Foundation/Foundation.h>
#import "PGBehavior.h"
#import "PGGraph.h"
#import "PGExplorationState.h"
#import "PGNavigationCycleGuard.h"

NS_ASSUME_NONNULL_BEGIN

// Runner mode uses admitted observations, actual execution receipts and stable
// subsequent destinations. Structural families, attempts, learning and graph
// frontiers share one identity. A choice alone never learns a transition.
// Standalone callers that do not supply observations retain the legacy model;
// pixel/unknown sources do not produce semantic graph/coverage claims.
@interface PGModel : NSObject
{
@package
    PGGraph *_graph;
    PGNavigationCycleGuard *_navigationCycleGuard;
    PGExplorationStateMemory *_planningMemory;
    PGExplorationState *_planningState;
    PGState *_planningGraphState;
    NSDictionary *_planningPending;
    NSDictionary *_planningOutcome;
    NSString *_planningObservedKey;
    NSUInteger _planningObservedCount;
    NSUInteger _planningTotalObservations;
    BOOL _planningNoEffectWindow;
    PGExplorationContrast *_planningContrast;
    NSString *_planningContrastPage;
    NSMutableOrderedSet<NSString *> *_planningPreferredRequests;
    // Bounded run-local probe requests, not attempted controls or coverage.
    // Survive interruption/reentry so a protected excursion cannot rearm them.
    NSMutableSet<NSString *> *_planningSecondaryRequests;
    NSMutableArray<NSDictionary *> *_planningPointRegions;
    double _planningReward;
    BOOL _observedPlanning;
    NSString *_routeExpected;
    NSString *_routeChoiceGoal;
    NSDictionary *_routeArrivedGoal;
    NSDictionary *_routeChoiceIntent;
    NSMutableArray<NSDictionary *> *_routeConfirmedLegs;
    BOOL _routeObservationComparable;
    // Run-local scheduling evidence, never attempted coverage or a blacklist.
    // No eviction: a full budget stops remote probes until real novelty.
    NSMutableSet<NSString *> *_routeDeferredGoals;
    NSUInteger _routeGoalProbeCount;
    // Proven ghost-frontier pages (confirmed arrival with ready_untried_actions==0
    // despite knownFrontier>0 under an unchanged available action set). Cooldown
    // survives unrelated target novelty and restarts, clearing immediately if
    // the page ever presents a ready frontier again.
    NSMutableDictionary<NSString *, NSNumber *> *_ghostFrontierStrikes;
    NSMutableDictionary<NSString *, NSString *> *_ghostFrontierAvailableSig;
    NSMutableDictionary<NSString *, NSNumber *> *_ghostFrontierCooldownUntil;
    NSMutableOrderedSet<NSString *> *_ghostFrontierOrder;
    // Persistently unreachable route goals (repeated failed route hops toward
    // the same goal, e.g. scrolled/transient states). Exponential cooldown
    // survives unrelated target novelty and restarts, clearing immediately if
    // the goal page is actually observed again.
    NSMutableDictionary<NSString *, NSNumber *> *_unreachableGoalMisses;
    NSMutableDictionary<NSString *, NSNumber *> *_unreachableGoalCooldownUntil;
    NSMutableOrderedSet<NSString *> *_unreachableGoalOrder;
    NSMutableDictionary<NSString *,NSNumber *> *_routeFailures;
    NSMutableOrderedSet<NSString *> *_routeFailureOrder;
    // A failed node route is not fresh evidence to repeat it in the same
    // ordinary context. Keep this separate from actual full-run failures.
    NSMutableOrderedSet<NSString *> *_routeDeferredActions;
    NSString *_routeDeferredPage, *_routeDeparturePage;
    NSUInteger _routeDepartureObservations;
    PGOperate *_planningCommittedOperate;
    NSString *_planningLastExecutionID;
    NSString *_planningChoicePage;
    PGState *_planningChoiceGraphState;
    PGTransition *_planningChoiceRoute;
    NSTimeInterval _planningChoiceStartedAt;
    // Retain only this fact through identity loss so Feedback can cancel the
    // waiting choice. It grants neither an origin nor permission to execute.
    BOOL _planningChoiceHadOrigin;
    NSUInteger _stagnantAttempts, _explorationEscapeStage, _explorationRestartCooldown, _consecutiveCycleRestarts, _cooldownRevisitCount;
    NSMutableOrderedSet<NSString *> *_revisitHistory;
    PGOperate *_explorationEscape;
    NSString *_newPlanningPage;
    BOOL _explorationExhausted;
    NSString *_explorationExhaustionReason;
    BOOL _planningChoiceExhaustedBack, _unproductiveFrontierBack;
    NSString *_frontierBackExecutionID, *_frontierBackOriginPage;
    BOOL _frontierBackObservedUnchanged;
    NSUInteger _frontierBackPreparationRefusals;
    NSString *_frontierBackRefusalPage;
    BOOL _frontierBackRecoveryNoRestart;
    // Bounded run-local input effects, not another navigation graph. Retain
    // only semantic hashes/recipes, never source nodes or coordinates.
    NSMutableArray<NSMutableDictionary *> *_inputWitnesses;
    NSDictionary *_inputWitnessCandidate, *_inputChoiceContext, *_inputChoiceRestore;
    NSString *_inputChoiceTarget, *_inputChoiceValue;
    NSMutableSet<NSString *> *_inputRestoreRequests;
    NSUInteger _inputRestoreConfirmedObservations;
    NSString *_lastLoopKey;
    NSMutableDictionary<NSString *, NSString *> *_loopKeyByPageKey;
    NSMutableOrderedSet<NSString *> *_loopKeyOrder;
    NSMutableDictionary<NSString *, NSString *> *_semanticEdgeByActionID;
    NSMutableOrderedSet<NSString *> *_semanticEdgeOrder;
    NSString *_inputRestoreContinuationPage, *_inputRestoreContinuationValue;
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *_planningPaginationScrolls;
    // Per-predicted-edge 3-state retry (0=NoMiss, 1=RetryAvailable, 2=RetrySpent),
    // auto-cleared when any navigation confirms that exact edge.
    NSMutableDictionary<NSString *, NSNumber *> *_missedReplayEdges;
    NSMutableOrderedSet<NSString *> *_missedReplayOrder;
    // Parent continuation after returning from a child page.
    NSString *_parentContinuationPage;
    NSString *_parentContinuationExcludedAction;
    NSInteger _parentContinuationStep;
    // Immediate ping-pong return tracking for reward penalty.
    NSString *_lastDeparturePage;
    NSInteger _lastDepartureStep;
    // Dismissed panel / dead-end entry cooldown & same-family child return cooldown.
    NSDictionary *_lastForwardEntry;
    NSMutableDictionary<NSString *, NSNumber *> *_dismissedEntryCounts;
    NSMutableDictionary<NSString *, NSNumber *> *_dismissedEntryCooldownUntil;
    NSMutableOrderedSet<NSString *> *_dismissedEntryOrder;
    NSMutableOrderedSet<NSString *> *_dismissedCooldownOrder;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *_familyReturnTracker;
    NSMutableOrderedSet<NSString *> *_familyReturnOrder;
    // Named list-row destination stability for fresh peer substitution.
    NSMutableDictionary<NSString *, NSMutableDictionary *> *_listRowDestinations;
    NSMutableOrderedSet<NSString *> *_listRowOrder;
    NSMutableDictionary<NSString *, NSString *> *_actionFamilyByKey;
    NSMutableDictionary<NSString *, NSString *> *_actionRowByKey;
    NSMutableDictionary<NSString *, NSString *> *_actionRangeKeyByAction;
    NSMutableDictionary<NSString *, NSString *> *_actionCycleTagByKey;
    // Range-control sample cap (Slider/PickerWheel/Stepper <= 3 samples).
    NSMutableDictionary<NSString *, NSNumber *> *_rangeSampleCounts;
    NSMutableOrderedSet<NSString *> *_rangeSampleOrder;
    // Pagination scroll evidence (NewlyVisibleCandidates).
    NSSet<NSString *> *_pendingPaginationActionIDs;
    NSString *_pendingPaginationPage;
    NSString *_pendingPaginationContentSig;
    // Replay target work attribution after a graph route arrives at its goal.
    NSString *_pendingReplayWorkGoal;
    // External-app foreground-exit attribution and cooldown blocking.
    NSMutableDictionary<NSString *, NSNumber *> *_externalExitCounts;
    NSMutableDictionary<NSString *, NSNumber *> *_externalExitCooldownUntil;
    NSMutableOrderedSet<NSString *> *_externalExitOrder;
    NSDictionary *_lastExternalExitCandidate;
    // Seen-(pageKey, contentKey) novelty continuation for multi-step same-structure
    // wizards/onboarding/quizzes of arbitrary length: advances while each click
    // reveals genuinely unseen contentKey, and stops immediately on repeat/unchanged.
    NSString *_contentAdvancePage;
    NSString *_contentAdvanceAction;
    NSString *_contentAdvanceContentKey;
    NSMutableOrderedSet<NSString *> *_contentAdvanceSeenKeys;
}
@property (nonatomic, strong, readonly) PGGraph *graph;
@property (nonatomic, strong, readonly) PGOperateSelector *selector;
@property (nonatomic, strong, readonly) PGNavigationCycleGuard *navigationCycleGuard;
@property (nonatomic, assign, readonly) NSInteger decisionCount;
@property (nonatomic, assign) NSInteger restartMeter;
// When set, the 101-decision meter keeps selecting a click.
@property (nonatomic, assign) BOOL skipRestart;
- (instancetype)initWithAgent:(PGAgentKind)kind;
- (PGOperate *)operateForTreeText:(nullable NSString *)treeText activity:(nullable NSString *)activity;
- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
// The action that entered the current screen should not be chosen again.
- (void)blacklistLastAction;
// The last operate was replaced and never ran. The next screen is not linked to it.
- (void)discardLatestOperate;
// Explicit readiness cancellation only. Object identity prevents a stale plan
// from rolling back a different choice with the same legacy actionID.
- (void)cancelUninjectedOperate:(PGOperate *)operate;
// A cycle-escape RESTART from the latest operateForNodes actually ran.
- (void)confirmCycleRestart;
// Reads and writes peregrine-<bundle>.reuse.json. An empty directory uses the temporary directory.
- (void)loadReuseFromDirectory:(nullable NSString *)directory bundleID:(nullable NSString *)bundleID;
- (void)loadReuseFromDirectory:(nullable NSString *)directory bundleID:(nullable NSString *)bundleID buildVersion:(nullable NSString *)buildVersion;
- (void)saveReuse;
// The runner's admitted ordinary observation is the sole identity owner.
// This mode never learns an executed edge merely from choosing an action.
@property (nonatomic, readonly) BOOL observedPlanning;
// No reachable frontier and the bounded ordinary escape ladder was exhausted
// with restart disabled or denied. The runner ends explicitly instead of pingpong Back.
@property (nonatomic, readonly) BOOL explorationExhausted;
@property (nonatomic, copy, readonly, nullable) NSString *explorationExhaustionReason;
@property (nonatomic, strong, readonly, nullable) PGExplorationState *planningState;
@property (nonatomic, copy, readonly, nullable) NSDictionary *planningOutcome;
@property (nonatomic, copy, readonly, nullable) NSString *pendingPlanningExecutionID;
@property (nonatomic, copy, nullable) void (^planningEventHandler)(NSDictionary *fields);
// Monotonic selection-to-confirmation timing. Feedback supplies its observation
// clock; standalone callers default to system uptime.
@property (nonatomic, copy) NSTimeInterval (^planningClock)(void);
@end

NS_ASSUME_NONNULL_END

#import "PGModel+Observation.h"
#import "PGModel+Execution.h"
