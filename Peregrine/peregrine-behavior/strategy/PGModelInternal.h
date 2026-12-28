#import "PGModel.h"
#import "PGBlockRecovery.h"
#import "PGReuseModel.h"
#import "PGRouteAction.h"
#import "PGOverlayRules.h"
#include <math.h>

NS_ASSUME_NONNULL_BEGIN

static const double PGRestartDecay = 0.5;
static const NSTimeInterval PGReuseSaveInterval = 600;
static const NSUInteger PGRouteGoalProbeLimit = 512;
static const NSUInteger PGModelMaxLoopKeyEntries = 1024;
static const NSUInteger PGModelMaxSemanticEdgeEntries = 2048;
static const NSUInteger PGModelMaxRouteFailureEntries = 2048;
static const NSUInteger PGModelMaxSeenActivities = 4096;
static const NSUInteger PGModelChildReturnCooldownSteps = 64;
static const NSUInteger PGModelDismissedEntryCooldownSteps = 32;
static const NSUInteger PGModelRangeSampleLimit = 3;
static const NSUInteger PGModelMaxNavigationYieldEntries = 512;
static const NSUInteger PGModelExternalExitCooldownSteps = 256;
static const NSUInteger PGModelMaxExternalExitEntries = 256;

void PGLRUDictSet(NSMutableDictionary *dict, NSMutableOrderedSet *order, id key, id value, NSUInteger limit);
void PGLRUSetAdd(NSMutableOrderedSet *orderedSet, id value, NSUInteger limit);
NSString *PGSemanticEdgeCompositeKey(NSString *loopKey, NSString *actionID);
NSString *PGModelStripDigits(NSString *text);
NSString *PGCycleControlTag(NSString *act, PGElementNode *node);
NSString *PGRouteFailureKey(NSString *fromPageKey, NSString *actionID);
NSString *PGPredictedEdgeKey(NSString *fromPageKey, NSString *actionID, NSString *expectedPageKey);
NSString *PGExternalExitKey(NSString *pageKey, NSString *actionID);
PGElementNode * _Nullable PGEnclosingCellForNode(PGElementNode *node, NSArray<PGElementNode *> *cells);
NSString * _Nullable PGFamilyShapeForCell(PGElementNode *node, PGElementNode * _Nullable cell);
NSString * _Nullable PGListRowIdentityForCell(PGElementNode *node, PGElementNode * _Nullable cell, NSArray<PGElementNode *> *flat);

@interface PGModel ()
@property (nonatomic, strong, readwrite) PGGraph *graph;
@property (nonatomic, strong, readwrite) PGOperateSelector *selector;
@property (nonatomic, assign, readwrite) NSInteger decisionCount;
@property (nonatomic, strong, nullable) PGState *previousState;
@property (nonatomic, copy, nullable) NSString *previousActionID;
@property (nonatomic, strong, nullable) PGOperate *latestOperate;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *seenActivities;
@property (nonatomic, strong) PGCycleGuard *cycles;
@property (nonatomic, strong) PGReuseModel *reuse;
@property (nonatomic, strong) NSDate *lastReuseSave;
// Named controls of the screen currently feeding the cycle window.
@property (nonatomic, copy, nullable) NSSet<NSString *> *controlAnchor;
@property (nonatomic, copy, nullable) NSString *controlSignature;
// Cycle keys are control signatures (c:…) when a screen has enough named controls, while graph
// edges are stored under activity:hash. Avoid has to ban actions on the graph keys seen for
// those cycle keys, not on the signature itself.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *graphKeysByCycle;
- (void)noteExplorationNovelty:(NSString *)kind;
- (void)planningEvent:(NSDictionary *)fields;
- (void)saveReuseIfDue;
@end

NS_ASSUME_NONNULL_END

#import "PGModel+Decision.h"
