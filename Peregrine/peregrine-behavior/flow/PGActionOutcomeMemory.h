#import <Foundation/Foundation.h>

@class PGElementNode, PGOperate;

NS_ASSUME_NONNULL_BEGIN

// Run-local ordinary-action feedback. No timers, device APIs, selector policy or BACK
// generation. Use from one serial runner context. init retains at most 128 page/action/value-state
// entries; custom capacity is clamped to 1...512 (including across page revisits).
@interface PGActionOutcomeMemory : NSObject
// Ordinary runner supplies the same classified result consumed by planning.
// Content-only change remains visible but cannot credit navigation/progress.
@property (nonatomic, copy, nullable) NSDictionary *planningOutcome;
- (instancetype)initWithCapacity:(NSUInteger)capacity;
- (instancetype)initWithCapacity:(NSUInteger)capacity clock:(NSTimeInterval (^)(void))clock;

// Call only AFTER all protected-scene gates have allowed ordinary exploration.
// A successful execution is settled by the next readable, nonempty semantic tree.
// Empty/unreadable trees or missing activity interrupt pending; they are not state 0.
// This snapshots semantics/values: mutating the source nodes later cannot alter history.
- (void)observeNodes:(NSArray<PGElementNode *> *)nodes
           activity:(nullable NSString *)activity
           readable:(BOOL)readable;

// Query after observe, before selection/execution. Node must belong to that observation.
// Inputs share TYPE memory; CLICK/DOUBLE_TAP/LONG_PRESS share activation memory.
// The caller selects other ordinary controls first, and decides when to BACK.
// Three CONFIRMED no-progress outcomes avoid the fourth execution.
// Budgets apply to the observed known form/control value state. A changed value
// makes other actions retryable too; missing values neither avoid nor erase history.
// Returning to a previously confirmed value state reuses its budget while in the LRU.
- (BOOL)shouldAvoidNode:(PGElementNode *)node;
- (BOOL)shouldAvoidOperate:(PGOperate *)operate;
- (void)softenAvoidedOnRestart;

// Ordinary executions only. Pass YES only for an actually completed successful action.
// sourceNodes are the tree from which the executed target was chosen, BEFORE mutation.
// Unique query identity or the selector's transient locator can bridge pixels/points.
// Without those, geometry must agree; ambiguous targets interrupt, never guess.
// Current observation and source must also correspond one-to-one for anonymous or
// duplicate identities. A stale/moved source interrupts even if the next tree returns.
// If correction changes the semantic tree, observe the corrected tree before execution.
- (void)noteExecution:(PGOperate *)operate
           succeeded:(BOOL)succeeded
         sourceNodes:(NSArray<PGElementNode *> *)nodes;
- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded
         sourceNodes:(NSArray<PGElementNode *> *)nodes executionID:(NSString *)executionID;
- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded sourceNodes:(NSArray<PGElementNode *> *)nodes
         executionID:(NSString *)executionID finishedAt:(NSTimeInterval)finishedAt;

// Only the runner's known-background process path may call this. One recent
// successful ordinary source can be associated for <=2 seconds, without any
// intervening injection. No external tree, model permission or causal claim.
// ACTIVATE/verification retain the token for <=12 seconds / 32 observations;
// restart, unknown, preemption and any possibly injected operation interrupt it.
- (BOOL)observeExternalProcess;
- (BOOL)holdExternalReturn;
// Verification may retain only an already recognized, continuous in-app scene.
// No new origin or ordinary observation is created; the existing 32-observation
// budget still applies. Caller binds this hold to its active recovery episode.
- (BOOL)holdProtectedReturnForScene:(NSString *)scene;

// Preserve only a successful ordinary origin across explicitly recognized gate
// observations, never observe the protected tree or learn a dedicated action.
// Unknown/switched scenes, failed gate actions and lifecycle/outside boundaries
// must interrupt. A same-page/value return gets finite 8/16/32 ordinary-observation
// cooldown, independent of ordinary no-progress counts. Other controls stay eligible.
- (void)observeProtectedScene:(nullable NSString *)scene;

// Call BEFORE recovery, remote/scheduled action, cancellation or run end,
// and unknown/outside gates. Retains confirmed LRU history, clears pending AND
// current observation, so dedicated actions cannot become ordinary outcome edges.
- (void)interrupt;

// Drain each step. Up to 64 newest detail events are buffered. stage is observed_progress,
// no_progress, interrupted, avoided, protected_entered, protected_return,
// protected_transition or protected_avoided; keys are per-instance salted SHA-256 digests.
// reason is a fixed code; count exists only for known confirmed history, never unknown=0.
// avoided is emitted once per distinct avoided target per observeNodes call, even if
// scoring asks repeatedly. It measures unique filtered targets, NOT executed actions.
// If details were evicted, drain appends at most one stage=buffer_overflow event,
// with dropped_counts for evicted real events (not target-history counts). The
// four legacy keys always exist; protected keys exist when those events overflow.
// The summary contains no target/content fields. Drain clears details AND totals.
- (NSArray<NSDictionary *> *)drainEvents;
@end

NS_ASSUME_NONNULL_END
