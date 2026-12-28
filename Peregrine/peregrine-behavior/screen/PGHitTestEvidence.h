#import "PGElementGeometry.h"

NS_ASSUME_NONNULL_BEGIN
@class PGOperate;
// One source read of UIKit hit routing at the source action center. A positive
// result is not visibility, enabled state, ownership or future delivery proof.
@interface PGHitTestEvidence : NSObject
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *point;
@property (nonatomic, readonly) BOOL reachable;
+ (nullable instancetype)evidenceFromFields:(id)fields geometry:(nullable PGElementGeometry *)geometry;
- (BOOL)matchesGeometry:(nullable PGElementGeometry *)geometry;
- (NSDictionary *)fields;
// Only exact source targets or the observed point can reuse a negative result.
+ (nullable NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes;
+ (NSDictionary *)countsInNodes:(NSArray<PGElementNode *> *)nodes;
@end
NS_ASSUME_NONNULL_END
