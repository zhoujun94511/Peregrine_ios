#import "PGInjectionGuard.h"
#import "PGExecutionPolicy.h"
#import "PGEventLog.h"
#import "PGActionTiming.h"
#import "PGOperate.h"

@implementation PGInjectionGuard
{
    XCUIApplication *_application;
    PGExecutionPolicy *_policy;
    PGActionTiming *_timing;
    PGEventLog *_log;
    NSDictionary *_action;
    BOOL _preparationBudgetExpired;
}
- (BOOL)preparationBudgetExpired { return _preparationBudgetExpired; }
- (BOOL)preparationBudgetAvailable
{
    if(self.preparationLimitMillis <= 0 || _injectionAttempted) return YES;
    if(_preparationBudgetExpired || _timing.wallElapsedMillis >= self.preparationLimitMillis)
    { _preparationBudgetExpired = YES; return NO; }
    return YES;
}
- (BOOL)checkPreparationBudget
{
    if([self preparationBudgetAvailable]) return YES;
    [_log recordEventType:@"action_blocked" fields:@{@"action":_action,
        @"reason":@"binding_preparation_budget", @"scene":_policy.scene ?: @"unknown",
        @"preparation_elapsed_ms":@(_timing.wallElapsedMillis), @"preparation_budget_ms":@(self.preparationLimitMillis)}];
    return NO;
}
- (instancetype)initWithApplication:(XCUIApplication *)application policy:(PGExecutionPolicy *)policy
                            timing:(PGActionTiming *)timing log:(PGEventLog *)log action:(NSDictionary *)action
{
    self = [super init];
    if(self) { _application = application; _policy = policy; _timing = timing; _log = log; _action = [action copy]; }
    return self;
}
- (BOOL)checkOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement
{
    NSString *denial = _policy == nil ? @"missing_execution_policy" :
        [_policy denialForOperate:operate nodes:nodes
            foreground:_application.state == XCUIApplicationStateRunningForeground resolveElement:resolveElement];
    if(denial == nil) return YES;
    [_log recordEventType:@"action_blocked" fields:@{
        @"action": _action,
        @"reason": denial, @"scene": _policy.scene ?: @"unknown"}];
    return NO;
}
- (BOOL)allowsPreparationForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement
{
    [_timing beginPhase:@"read_app_state_prepare"];
    return [self checkOperate:operate nodes:nodes resolveElement:resolveElement];
}
- (BOOL)beginPhase:(NSString *)phase operate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes resolveElement:(BOOL)resolveElement
{
    return [self beginPhase:phase operate:operate nodes:nodes resolveElement:resolveElement preflight:nil];
}
- (BOOL)beginPhase:(NSString *)phase operate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
    resolveElement:(BOOL)resolveElement preflight:(BOOL (^)(void))preflight
{
    // Even diagnostic writes may yield long enough for foreground ownership to
    // change. There must be no observer/log callback after the final state read.
    [_timing beginPhase:@"read_app_state_inject"];
    [_timing beginPhase:phase];
    [_timing resumePhaseWithoutDiagnostic:@"read_app_state_inject"];
    if(![self checkPreparationBudget]) return NO;
    if(preflight != nil && !preflight()) return NO;
    if(![self checkOperate:operate nodes:nodes resolveElement:resolveElement]) return NO;
    // A slow final state read must not turn an expired preparation into input.
    // Only the monotonic clock is read here; no callback occurs on the success path.
    if(![self checkPreparationBudget]) return NO;
    [_timing resumePhaseWithoutDiagnostic:phase];
    _injectionAttempted = YES;
    return YES;
}
@end
