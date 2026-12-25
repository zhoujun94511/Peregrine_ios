#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN

// Embedded StoreKit review UI may expose Other rather than Alert/Sheet. It is
// still a protected prompt: rating controls must never become form exits.
@interface PGReviewPrompt : NSObject
@property (nonatomic, copy, nullable) void (^eventHandler)(NSDictionary *fields);
- (nullable PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes
                               activity:(nullable NSString *)activity
                          allowsRestart:(BOOL)allowsRestart;
@end

NS_ASSUME_NONNULL_END
