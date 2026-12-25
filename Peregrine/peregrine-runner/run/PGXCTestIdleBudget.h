#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef double (*PGIdleTimeoutGetter)(void);
typedef int (*PGIdleTimeoutSetter)(double);

// Compatibility adapter for XCTest's process-wide idle timeout. It limits idle
// waits, not arbitrary synchronous RPCs. Call only from the serial input path.
@interface PGXCTestIdleBudget : NSObject
+ (instancetype)runtimeBudget;
// Explicit transport boundary permits missing/changed runtime API tests.
- (instancetype)initWithGetter:(nullable PGIdleTimeoutGetter)getter setter:(nullable PGIdleTimeoutSetter)setter;
// Positive 0.1..5 second limit; 0 leaves XCTest unchanged. Runs block exactly
// once, including unsupported runtimes; always restores an applied timeout.
- (NSDictionary *)performWithLimit:(NSTimeInterval)limit block:(void (^)(void))block;
@end
NS_ASSUME_NONNULL_END
