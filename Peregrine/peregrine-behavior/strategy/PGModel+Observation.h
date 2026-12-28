#import "PGModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface PGModel (Observation)
- (void)observePlanningNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
- (void)observeInputWitnesses:(PGExplorationState *)next;
- (void)stageInputWitnessForResult:(NSString *)result next:(PGExplorationState *)next;
- (nullable NSMutableDictionary *)inputRestorationForNodes:(NSArray<PGElementNode *> *)nodes available:(NSSet *)available frontier:(NSSet *)frontier;
- (void)prepareInputRestoration:(NSDictionary *)witness;
- (nullable NSDictionary *)routeIntentForRoute:(NSArray<PGTransition *> *)route available:(NSSet<NSString *> *)available nodes:(NSArray<PGElementNode *> *)nodes;
- (nullable NSDictionary *)closedRouteForIntent:(NSDictionary *)intent;
- (void)noteUnreachableRouteGoal:(NSString *)goalKey;
- (void)noteTraversal:(PGTransition *)edge confirmed:(BOOL)confirmed startedAt:(NSTimeInterval)started executionID:(nullable NSString *)executionID;
@end

NS_ASSUME_NONNULL_END
