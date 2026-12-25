#import "PGXCTestIdleBudget.h"
#import <dlfcn.h>
#import <math.h>

@implementation PGXCTestIdleBudget
{
    PGIdleTimeoutGetter _getter;
    PGIdleTimeoutSetter _setter;
}
+ (instancetype)runtimeBudget
{
    // WebDriverAgent uses the same pair around quiescence checks. Resolve
    // once rather than per-step dlsym; unsupported XCTest keeps its own path.
    static PGXCTestIdleBudget *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[self alloc] initWithGetter:(PGIdleTimeoutGetter)dlsym(RTLD_DEFAULT, "_XCTApplicationStateTimeout")
                                       setter:(PGIdleTimeoutSetter)dlsym(RTLD_DEFAULT, "_XCTSetApplicationStateTimeout")];
    });
    return shared;
}
- (instancetype)initWithGetter:(PGIdleTimeoutGetter)getter setter:(PGIdleTimeoutSetter)setter
{
    self=[super init];if(self) {_getter=getter;_setter=setter;}return self;
}
- (NSDictionary *)performWithLimit:(NSTimeInterval)limit block:(void (^)(void))block
{
    NSMutableDictionary *report=[@{@"requested_seconds":@(isfinite(limit) ? limit : 0),
        @"status":@"disabled",@"applied":@NO,@"restored":@YES} mutableCopy];
    if(!isfinite(limit) || limit<0.1 || limit>5 || !_getter || !_setter)
    {
        if(limit!=0) report[@"status"]=!_getter || !_setter ? @"unsupported" : @"invalid_limit";
        block();return report;
    }
    static NSRecursiveLock *lock;static dispatch_once_t once;
    dispatch_once(&once,^{lock=[NSRecursiveLock new];});
    // Briefly wait for short concurrent contention (e.g. UIInterruptionMonitor)
    // instead of immediately running an unbounded XCTest wait.
    if(![lock lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:0.25]]) {report[@"status"]=@"busy";block();return report;}
    __block double previous=0;__block BOOL restore=NO;
    @try
    {
        @try
        {
            previous=_getter();
            if(isfinite(previous) && previous>0)
            {
                report[@"previous_seconds"]=@(previous);
                double desired=MIN(previous,limit);report[@"effective_seconds"]=@(desired);
                if(desired<previous)
                {
                    restore=YES;_setter(desired);
                    BOOL applied=fabs(_getter()-desired)<0.000001;
                    report[@"applied"]=@(applied);report[@"status"]=applied ? @"applied" : @"not_applied";
                    // A changed API must not leave a partially written value.
                    if(!applied) {_setter(previous);restore=NO;report[@"restored"]=@(fabs(_getter()-previous)<0.000001);}
                }
                else report[@"status"]=@"already_bounded";
            }
            else report[@"status"]=@"existing_timeout_not_positive";
        }
        @catch(NSException *exception)
        {
            report[@"status"]=@"configuration_failed";
            if(restore) {@try {_setter(previous);restore=NO;} @catch(NSException *ignored) {}}
        }
        block();
    }
    @finally
    {
        if(restore)
        {
            @try {_setter(previous);report[@"restored"]=@(fabs(_getter()-previous)<0.000001);}
            @catch(NSException *exception) {report[@"restored"]=@NO;}
        }
        [lock unlock];
    }
    return report;
}
@end
