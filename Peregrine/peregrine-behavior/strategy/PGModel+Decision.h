#import "PGModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface PGModel (Decision)
- (PGOperate *)observedOperateForNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
@end

NS_ASSUME_NONNULL_END
