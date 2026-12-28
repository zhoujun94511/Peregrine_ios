#import "PGExecutionReceipt.h"

@implementation PGExecutionReceipt

- (instancetype)initWithExecutionID:(NSString *)executionID
                injectionAttempted:(BOOL)injectionAttempted
                        finalState:(XCUIApplicationState)finalState
                        finishedAt:(NSTimeInterval)finishedAt
{
    return [self initWithExecutionID:executionID injectionAttempted:injectionAttempted
        finalState:finalState finishedAt:finishedAt bindingRetryable:NO];
}

- (instancetype)initWithExecutionID:(NSString *)executionID
                injectionAttempted:(BOOL)injectionAttempted
                        finalState:(XCUIApplicationState)finalState
                         finishedAt:(NSTimeInterval)finishedAt
                    bindingRetryable:(BOOL)bindingRetryable
{
    self = [super init];
    if(self != nil)
    {
        _executionID = [executionID copy];
        _injectionAttempted = injectionAttempted;
        _finalState = finalState;
        _bindingRetryable = bindingRetryable;
        // Keep the player's execution boundary; constructing/delivering this
        // receipt after a slow final observation must not resample the clock.
        _finishedAt = finishedAt;
    }
    return self;
}

@end
