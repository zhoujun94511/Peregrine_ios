#import <CoreGraphics/CoreGraphics.h>
#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGAgentKind) {
    PGAgentKindUnspecified = 0,
    PGAgentKindSataRL = 1,
    PGAgentKindNStepQ = 3,
};

@class PGReuseModel;
@class PGGestureMix;
@class PGRouteAction;
@class PGInputGenerator;

@interface PGOperateSelector : NSObject
@property (nonatomic, assign) PGAgentKind kind;
// SataRL explores when a random unit value is below this. 0 keeps every pick greedy.
@property (nonatomic, assign) double epsilon;
// The reward updates the oldest action in a five-step window.
// A learning rate of 0 selects 0.5 down to 0.25 from graphObservations.
@property (nonatomic, assign) double learningRate;
// Bootstrap factor for that window. 0.8 matches the reusable Android agent.
@property (nonatomic, assign) double discount;
@property (nonatomic, assign) NSInteger graphObservations;
@property (nonatomic, assign, readonly) NSInteger storedStepCount;
// When set, only nodes whose id, label, value, or type contain this text stay eligible.
@property (nonatomic, copy, nullable) NSString *target;
// Chance of a random pick after every eligible action has been tried. 0 keeps that branch greedy.
@property (nonatomic, assign) double stallExploration;
// UCB1 exploration bonus weight for visited-pool scoring:
// ucbExplorationWeight * sqrt(ln(stateVisits + 1) / (actionVisits + 1)).
// Defaults to 1.5; set to 0 to disable UCB1 bonus.
@property (nonatomic, assign) double ucbExplorationWeight;
// Optional deterministic PRNG seed (SplitMix64). 0 uses arc4random_uniform.
@property (nonatomic, assign) uint64_t randomSeed;
// Opt-in breadth experiment. A model's untried semantic frontier receives its
// primary interaction before gesture stress; learned routes keep their recipe.
// This changes scheduling only, never eligibility, binding or attempt identity.
@property (nonatomic, assign) BOOL primaryFrontierActions;
// Bounded local-work preference within that experiment. Requests, including
// cancelled preparations, are neither injected attempts nor coverage evidence.
@property (nonatomic, readonly) NSUInteger localWorkPriorityRequestCount;
@property (nonatomic, copy, readonly, nullable) NSString *localWorkPriority;
// Model-owned secondary probe, after reachable primary work is exhausted.
// Never a learned route and never a source of target eligibility.
@property (nonatomic, copy, nullable) NSString *planningSecondaryGesture;
// One string per entry. An empty text field uses a random entry. Nil keeps "peregrine".
@property (nonatomic, copy, nullable) NSArray<NSString *> *inputTexts;
// Optional seed-driven deterministic 18-class input generator. When set, TYPE
// actions use generated equivalence classes and sensitive fields are excluded.
@property (nonatomic, strong, nullable) PGInputGenerator *inputGenerator;
@property (nonatomic, strong, nullable) PGReuseModel *reuseModel;
@property (nonatomic, copy, nullable) NSSet<NSString *> *seenActivities;
// Nil keeps every chosen node a tap, with lists swiped up.
@property (nonatomic, strong, nullable) PGGestureMix *gestures;
// Coordinate space of the nodes: screenshot pixels or screen points. Screen gestures and corners need it.
@property (nonatomic, assign) CGSize space;
// Additional ordinary-target eligibility. Dedicated gates do not use the selector.
// Returning NO leaves other eligible controls available before the normal BACK fallback.
@property (nonatomic, copy, nullable) BOOL (^nodeEligibility)(PGElementNode *node);
// Persistent discovery qualification, before temporary execution cooldowns.
// Nil uses nodeEligibility for compatibility. Static filter/target/permanent
// blacklist still apply; this never authorizes an action or resolves a target.
@property (nonatomic, copy, nullable) BOOL (^nodeDiscoveryEligibility)(PGElementNode *node);
// Ordinary point-action preference only, after all original eligibility and
// avoidance checks. A reason defers this candidate when alternatives remain.
// All rejected preserves the original pool and finite preparation recovery.
@property (nonatomic, copy, nullable) NSString * _Nullable (^nodePreparationRejection)(PGElementNode *node, NSString *act);
@property (nonatomic, copy, nullable) void (^preparationPreferenceHandler)(NSDictionary *fields);
@property (nonatomic, copy, nullable) BOOL (^preparationContextAvailable)(void);
// Shared identity supplied by the ordinary observation owner. Nil uses legacy
// stand-alone locators; a missing identity never invents a route target.
@property (nonatomic, copy, nullable) NSString * _Nullable (^nodeActionIdentity)(PGElementNode *node);
// Existing Model's page/target identity without mutable value context. Soft
// priority only; a nil result grants no priority. Never an execution locator.
@property (nonatomic, copy, nullable) NSString * _Nullable (^nodePriorityIdentity)(PGElementNode *node);
@property (nonatomic, copy, nullable) NSSet<NSString *> *planningActionIDs;
// Soft ordinary-frontier ranking, applied after preparation and eligibility.
// Empty/no surviving preference leaves the pool intact; earned routes ignore it.
@property (nonatomic, copy, nullable) NSSet<NSString *> *planningPreferredActionIDs;
// Model supplies this only for ordinary frontier selection. Counts refer to
// weak regions of recent actual point inputs, never target attempts/coverage.
// Applied after eligibility/preparation/frontier, before new-control preference;
// unknown regions/nonpoint actions stay in the pool and routes ignore it.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSNumber *> *planningPointPressures;
// Only for an already-confirmed graph route, never ordinary frontier sampling.
@property (nonatomic, strong, nullable) PGRouteAction *planningRouteAction;
- (NSSet<NSString *> *)availableActionIDsForNodes:(NSArray<PGElementNode *> *)roots activity:(nullable NSString *)activity;
- (NSSet<NSString *> *)discoveredActionIDsForNodes:(NSArray<PGElementNode *> *)roots activity:(nullable NSString *)activity;
// Pure eligibility query; no choice, learning, gestures or execution authority.
- (BOOL)hasPreparationOpportunityForNodes:(NSArray<PGElementNode *> *)roots activity:(nullable NSString *)activity;
// Pure type/role classification shared by frontier and secondary scheduling.
- (NSString *)primaryActForNode:(PGElementNode *)node;
// Returns YES for range/value scrub controls (Slider, PickerWheel, Stepper)
// that should be separated from container pagination scrolls.
- (BOOL)isRangeControlNode:(PGElementNode *)node;

