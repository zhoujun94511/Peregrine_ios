#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN
// Preserves the existing pre-execution attempt budget for pixel-only targets.
// This is an attempt guard, never evidence of semantic no-progress or an App hang.
@interface PGVisualAttemptGuard : NSObject
- (BOOL)shouldBackBeforeOperate:(PGOperate *)operate page:(nullable NSString *)page fingerprint:(uint64_t)fingerprint;
@property (nonatomic, assign, readonly) NSInteger attemptCount;
@end
NS_ASSUME_NONNULL_END
