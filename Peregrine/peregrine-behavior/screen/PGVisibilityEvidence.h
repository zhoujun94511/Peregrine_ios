#import "PGElementTree.h"
@class PGOperate;
NS_ASSUME_NONNULL_BEGIN
// Source capability, not rendered visibility. Public snapshot and pixels cannot
// prove occlusion. UIKit may prove source absence, but never positive visibility.
// nil on a node means legacy capability unknown; visible keeps its old meaning.
@interface PGVisibilityEvidence : NSObject
@property (nonatomic, copy, readonly) NSString *basis;
@property (nonatomic, readonly) BOOL knownAbsent;
+ (nullable instancetype)evidenceFromFields:(id)fields;
- (NSDictionary *)fields;
- (BOOL)isValid;
+ (nullable NSString *)denialForNode:(PGElementNode *)node;
// Only a unique exact source association may lend its negative to an action.
// Unknown and nearby nodes do not veto an unrelated coordinate command.
+ (nullable NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes;
+ (NSDictionary *)countsInNodes:(NSArray<PGElementNode *> *)nodes;
@end
NS_ASSUME_NONNULL_END