- (instancetype)initWithKind:(PGAgentKind)kind;
- (double)reuseRewardForNodes:(NSArray<PGElementNode *> *)nodes stateVisits:(NSInteger)stateVisits;
- (void)absorbReward:(double)reward;
// Drops the latest action; if its reward has not arrived yet it also leaves the n-step window.
- (void)forgetLatestAction;
// Only for the current choice cancelled by readiness before any injection.
// Does not alter the existing forget/failure semantics.
- (void)rollbackLatestUninjectedChoice;
// Empties the n-step window so a restart does not chain rewards across sessions.
- (void)resetLearningWindow;
- (void)blacklistActionID:(nullable NSString *)actionID;
- (void)clearBlockedActions;
- (void)decayActionValues:(double)factor;
- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)roots
                      activity:(nullable NSString *)activity
                        reward:(double)reward;
- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)roots
                      activity:(nullable NSString *)activity
                        reward:(double)reward
                      avoiding:(nullable NSSet<NSString *> *)banned
                   forceRandom:(BOOL)forceRandom;
// Smallest operable node in a top corner, or nil when none sits there.
- (nullable PGOperate *)cornerOperateForNodes:(NSArray<PGElementNode *> *)roots activity:(nullable NSString *)activity;
@end

NS_ASSUME_NONNULL_END
