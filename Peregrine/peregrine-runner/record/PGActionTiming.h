#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Monotonic timings for one action. Re-entered phases accumulate (for example
// element injection followed by a coordinate fallback). Phase-event write overhead
// is reported separately and excluded from durationMillis. No timeout policy lives here.
@interface PGActionTiming : NSObject
@property (nonatomic, copy, nullable) void (^willBeginPhase)(NSString *phase);
@property (nonatomic, copy, readonly, nullable) NSString *currentPhase;
@property (nonatomic, copy, nullable) NSString *failurePhase;
@property (nonatomic, assign, readonly) NSInteger durationMillis;
// Live monotonic wall time, including diagnostics; a conservative preparation
// budget must not be renewed by logging. This is measurement, not timeout policy.
@property (nonatomic, assign, readonly) NSInteger wallElapsedMillis;
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock;
- (void)beginPhase:(NSString *)phase;
// Restore measurement after a final guard without another diagnostic callback.
// Only use after beginPhase has already emitted that phase's entry event.
- (void)resumePhaseWithoutDiagnostic:(NSString *)phase;
- (void)finish;
- (NSDictionary *)fields;
@end

NS_ASSUME_NONNULL_END
