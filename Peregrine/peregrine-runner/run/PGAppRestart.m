#import "PGAppRestart.h"
#import "PGTreeIntegrity.h"

@implementation PGAppRestart
+ (NSString *)restartApplication:(XCUIApplication *)application source:(NSString *)source policy:(PGExecutionPolicy *)policy log:(PGEventLog *)log
{
    return [self restartApplication:application source:source policy:policy log:log beforeInjection:nil];
}
+ (NSString *)restartApplication:(XCUIApplication *)application source:(NSString *)source policy:(PGExecutionPolicy *)policy log:(PGEventLog *)log beforeInjection:(BOOL (^)(void))beforeInjection
{
    BOOL invalidTree=policy.treeIntegrity!=nil && !policy.treeIntegrity.isValid;
    if(policy == nil || !policy.allowsRestart || invalidTree)
    {
        [log recordEventType:@"action_blocked" fields:@{@"action": @{@"type": @"RESTART"},
            @"source": source ?: @"unspecified", @"scene": policy.scene ?: @"unknown",
            @"reason": policy == nil ? @"missing_execution_policy" : (invalidTree ? @"source_tree_invalid" : @"restart_disabled")}];
        return nil;
    }
    NSString *identifier = NSUUID.UUID.UUIDString;
    NSString *origin = source.length > 0 ? source : @"unspecified";
    __block NSTimeInterval injectionStarted = 0;
    void (^record)(NSString *, NSString *) = ^(NSString *phase, NSString *stage) {
        NSMutableDictionary *fields = [@{@"restart_id": identifier, @"source": origin,
            @"phase": phase, @"lifecycle_stage": stage} mutableCopy];
        if(injectionStarted > 0) fields[@"injection_started_uptime"] = @(injectionStarted);
        [log recordEventType:@"app_restart" fields:fields];
    };
    NSString *stage = @"terminate";
    // Diagnostics can fail before any lifecycle API is entered. They must not
    // increment the actual restart counter or authorize an injection afterward.
    record(@"preparing", stage);
    if(beforeInjection != nil && !beforeInjection()) return nil;
    injectionStarted = NSProcessInfo.processInfo.systemUptime;
    @try
    {
        @try { [application terminate]; }
        @finally { record(@"attempt", stage); }
        stage = @"launch";
        [application launch];
        record(@"commands_returned", stage);
    }
    @catch(NSException *exception)
    {
        record(@"execution_failed", stage);
        @throw;
    }
    return identifier;
}
@end
