#import "PGOperatePlayer.h"
#import "PGHitTestEvidence.h"
#import "PGAppRestart.h"
#import "PGActionSafety.h"
#import "PGAppletSession.h"
#import "PGCommandPlayer.h"
#import "PGElementQuery.h"
#import "PGTargetBinding.h"
#import "PGSnapshotTree.h"
#import "PGActionTiming.h"
#import "PGObservationTrace.h"
#import "PGStepScreen.h"
#import "PGInjectionGuard.h"
#import "PGInputReadiness.h"
#import "PGVisibilityEvidence.h"
#import "PGXCTestIdleBudget.h"
#import "PGTargetReadiness.h"
#import <math.h>

static BOOL PGBackWindowValid(CGRect frame)
{
    return isfinite(frame.origin.x) && isfinite(frame.origin.y) &&
        isfinite(frame.size.width) && isfinite(frame.size.height) &&
        frame.size.width > 4 && frame.size.height > 4;
}

// Only the rare geometry fallback pays for a fresh whole-tree read. Preserve
// multiplicity and protection-relevant attributes; changed context returns to
// the normal Gate pipeline instead of treating this tree as exploration input.
static NSDictionary *PGInteriorContext(NSArray<PGElementNode *> *nodes)
{
    NSArray *flat = [PGElementNode flattenedNodes:nodes];
    if(flat.count == 0 || flat.count > 200) return nil;
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    for(PGElementNode *node in flat)
    {
        NSArray *fields = @[node.type ?: @"", node.identifier ?: @"", node.label ?: @"", node.value ?: @"",
            node.controller ?: @"", node.enabled ?: NSNull.null,
            node.ownership.fields[@"path"] ?: NSNull.null, node.ownership.fields[@"ownerPath"] ?: NSNull.null,
            @[@(node.rect.left), @(node.rect.top), @(node.rect.width), @(node.rect.height)],
            @(node.visible), @(node.clickable), @(node.interactive), @(node.scrollable), @(node.sheet)];
        NSData *data = [NSJSONSerialization dataWithJSONObject:fields options:0 error:NULL];
        if(data == nil) return nil;
        NSString *key = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        counts[key] = @([counts[key] unsignedIntegerValue] + 1);
    }
    return [counts copy];
}

static NSString * PGPlayerAppStateName(XCUIApplicationState state)
{
    switch(state)
    {
        case XCUIApplicationStateNotRunning: return @"not_running";
        case XCUIApplicationStateRunningBackgroundSuspended: return @"background_suspended";
        case XCUIApplicationStateRunningBackground: return @"background";
        case XCUIApplicationStateRunningForeground: return @"running";
        default: return @"unknown";
    }
}

static NSString * PGPlayerTarget(PGOperate *operate)
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if(operate.queryIdentifier.length > 0)
    {
        [parts addObject:[NSString stringWithFormat:@"id=%@", operate.queryIdentifier]];
    }
    NSString *text = operate.queryText.length > 0 ? operate.queryText : operate.text;
    if(text.length > 0)
    {
        [parts addObject:[NSString stringWithFormat:@"\"%@\"", text.length > 40 ? [text substringToIndex:40] : text]];
    }
    if(operate.name.length > 0)
    {
        [parts addObject:operate.name];
    }
    PGElementRect rect = operate.rect;
    if(rect.width > 0 && rect.height > 0)
    {
        [parts addObject:[NSString stringWithFormat:@"(%ld,%ld %ldx%ld)", (long)rect.left, (long)rect.top, (long)rect.width, (long)rect.height]];
    }
    return [parts componentsJoinedByString:@" "];
}

static NSString *PGOperateResultName(PGOperateResult result)
{
    switch(result)
    {
        case PGOperateResultSuccess: return @"success";
        case PGOperateResultTargetNotFound: return @"target_not_found";
        case PGOperateResultExecutionFailed: return @"execution_failed";
        case PGOperateResultSkipped: return @"skipped";
    }
    return @"execution_failed";
}

@implementation PGOperatePlayer
+ (PGXCTestIdleBudget *)idleBudget
{
    return [PGXCTestIdleBudget runtimeBudget];
}

+ (PGActionTiming *)actionTiming
{
    return [[PGActionTiming alloc] init];
}

+ (PGInputReadiness *)inputReadiness
{
    return [PGInputReadiness new];
}

+ (PGOperateResult)traceOperate:(PGOperate *)operate
               nodes:(NSArray<PGElementNode *> *)nodes
               inApp:(XCUIApplication *)application
               cases:(PGCaseSchedule *)cases
                 log:(PGEventLog *)log
       timeoutMillis:(NSInteger)timeoutMillis
     resolveElement:(BOOL)resolveElement
              screen:(CGSize)screen
              policy:(PGExecutionPolicy *)policy
{
    return [self traceOperate:operate nodes:nodes inApp:application cases:cases log:log
               timeoutMillis:timeoutMillis resolveElement:resolveElement screen:screen policy:policy receipt:NULL];
}

