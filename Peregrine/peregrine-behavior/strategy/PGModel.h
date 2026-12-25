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
- (void)observePlanningNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
// Replan this model's waiting choice when a known origin is lost, or when an
// unknown-origin choice becomes readable. Persistently unknown visual choices
// remain usable. Independent commands never consume a model frontier.
- (BOOL)shouldReplanUnattributedOperate:(PGOperate *)operate;
// Attempt accounting uses the frozen choice origin even if later observations
// differ. Such a receipt remains unknown and cannot create a navigation edge;
// an interrupted/replaced choice or explicit no-injection cannot consume it.
- (void)notePlanningExecution:(PGOperate *)operate succeeded:(BOOL)succeeded
                   attempted:(BOOL)attempted executionID:(nullable NSString *)executionID;
// Preserve actual attempt accounting when final ownership is absent/unknown,
// without attributing route failure, navigation or novelty to that input.
- (void)notePlanningExecution:(PGOperate *)operate succeeded:(BOOL)succeeded
                   attempted:(BOOL)attempted executionID:(nullable NSString *)executionID
              foregroundOwned:(BOOL)foregroundOwned;
// Feedback supplies the finished, exactly associated ordinary Back episode.
// Early unchanged captures while that episode is waiting are not a failure.
- (void)notePlanningBackVerification:(NSString *)result executionID:(nullable NSString *)executionID;
- (void)interruptPlanning;
// Called when the just-injected ordinary action caused the target app to leave
// foreground for an external app (e.g. OAuth/deep-link). Attributes the exit to
// the pending/recent action, penalizes any pending route edge, and blocks
// repeat external-launch actions before falling through to interruptPlanning.
- (void)interruptPlanningForExternalExit;
@end

NS_ASSUME_NONNULL_END
