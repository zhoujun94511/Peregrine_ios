#import <XCTest/XCTest.h>

NS_ASSUME_NONNULL_BEGIN

// Immutable evidence for one player call. An attempted injection does not prove
// delivery or success: its phase may start before the device command is reached.
@interface PGExecutionReceipt : NSObject
@property (nonatomic, copy, readonly) NSString *executionID;
@property (nonatomic, assign, readonly) BOOL injectionAttempted;
@property (nonatomic, assign, readonly) XCUIApplicationState finalState;
// A zero-injection bind failed after one bounded fresh public-query retry.
// This is diagnostic feedback only; it never authorizes a coordinate fallback.
@property (nonatomic, assign, readonly) BOOL bindingRetryable;
// Process uptime at execution completion or denial, before final-state queries
// and diagnostic writes. Their latency cannot extend a source association window.
// An earlier exceptional exit conservatively uses the player call's entry time.
// Independent of action timing's diagnostic clock; not the receipt delivery time.
@property (nonatomic, assign, readonly) NSTimeInterval finishedAt;
- (instancetype)initWithExecutionID:(NSString *)executionID
                injectionAttempted:(BOOL)injectionAttempted
                        finalState:(XCUIApplicationState)finalState
                finishedAt:(NSTimeInterval)finishedAt;
- (instancetype)initWithExecutionID:(NSString *)executionID
                injectionAttempted:(BOOL)injectionAttempted
                        finalState:(XCUIApplicationState)finalState
                         finishedAt:(NSTimeInterval)finishedAt
                    bindingRetryable:(BOOL)bindingRetryable NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