+ (PGOperateResult)traceOperate:(PGOperate *)operate
               nodes:(NSArray<PGElementNode *> *)nodes
               inApp:(XCUIApplication *)application
               cases:(PGCaseSchedule *)cases
                 log:(PGEventLog *)log
       timeoutMillis:(NSInteger)timeoutMillis
     resolveElement:(BOOL)resolveElement
              screen:(CGSize)screen
              policy:(PGExecutionPolicy *)policy
             receipt:(PGExecutionReceipt * _Nullable __autoreleasing * _Nullable)receipt
{
    if(receipt) *receipt = nil;
    // Fall back to entry time if an exception prevents reaching the execution
    // boundary. Final observation and diagnostic latency must never renew it.
    NSTimeInterval completedAt = NSProcessInfo.processInfo.systemUptime;
    NSString *executionID = NSUUID.UUID.UUIDString;
    PGInjectionGuard *injection = nil;
    XCUIApplicationState endState = XCUIApplicationStateUnknown;
    BOOL bindingRetryable = NO;
    @try
    {
        NSString *act = operate.act ?: @"";
        NSString *traceID = log.observationTrace ? executionID : nil;
        if(traceID)
        {
            PGStepScreen *input = [PGStepScreen new];
            input.nodes = nodes; input.screenSize = screen; input.source = @"execution_request";
            input.treeIntegrity = policy.treeIntegrity;
            [log traceKind:@"execution_input" payload:@{@"execution_id": traceID,
                @"operate": [PGObservationTrace fieldsForOperate:operate], @"frame": [PGObservationTrace frameForScreen:input],
                @"scene": policy.scene ?: @"unknown", @"protected": @(policy.protectedScene),
                @"allows_restart": @(policy.allowsRestart), @"resolve_element": @(resolveElement), @"timeout_ms": @(timeoutMillis)}];
        }
        NSDictionary *identity = @{
            @"type": act, @"target": PGPlayerTarget(operate),
            @"action_id": operate.actionID ?: @"", @"state_id": operate.stateID ?: @""
        };
        XCUIApplicationState startState = XCUIApplicationStateUnknown;
        BOOL initialStateFailed = NO;
        @try
        {
            startState = application.state;
        }
        @catch(NSException *exception)
        {
            completedAt = NSProcessInfo.processInfo.systemUptime;
            initialStateFailed = YES;
            NSLog(@"action initial state query failed: %@", exception.reason);
        }
        NSMutableDictionary *startFields = [@{
            @"execution_id": executionID,
            @"action": identity,
            @"scene": policy.scene ?: @"unknown",
            @"app_state": PGPlayerAppStateName(startState)
        } mutableCopy];
        if(operate.recoverySource.length) startFields[@"recovery_source"] = operate.recoverySource;
        [log recordEventType:@"action_start" fields:startFields];
        PGActionTiming *timing = [self actionTiming];
        timing.willBeginPhase = ^(NSString *phase) {
            [log recordEventType:@"action_phase" fields:@{@"action": identity, @"phase": phase,@"execution_id":executionID}];
        };
        injection = [[PGInjectionGuard alloc] initWithApplication:application policy:policy timing:timing log:log action:identity];
        if(resolveElement && [@[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS", @"TYPE"] containsObject:act.uppercaseString] &&
           [PGElementQuery requiresBindingForOperate:operate inNodes:nodes])
            injection.preparationLimitMillis = MAX(1, (timeoutMillis > 0 ? timeoutMillis : 8000) / 2);
        operate.restartID = nil;
        __block PGOperateResult operateResult = PGOperateResultExecutionFailed;
        if(initialStateFailed)
        {
            timing.failurePhase = @"read_app_state_start";
        }
        else
        {
            NSString *denial = policy == nil ? @"missing_execution_policy" : [policy denialForOperate:operate nodes:nodes foreground:startState == XCUIApplicationStateRunningForeground resolveElement:resolveElement];
            if(denial != nil)
            {
                operateResult = PGOperateResultSkipped;
                completedAt = NSProcessInfo.processInfo.systemUptime;
                [log recordEventType:@"action_blocked" fields:@{@"action": identity, @"reason": denial, @"scene": policy.scene ?: @"unknown"}];
            }
            else
            {
                // Plain SWIPE (the cover-dismiss gesture) must be idle-bounded too: on a covered/unreadable
                // foreground an unbounded pressForDuration:thenDragToCoordinate: blocked >3 min and tripped the
                // host pulse watchdog (runs 163116 / 182102 / 170120).
                BOOL ordinaryInput=!policy.protectedScene && [policy.scene isEqual:@"ordinary"] &&
                    startState==XCUIApplicationStateRunningForeground &&
                    [@[@"CLICK",@"CLICK_ID",@"CLICK_TEXT",@"DOUBLE_TAP",@"LONG_PRESS",@"TYPE",@"DRAG",@"SWIPE",@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT",@"PINCH_IN",@"PINCH_OUT",@"BACK",@"FORCE_BACK"] containsObject:act.uppercaseString];
                BOOL protectedInput=policy.protectedScene &&
                    startState==XCUIApplicationStateRunningForeground &&
                    [@[@"CLICK",@"CLICK_ID",@"CLICK_TEXT",@"DOUBLE_TAP",@"LONG_PRESS",@"TYPE",@"DRAG",@"SWIPE",@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT",@"BACK",@"FORCE_BACK"] containsObject:act.uppercaseString];
                NSTimeInterval idleLimit=ordinaryInput ? policy.ordinaryIdleWaitLimit : (protectedInput ? policy.protectedIdleWaitLimit : 0);
                if(idleLimit>0)
                {
                    // No gate/ownership/readiness shortcut. XCTest's own input
                    // path runs once, with a scoped idle wait and exact restore.
                    __block BOOL retry=bindingRetryable;
                    NSDictionary *wait=[[self idleBudget] performWithLimit:idleLimit block:^{
                        operateResult=[self performOperate:operate nodes:nodes inApp:application resolveElement:resolveElement screen:screen timing:timing policy:policy log:log executionID:executionID injection:injection bindingRetryable:&retry];
                    }];
                    bindingRetryable=retry;
                    NSMutableDictionary *fields=[wait mutableCopy];fields[@"execution_id"]=executionID;
                    [log recordEventType:@"execution_idle_budget" fields:fields];
                }
                else operateResult = [self performOperate:operate nodes:nodes inApp:application resolveElement:resolveElement screen:screen timing:timing policy:policy log:log executionID:executionID injection:injection bindingRetryable:&bindingRetryable];
                completedAt = NSProcessInfo.processInfo.systemUptime;
            }
        }
        [policy finishOperate:operate];
        [timing beginPhase:@"read_app_state"];
        @try
        {
            endState = application.state;
        }
        @catch(NSException *exception)
        {
            // Keep the first unresolved execution failure when the status read also fails.
            if(timing.failurePhase.length == 0) timing.failurePhase = @"read_app_state";
            operateResult = PGOperateResultExecutionFailed;
            NSLog(@"action final state query failed: %@", exception.reason);
        }
        [timing finish];
        NSInteger durationMillis = timing.durationMillis;
        BOOL intentional = [act caseInsensitiveCompare:@"RESTART"] == NSOrderedSame;
        NSString *result = intentional && operateResult == PGOperateResultSuccess ? @"intentional" : PGOperateResultName(operateResult);
        if(operateResult == PGOperateResultSuccess && endState != XCUIApplicationStateRunningForeground)
        {
            result = intentional ? @"intentional_not_foreground" : @"app_not_foreground";
        }
        NSMutableDictionary *action = [identity mutableCopy];
        action[@"duration_ms"] = @(durationMillis);
        NSDictionary *fields = @{@"action": action, @"app_state": PGPlayerAppStateName(endState),
                                 @"execution_id": executionID, @"injection_attempted": injection.injectionAttempted ? @YES : @NO,
                                 @"result": result, @"scene": policy.scene ?: @"unknown", @"timing": [timing fields]};
        [log recordEventType:@"action_end" fields:fields];
        if(traceID) [log traceKind:@"execution_result" payload:@{@"execution_id": traceID,
            @"result": @(operateResult), @"result_name": result, @"operate": [PGObservationTrace fieldsForOperate:operate]}];
        if(timeoutMillis > 0 && durationMillis > timeoutMillis)
        {
            NSMutableDictionary *timeoutFields = [fields mutableCopy];
            timeoutFields[@"timeout_ms"] = @(timeoutMillis);
            timeoutFields[@"latency_class"] = @"over_budget";
            [log recordEventType:@"action_timeout" fields:timeoutFields];
        }
        if(operateResult != PGOperateResultSuccess && operateResult != PGOperateResultSkipped)
        {
            [cases noteStepFailed];
        }
        return operateResult;
    }
    @finally
    {
        // Always replace the caller's previous receipt, including exceptional
        // exits. Preserve the execution boundary captured before final state
        // reads and diagnostic writes, regardless of their latency.
        if(receipt) *receipt = [[PGExecutionReceipt alloc] initWithExecutionID:executionID
            injectionAttempted:injection.injectionAttempted finalState:endState finishedAt:completedAt
            bindingRetryable:bindingRetryable];
    }
}

// Screenshot blocks carry no id or text, so CLICK_ID / CLICK_TEXT look the control up in a snapshot.
+ (NSArray<PGElementNode *> *)snapshotNodesInApplication:(XCUIApplication *)application timing:(PGActionTiming *)timing log:(PGEventLog *)log executionID:(NSString *)traceID
{
    BOOL outside = NO;
    NSArray<PGElementNode *> *nodes = nil;
    PGStepSnapshot *snapshot = log.observationTrace ? [PGStepSnapshot new] : nil;
    NSTimeInterval started = snapshot ? [log currentUptime] : 0;
    @try
    {
        nodes = [PGSnapshotTree nodesFromApplication:application pageName:nil outsideApp:&outside];
        snapshot.nodes = nodes;
    }
    @catch(NSException *exception)
    {
        timing.failurePhase = timing.currentPhase;
        snapshot.failure = exception.reason ?: exception.name;
        snapshot.nodes = @[];
        NSLog(@"query snapshot failed %@", exception.reason ?: exception.name);
        return @[];
    }
    @finally
    {
        if(snapshot)
        {
            snapshot.outside = outside;
            snapshot.elapsedMillis = (NSInteger)(([log currentUptime] - started) * 1000.0);
            [log traceKind:@"execution_snapshot" payload:@{@"execution_id": traceID ?: @"",
                @"snapshot": [PGObservationTrace fieldsForSnapshot:snapshot]}];
        }
    }
    return outside ? @[] : (nodes ?: @[]);
}

+ (BOOL)mayInjectPoint:(CGPoint)point operate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes policy:(PGExecutionPolicy *)policy log:(PGEventLog *)log
{
    NSString *denial = [PGActionSafety denialForInjectionPoint:point nodes:nodes];
    if(denial == nil && [operate.act caseInsensitiveCompare:@"TYPE"] == NSOrderedSame)
        denial = [PGInputReadiness denialForFocusPoint:point operate:operate nodes:nodes];
    if(denial == nil) return YES;
    [log recordEventType:@"action_blocked" fields:@{
        @"action": @{@"type": operate.act ?: @"", @"target": PGPlayerTarget(operate), @"action_id": operate.actionID ?: @"", @"state_id": operate.stateID ?: @""},
        @"reason": denial, @"scene": policy.scene ?: @"unknown", @"injection_point": @[@(point.x), @(point.y)]}];
    return NO;
}

// Exploration needs a bounded recovery path for dynamic accessibility trees.
// This is narrower than ordinary coordinate execution: it only covers a known
// XCTest snapshot transport miss or a unique bounded geometry move, and it
// never applies to protected, destructive, disabled, hidden, blocked,
// ambiguous, or non-point actions.
static BOOL PGMayRecoverFromKnownSnapshotTransport(PGOperate *operate, PGElementNode *source,
                                                    PGTargetBinding *binding, NSArray<PGElementNode *> *nodes,
                                                    PGExecutionPolicy *policy, CGRect *outFrame,
                                                    NSString **outReason, NSString **outSource)
{
    if(outFrame != NULL) *outFrame = CGRectZero;
    if(outReason != NULL) *outReason = nil;
    if(outSource != NULL) *outSource = nil;
    if(operate == nil || source == nil || binding == nil || policy == nil) return NO;
    if(policy.protectedScene || ![policy.scene isEqual:@"ordinary"]) return NO;
    NSString *act = operate.act.uppercaseString ?: @"";
    if(![@[ @"CLICK", @"DOUBLE_TAP", @"LONG_PRESS" ] containsObject:act]) return NO;
    if(![PGTargetBinding supportsNode:source] || !source.visible ||
       (source.enabled != nil && !source.enabled.boolValue)) return NO;
    if([PGVisibilityEvidence denialForNode:source] != nil) return NO;
    if([PGHitTestEvidence denialForOperate:operate nodes:nodes] != nil) return NO;
    CGRect frame = CGRectZero;
    NSString *reason = nil;
    NSString *sourceName = nil;
    if(binding.retryableSnapshotFailure && [binding.reason isEqual:@"snapshot_unavailable"])
    {
        PGElementRect rect = source.rect;
        frame = CGRectMake(rect.left, rect.top, rect.width, rect.height);
        reason = @"known_snapshot_transport";
        sourceName = @"observation_center";
    }
    else if(binding.coordinateRecoveryAvailable && source.geometry == nil &&
            [binding.coordinateRecoveryReason isEqual:@"geometry_changed"])
    {
        frame = binding.coordinateRecoveryFrame;
        reason = @"fresh_geometry";
        sourceName = @"fresh_binding_frame";
    }
    else return NO;
    if(!isfinite(frame.origin.x) || !isfinite(frame.origin.y) || !isfinite(frame.size.width) ||
       !isfinite(frame.size.height) || frame.size.width <= 0 || frame.size.height <= 0) return NO;
    CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    if([PGActionSafety denialForInjectionPoint:center nodes:nodes] != nil) return NO;
    // The binder has already bounded the live candidate set. An empty set is
    // disappearance; a bounded non-empty set is required for either guarded
    // recovery path.
    if(binding.candidateCount == 0 || binding.candidateCount > 24) return NO;
    if(outFrame != NULL) *outFrame = frame;
    if(outReason != NULL) *outReason = reason;
    if(outSource != NULL) *outSource = sourceName;
    return YES;
}

+ (PGOperateResult)typeText:(NSString *)text operate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes inApplication:(XCUIApplication *)application resolveElement:(BOOL)resolveElement timing:(PGActionTiming *)timing injection:(PGInjectionGuard *)injection log:(PGEventLog *)log executionID:(NSString *)executionID
{
    if(![injection allowsPreparationForOperate:operate nodes:nodes resolveElement:resolveElement]) return PGOperateResultSkipped;
    [timing beginPhase:@"keyboard_query"];
    if(text.length == 0 && !operate.clearOnly)
    {
        return PGOperateResultExecutionFailed;
    }
    PGInputReadiness *input = [self inputReadiness];
    PGInputReadinessResult readiness = [input prepareInApplication:application operate:operate nodes:nodes
        resolveElement:resolveElement injection:injection timing:timing log:log executionID:executionID];
    if(readiness == PGInputReadinessUnavailable) return PGOperateResultExecutionFailed;
    if(readiness == PGInputReadinessCancelled) return PGOperateResultSkipped;
    if(![injection beginPhase:@"inject_text" operate:operate nodes:nodes resolveElement:resolveElement]) return PGOperateResultSkipped;
    if([input hasExpired])
    {
        [log recordEventType:@"input_readiness_cancelled" fields:@{@"execution_id": executionID ?: @"", @"reason": @"wait_budget"}];
        return PGOperateResultSkipped;
    }
    if(text.length > 0)
    {
        [application typeText:text];
    }
    return PGOperateResultSuccess;
}

+ (PGOperateResult)performOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes inApp:(XCUIApplication *)application resolveElement:(BOOL)resolveElement screen:(CGSize)screen timing:(PGActionTiming *)timing policy:(PGExecutionPolicy *)policy log:(PGEventLog *)log executionID:(NSString *)traceID injection:(PGInjectionGuard *)injection bindingRetryable:(BOOL *)bindingRetryable
{
    @try
    {
        PGOperateResult result = [self performOperateBody:operate nodes:nodes inApp:application resolveElement:resolveElement screen:screen timing:timing policy:policy log:log executionID:traceID injection:injection bindingRetryable:bindingRetryable];
        if(result != PGOperateResultSuccess && result != PGOperateResultSkipped && timing.failurePhase.length == 0)
        {
            timing.failurePhase = timing.currentPhase;
        }
        return result;
    }
    @catch(NSException *exception)
    {
        NSLog(@"operate %@ failed: %@", operate.act, exception.reason);
        timing.failurePhase = timing.currentPhase;
        return PGOperateResultExecutionFailed;
    }
}

+ (PGOperateResult)performOperateBody:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes inApp:(XCUIApplication *)application resolveElement:(BOOL)resolveElement screen:(CGSize)screen timing:(PGActionTiming *)timing policy:(PGExecutionPolicy *)policy log:(PGEventLog *)log executionID:(NSString *)traceID injection:(PGInjectionGuard *)injection bindingRetryable:(BOOL *)bindingRetryable
{
    if([operate.act caseInsensitiveCompare:@"SCHEMA"] == NSOrderedSame)
    {
        [timing beginPhase:@"prepare_url"];
        NSString *schema = operate.name.length > 0 ? operate.name : operate.text;
        NSURL *url = [PGAppletSession openableURLFromSchema:schema];
        if(url.scheme.length == 0) return PGOperateResultExecutionFailed;
        if(@available(iOS 16.4, *))
        {
            if(![injection beginPhase:@"open_url" operate:operate nodes:nodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [application openURL:url];
            return PGOperateResultSuccess;
        }
        return PGOperateResultExecutionFailed;
    }
    NSString *act = operate.act.uppercaseString ?: @"";
    [timing beginPhase:@"resolve_nodes"];
    BOOL pointAction = [act isEqualToString:@"CLICK"] || [act isEqualToString:@"LONG_PRESS"] || [act isEqualToString:@"TYPE"] || [act isEqualToString:@"DOUBLE_TAP"];
    PGElementNode *matched = resolveElement && pointAction ? [PGElementQuery nodeForOperate:operate inNodes:nodes] : nil;
    BOOL bindingRequired = resolveElement && pointAction && [PGElementQuery requiresBindingForOperate:operate inNodes:nodes];
    BOOL interior = operate.preparedTapOffset != nil;
    NSDictionary *preparedContext = interior ? PGInteriorContext(nodes) : nil;
    NSDictionary *preparedOperation = interior ? [PGObservationTrace fieldsForOperate:operate] : nil;
    if(interior && (!bindingRequired || !operate.exactTarget || ![act isEqual:@"CLICK"] ||
                    policy.protectedScene || ![policy.scene isEqual:@"ordinary"]))
        return PGOperateResultSkipped;
    if(bindingRequired)
    {
        [timing beginPhase:@"resolve_element"];
        PGTargetBinding *binding = [PGTargetBinding bindNode:matched inApplication:application withinBudget:^BOOL {
            return [injection preparationBudgetAvailable];
        }];
        NSMutableDictionary *fields = [@{@"result": binding.element != nil ? @"verified" : @"rejected",
            @"reason": binding.reason, @"candidates": @(binding.candidateCount),
            @"visibility": @"unverified", @"action_id": operate.actionID ?: @""} mutableCopy];
        [fields addEntriesFromDictionary:binding.diagnosticFields];
        fields[@"preparation_budget_ms"] = @(injection.preparationLimitMillis);
        fields[@"preparation_elapsed_ms"] = @(timing.wallElapsedMillis);
        fields[@"source_hit_test"] = matched.hitTest == nil ? @"unknown" :
            (![matched.hitTest isKindOfClass:PGHitTestEvidence.class] || ![matched.hitTest matchesGeometry:matched.geometry] ?
                @"invalid" : (matched.hitTest.reachable ? @"target" : @"blocked"));
        if(traceID) fields[@"execution_id"] = traceID;
        [log recordEventType:@"target_binding" fields:fields];
        BOOL coordinateFallback = NO;
        CGRect frame = binding.frame;
        NSString *coordinateFallbackReason = nil;
        NSString *coordinateFallbackSource = nil;
        if(binding.element == nil)
        {
            // An interior point requires a real current binding. Transport or
            // geometry recovery cannot turn an unbound point into permission.
            if(interior) return PGOperateResultTargetNotFound;
            if(bindingRetryable != NULL) *bindingRetryable = binding.retryableSnapshotFailure;
            CGRect recoveryFrame = CGRectZero;
            if(PGMayRecoverFromKnownSnapshotTransport(operate, matched, binding, nodes, policy,
                                                       &recoveryFrame, &coordinateFallbackReason,
                                                       &coordinateFallbackSource))
            {
                coordinateFallback = YES;
                if(bindingRetryable != NULL) *bindingRetryable = NO;
                frame = recoveryFrame;
            }
            else if([binding.reason isEqual:@"query_failed"])
            {
                timing.failurePhase = timing.currentPhase;
                return PGOperateResultExecutionFailed;
            }
            else return PGOperateResultTargetNotFound;
        }
        // Use the verified snapshot frame. isHittable can record an XCTest
        // activation-point failure that @try cannot clear. An injection error
        // also does not prove non-delivery: never retry it at an old coordinate.
        if(![injection checkPreparationBudget]) return PGOperateResultTargetNotFound;
        CGPoint point = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        NSDictionary *interiorContext = nil;
        if(interior)
        {
            NSArray *offset = [PGTargetReadiness interiorOffsetForTarget:matched frame:frame nodes:nodes];
            interiorContext = preparedContext;
            if(offset == nil || ![offset isEqual:operate.preparedTapOffset] || interiorContext == nil ||
               !isfinite(screen.width) || !isfinite(screen.height) || screen.width <= 0 || screen.height <= 0 ||
               !CGRectContainsRect(CGRectMake(0, 0, screen.width, screen.height), frame))
                return PGOperateResultTargetNotFound;
            point = CGPointMake(frame.origin.x + frame.size.width * [offset[0] doubleValue],
                                frame.origin.y + frame.size.height * [offset[1] doubleValue]);
            [log recordEventType:@"interior_point" fields:@{@"execution_id":traceID ?: @"",
                @"phase":@"prepared", @"offset":offset, @"point":@[@(point.x),@(point.y)],
                @"basis":@"geometry_only", @"actual_receiver_known":@NO}];
        }
        [timing beginPhase:@"coordinate_setup"];
        if(![injection checkPreparationBudget]) return PGOperateResultTargetNotFound;
        XCUICoordinate *origin = [application coordinateWithNormalizedOffset:CGVectorMake(0, 0)];
        if(![injection checkPreparationBudget]) return PGOperateResultTargetNotFound;
        XCUICoordinate *center = [origin coordinateWithOffset:CGVectorMake(point.x, point.y)];
        if(![injection checkPreparationBudget]) return PGOperateResultTargetNotFound;
        if(![self mayInjectPoint:point operate:operate nodes:nodes policy:policy log:log]) return PGOperateResultSkipped;
        BOOL (^preflight)(void) = interior ? ^BOOL {
            [log recordEventType:@"interior_point" fields:@{@"execution_id":traceID ?: @"", @"phase":@"revalidate",
                @"offset":operate.preparedTapOffset, @"point":@[@(point.x),@(point.y)], @"actual_receiver_known":@NO}];
            NSArray *fresh = [self snapshotNodesInApplication:application timing:timing log:log executionID:traceID];
            PGElementNode *freshTarget = [PGElementQuery nodeForOperate:operate inNodes:fresh];
            CGRect freshFrame = freshTarget == nil ? CGRectZero : CGRectMake(freshTarget.rect.left, freshTarget.rect.top,
                freshTarget.rect.width, freshTarget.rect.height);
            NSArray *offset = freshTarget == nil ? nil :
                [PGTargetReadiness interiorOffsetForTarget:freshTarget frame:freshFrame nodes:fresh];
            BOOL valid = [interiorContext isEqual:PGInteriorContext(fresh)] &&
                [preparedOperation isEqual:[PGObservationTrace fieldsForOperate:operate]] &&
                offset != nil && [offset isEqual:operate.preparedTapOffset] &&
                fabs(frame.origin.x-freshFrame.origin.x)<=3 && fabs(frame.origin.y-freshFrame.origin.y)<=3 &&
                fabs(frame.size.width-freshFrame.size.width)<=3 && fabs(frame.size.height-freshFrame.size.height)<=3 &&
                CGRectContainsPoint(CGRectInset(freshFrame,4,4),point) &&
                [PGActionSafety denialForInjectionPoint:point nodes:fresh] == nil;
            CGRect window = application.frame;
            valid = valid && PGBackWindowValid(window) && CGRectContainsRect(window, freshFrame);
            if(!valid) [log recordEventType:@"interior_point" fields:@{@"execution_id":traceID ?: @"",
                @"phase":@"cancelled", @"reason":@"context_changed", @"actual_receiver_known":@NO}];
            return valid;
        } : nil;
        if(![injection beginPhase:@"inject_gesture" operate:operate nodes:nodes resolveElement:resolveElement preflight:preflight])
            return injection.preparationBudgetExpired ? PGOperateResultTargetNotFound : PGOperateResultSkipped;
        if(coordinateFallback)
        {
            [log recordEventType:@"coordinate_fallback" fields:@{
                @"reason": coordinateFallbackReason ?: @"", @"source": coordinateFallbackSource ?: @"",
                @"binding_reason": binding.reason ?: @"", @"candidate_count": @(binding.candidateCount),
                @"point": @[@(CGRectGetMidX(frame)), @(CGRectGetMidY(frame))],
                @"action_id": operate.actionID ?: @"", @"scene": policy.scene ?: @"ordinary"}];
        }
        if([act isEqualToString:@"TYPE"])
        {
            [center tap];
            NSString *text = operate.clearOnly ? @"" : (operate.text.length > 0 ? operate.text : @"peregrine");
            NSString *fieldType = (matched.type.length > 0 ? matched.type : (operate.sourceNodeType ?: @"")).lowercaseString;
            if(!operate.clearOnly && text.length > 0 && [fieldType containsString:@"search"] && ![text hasSuffix:@"\n"])
            {
                text = [text stringByAppendingString:@"\n"];
            }
            return [self typeText:text operate:operate nodes:nodes inApplication:application resolveElement:resolveElement timing:timing injection:injection log:log executionID:traceID];
        }
        else if([act isEqualToString:@"LONG_PRESS"])
        {
            NSTimeInterval duration = operate.waitTime > 0 ? operate.waitTime / 1000.0 : 1.0;
            [center pressForDuration:duration];
        }
        else if([act isEqualToString:@"DOUBLE_TAP"]) [center doubleTap];
        else [center tap];
        if(interior) [log recordEventType:@"interior_point" fields:@{@"execution_id":traceID ?: @"",
            @"phase":@"returned", @"offset":operate.preparedTapOffset, @"point":@[@(point.x),@(point.y)],
            @"basis":@"geometry_only", @"actual_receiver_known":@NO}];
        NSLog(@"element %@ %@", act, matched.identifier.length > 0 ? matched.identifier : (matched.label ?: @""));
        return PGOperateResultSuccess;
    }
    NSArray<PGElementNode *> *queryNodes = nodes;
    if(!resolveElement && (operate.queryIdentifier.length > 0 || operate.queryText.length > 0))
    {
        [timing beginPhase:@"resolve_snapshot"];
        queryNodes = [self snapshotNodesInApplication:application timing:timing log:log executionID:traceID];
    }
    [timing beginPhase:@"build_gesture"];
    PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:queryNodes screen:screen protectedScene:policy.protectedScene];
    if(gesture.unresolved)
    {
        NSLog(@"operate %@ target not found id %@ text %@", operate.act, operate.queryIdentifier ?: @"", operate.queryText ?: @"");
        return PGOperateResultTargetNotFound;
    }
    if(gesture.kind == PGGestureKindNone) return PGOperateResultSkipped;
    BOOL taps = gesture.kind == PGGestureKindTap || gesture.kind == PGGestureKindDoubleTap || (gesture.kind == PGGestureKindType && gesture.start.width > 0);
    if(taps && ![self mayInjectPoint:CGPointMake(gesture.start.left, gesture.start.top) operate:operate nodes:queryNodes policy:policy log:log]) return PGOperateResultSkipped;
    if(gesture.kind == PGGestureKindBack || gesture.kind == PGGestureKindForceBack)
    {
        [timing beginPhase:@"prepare_back_gesture"];
        // Use the live logical window, not the capture's possibly pre-rotation
        // dimensions. Normalized coordinates also preserve a window's origin.
        CGRect window = application.frame;
        NSDictionary *identity = @{@"execution_id": traceID ?: @"", @"action": operate.act ?: @""};
        if(!PGBackWindowValid(window))
        {
            NSMutableDictionary *fields=[identity mutableCopy];
            [fields addEntriesFromDictionary:@{@"phase":@"rejected", @"reason":@"invalid_window"}];
            [log recordEventType:@"back_gesture" fields:fields];
            return PGOperateResultSkipped;
        }
        CGFloat startX = MIN(0.01, 2.0 / window.size.width);
        CGFloat endX = gesture.kind == PGGestureKindForceBack ? 0.85 : 0.65;
        XCUICoordinate *start = [application coordinateWithNormalizedOffset:CGVectorMake(startX, 0.5)];
        XCUICoordinate *end = [application coordinateWithNormalizedOffset:CGVectorMake(endX, 0.5)];
        NSMutableDictionary *fields=[identity mutableCopy];
        [fields addEntriesFromDictionary:@{@"phase":@"prepared", @"geometry_basis":@"current_app_window",
            @"window":@[@(window.origin.x),@(window.origin.y),@(window.size.width),@(window.size.height)],
            @"normalized_start":@[@(startX),@0.5], @"normalized_end":@[@(endX),@0.5],
            @"distance_ratio":@(endX-startX), @"velocity_profile":@"fast", @"press_seconds":@0.05,
            @"hold_seconds":@0, @"direction_basis":@"legacy_left_edge_unverified",
            @"capture_size_matches":@(isfinite(screen.width) && isfinite(screen.height) &&
                fabs(screen.width-window.size.width)<0.5 && fabs(screen.height-window.size.height)<0.5)}];
        [log recordEventType:@"back_gesture" fields:fields];
        __block BOOL windowStable = YES;
        BOOL admitted = [injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes
            resolveElement:resolveElement preflight:^BOOL {
                CGRect current = application.frame;
                windowStable = PGBackWindowValid(current) && CGRectEqualToRect(current, window);
                return windowStable;
            }];
        if(!admitted)
        {
            if(!windowStable)
            {
                [fields addEntriesFromDictionary:@{@"phase":@"rejected", @"reason":@"window_changed"}];
                [log recordEventType:@"back_gesture" fields:fields];
            }
            return PGOperateResultSkipped;
        }
        [start pressForDuration:0.05 thenDragToCoordinate:end withVelocity:XCUIGestureVelocityFast thenHoldForDuration:0];
        fields[@"phase"] = @"command_returned";
        [log recordEventType:@"back_gesture" fields:fields];
        return PGOperateResultSuccess; // Page exit still requires the RecoveryProbe.
    }
    [timing beginPhase:@"coordinate_setup"];
    XCUICoordinate *origin = [application coordinateWithNormalizedOffset:CGVectorMake(0, 0)];
    switch(gesture.kind)
    {
        case PGGestureKindTap: {
            XCUICoordinate *point = [origin coordinateWithOffset:CGVectorMake(gesture.start.left, gesture.start.top)];
            if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            if(gesture.duration >= 0.4)
            {
                [point pressForDuration:gesture.duration];
            }
            else
            {
                [point tap];
            }
            break;
        }
        case PGGestureKindSwipe: {
            PGElementRect startRect = gesture.start;
            PGElementRect endRect = gesture.end;
            XCUICoordinate *start = [origin coordinateWithOffset:CGVectorMake(startRect.left, startRect.top)];
            XCUICoordinate *end = [origin coordinateWithOffset:CGVectorMake(endRect.left, endRect.top)];
            if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [start pressForDuration:0.05 thenDragToCoordinate:end];
            break;
        }
        case PGGestureKindPath: {
            if(gesture.points.count < 2)
            {
                return PGOperateResultExecutionFailed;
            }
            CGPoint first = gesture.points.firstObject.CGPointValue;
            XCUICoordinate *current = [origin coordinateWithOffset:CGVectorMake(first.x, first.y)];
            for(NSUInteger index = 1; index < gesture.points.count; index++)
            {
                CGPoint next = gesture.points[index].CGPointValue;
                [timing beginPhase:@"coordinate_setup"];
                XCUICoordinate *target = [origin coordinateWithOffset:CGVectorMake(next.x, next.y)];
                if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
                [current pressForDuration:0.05 thenDragToCoordinate:target];
                current = target;
            }
            break;
        }
        case PGGestureKindHome:
            if(![injection beginPhase:@"app_lifecycle" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [[XCUIDevice sharedDevice] pressButton:XCUIDeviceButtonHome];
            break;
        case PGGestureKindRestart: {
            [timing beginPhase:@"prepare_restart"];
            operate.restartID = [PGAppRestart restartApplication:application source:operate.restartSource policy:policy log:log beforeInjection:^BOOL {
                return [injection beginPhase:@"app_lifecycle" operate:operate nodes:queryNodes resolveElement:resolveElement];
            }];
            if(operate.restartID.length == 0) return PGOperateResultSkipped;
            break;
        }
        case PGGestureKindLaunch:
            if(![injection beginPhase:@"app_lifecycle" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [application launch];
            break;
        case PGGestureKindTerminate:
            if(![injection beginPhase:@"app_lifecycle" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [application terminate];
            break;
        case PGGestureKindType: {
            // Without id or pos there is no field to tap; type into the one that has focus.
            if(gesture.start.width > 0)
            {
                XCUICoordinate *point = [origin coordinateWithOffset:CGVectorMake(gesture.start.left, gesture.start.top)];
                if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
                [point tap];
            }
            return [self typeText:gesture.text operate:operate nodes:queryNodes inApplication:application resolveElement:resolveElement timing:timing injection:injection log:log executionID:traceID];
        }
        case PGGestureKindDoubleTap: {
            XCUICoordinate *point = [origin coordinateWithOffset:CGVectorMake(gesture.start.left, gesture.start.top)];
            if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [point doubleTap];
            break;
        }
        case PGGestureKindPinch:
            if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [application pinchWithScale:gesture.scale velocity:gesture.scale > 1 ? 1.0 : -1.0];
            break;
        case PGGestureKindDrag: {
            XCUICoordinate *start = [origin coordinateWithOffset:CGVectorMake(gesture.start.left, gesture.start.top)];
            XCUICoordinate *end = [origin coordinateWithOffset:CGVectorMake(gesture.end.left, gesture.end.top)];
            if(![injection beginPhase:@"inject_gesture" operate:operate nodes:queryNodes resolveElement:resolveElement]) return PGOperateResultSkipped;
            [start pressForDuration:gesture.duration thenDragToCoordinate:end];
            break;
        }
        case PGGestureKindNone:
        case PGGestureKindBack: // Both return kinds completed in the shared branch above.
        case PGGestureKindForceBack:
            return PGOperateResultSkipped;
    }
    return PGOperateResultSuccess;
}

@end
