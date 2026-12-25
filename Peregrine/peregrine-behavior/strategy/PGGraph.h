#import <Foundation/Foundation.h>
#import "PGBehavior.h"

NS_ASSUME_NONNULL_BEGIN

@class PGRouteAction;

@interface PGState : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *activity;
@property (nonatomic, assign) NSInteger visits;
@end

@interface PGTransition : NSObject
@property (nonatomic, strong) PGState *from;
@property (nonatomic, strong) PGState *to;
@property (nonatomic, copy) NSString *actionID;
// Captured only after real ordinary input and confirmed navigation. Nil keeps
// the legacy graph API contract; Model observations always provide a recipe.
@property (nonatomic, strong, nullable) PGRouteAction *routeAction;
@property (nonatomic, assign, readonly) double routeCostMilliseconds;
@property (nonatomic, assign, readonly) NSUInteger routeCostSamples;
@property (nonatomic, assign, readonly) NSUInteger confirmedArrivals;
@property (nonatomic, assign, readonly) NSUInteger failedArrivals;
@end

@interface PGGraph : NSObject
@property (nonatomic, strong, readonly) NSArray<PGState *> *states;
@property (nonatomic, strong, readonly) NSArray<PGTransition *> *transitions;
// Incremented each time a screen is resolved. N-step Q uses it to choose the learning rate.
@property (nonatomic, assign, readonly) NSInteger observationCount;

- (PGState *)stateForNodes:(NSArray<PGElementNode *> *)nodes
                  activity:(nullable NSString *)activity
                   created:(BOOL * _Nullable)created;
// Uses the caller's shared page identity verbatim. Like stateForNodes:, each
// call increments visits and observationCount; activity is first-seen metadata.
- (PGState *)stateForKey:(NSString *)key
                activity:(nullable NSString *)activity
                 created:(BOOL * _Nullable)created;
- (nullable PGTransition *)transitionFrom:(PGState *)from
                                 actionID:(NSString *)actionID
                                       to:(PGState *)to;
- (PGTransition *)addTransitionFrom:(PGState *)from
                           actionID:(NSString *)actionID
                                 to:(PGState *)to;
// Replaces the latest eligible action set for a registered state. Empty action
// IDs are ignored. This neither marks attempts nor creates transitions.
- (void)noteAvailableActionIDs:(NSSet<NSString *> *)actionIDs forState:(PGState *)state;
// Call only after real injection. Attempts persist per page key, independently
// of visits, availability refreshes and confirmed edges. Unknown states are ignored.
- (void)noteAttemptedActionID:(NSString *)actionID inState:(PGState *)state;
- (NSSet<NSString *> *)unexploredActionIDsForState:(PGState *)state;
// An exactly associated actual traversal of an existing edge. Confirmation
// timing includes preparation, execution and bounded observation. Unknown or
// invalid timing does not update the cost sample; reliability is independent.
// No edges, attempts or observations are created here. A changed recipe resets
// its old statistics; geometry is deliberately absent from the recipe.
- (void)noteTraversalForTransition:(PGTransition *)transition confirmed:(BOOL)confirmed
              elapsedMilliseconds:(double)elapsed;
- (NSArray<PGTransition *> *)transitionsFromState:(nullable PGState *)state;
// Lowest observed positive-cost route over recorded edges with nonempty IDs and
// registered endpoints. An explicitly unreconstructable recipe (e.g. an old
// DRAG path) is evidence, but cannot supply a replayable route. Legacy edges
// without recipes are kept. If a source has an availability snapshot, its route
// action must still be in that latest set (an empty set blocks every exit).
// This also applies to implicit navigation actions such as BACK.
// No snapshot preserves legacy edge eligibility; the caller must add only
// confirmed ordinary edges and revalidate each step before execution.
// Returns @[] for a frontier here, nil when none is found within the budget.
// Bounded Dijkstra admits at most 512 states including the start and examines
// at most 4096 edges, including rejected edges. Equal costs preserve FIFO order;
// unmeasured edges retain equal cost. Admitted states remain eligible after a
// budget fills. Optimality is limited to the admitted subgraph. Queries do not mutate
// the graph. These are search bounds, not storage limits: run-local states,
// edges and attempt history remain unbounded until the graph is released.
// No storage eviction is performed.
- (nullable NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state;
// Excludes these navigation action IDs at every hop for this query only.
// Frontier accounting itself is unchanged; avoidance does not record attempts.
- (nullable NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state avoidingActionIDs:(nullable NSSet<NSString *> *)avoiding;
// Revalidate only the first step against this observation's executable set.
// Remote frontiers/edges use their last structural discovery snapshot. A local
// temporarily deferred frontier does not block searching other reachable pages.
- (nullable NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state
    avoidingActionIDs:(nullable NSSet<NSString *> *)avoiding
    availableFirstActionIDs:(nullable NSSet<NSString *> *)available;
// A confirmed arrival can expose a structurally retained but currently
// unready frontier. Defer these goals for this query only, while preserving
// their outgoing edges, untried targets and all legacy query contracts.
- (nullable NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state
    avoidingActionIDs:(nullable NSSet<NSString *> *)avoiding
    availableFirstActionIDs:(nullable NSSet<NSString *> *)available
    deferringGoalStateKeys:(nullable NSSet<NSString *> *)deferred;
// Same bounded pure search, restricted to one remaining goal. Used to check
// alternative first hops before temporarily deferring an entire goal.
- (nullable NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state
    avoidingActionIDs:(nullable NSSet<NSString *> *)avoiding
    availableFirstActionIDs:(nullable NSSet<NSString *> *)available
    deferringGoalStateKeys:(nullable NSSet<NSString *> *)deferred
    seekingGoalStateKey:(nullable NSString *)goal;
// Exclude only these concrete first transitions, preserving other destinations
// and operation recipes on the same semantic control and all later hops.
- (nullable NSArray<PGTransition *> *)routeToUnexploredStateFrom:(PGState *)state
    avoidingActionIDs:(nullable NSSet<NSString *> *)avoiding
    availableFirstActionIDs:(nullable NSSet<NSString *> *)available
    deferringGoalStateKeys:(nullable NSSet<NSString *> *)deferred
    seekingGoalStateKey:(nullable NSString *)goal
    avoidingFirstTransitions:(nullable NSSet<PGTransition *> *)firstTransitions;
// Actions whose edge stays inside the given state keys.
- (NSSet<NSString *> *)actionIDsTouchingStateKeys:(NSSet<NSString *> *)keys;
@end

NS_ASSUME_NONNULL_END
