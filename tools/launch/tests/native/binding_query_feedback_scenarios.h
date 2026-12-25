#import "binding_transport_fixtures.h"
#import "PGOutsideGate.h"
#import "PGImageGate.h"
// A continuous production chain with synthetic observation/device boundaries.
// Includes the actual Runner failure branch, not a second blacklist policy.
static BOOL BQObserve(PGExplorationFeedback *feedback, PGStepScreen *screen, XCUIApplication *app,
                      PGExecutionPolicy *policy, PGOverlayGate *overlay)
{
    // Simulated successful capture, rather than the zero fingerprint that the
    // production Gate correctly treats as unreadable.
    screen.fingerprint = 0x1234;
    screen.observationID = NSUUID.UUID.UUIDString;
    screen.captureStartedAt = NSProcessInfo.processInfo.systemUptime;
    [feedback beginStep]; [policy beginStep]; [overlay beginStep];
    if(app.state != XCUIApplicationStateRunningForeground || screen.hierarchyUnread || screen.outside)
    { [policy holdForScene:@"unavailable"]; [feedback interrupt]; return NO; }
    PGOverlayDecision *decision = [[PGOutsideGate new] decisionForScreen:screen];
    if(decision.action == PGOverlayActionNone) decision = [overlay decisionForScreen:screen application:app];
    if(decision.action == PGOverlayActionNone) decision = [[PGImageGate new] decisionForScreen:screen application:app];
    [policy observeDecision:decision scene:decision.outcomeScene];
    if(decision.action != PGOverlayActionNone) { [feedback observeProtectedDecision:decision]; return NO; }
    [feedback observeScreen:screen]; return YES;
}

static NSArray *PGBindingQueryFeedbackScenarios(void)
{
    NSMutableArray *results = [NSMutableArray new];
    for(NSString *mode in @[@"candidate_retry", @"final_retry", @"transport_reobserve", @"protected_between", @"ambiguous_next", @"background_next"])
    {
        PGResetTestTransport();
        NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log = [[PGPreparationLog alloc] initWithDirectory:directory];
        NSMutableDictionary *row = [@{@"name": [@"binding_query_feedback_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            __block NSTimeInterval clock = NSProcessInfo.processInfo.systemUptime;
            log.clock = ^NSTimeInterval { return clock; };
            PGModel *model = [PGModel new];
            PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval { return clock; }];
            PGOverlayGate *overlay = [PGOverlayGate new]; overlay.allowsRestart = NO;
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            PGIdentityApplicationFixture *app = [PGIdentityApplicationFixture new];
            app.state = XCUIApplicationStateRunningForeground; app.queryFixture = [PGIdentityQueryFixture new];
            PGElementNode *node = CoreNode(@"target", @"Open", 20);
            PGStepScreen *screen = CoreScreen(@"Generic.Query", @[node, CoreNode(@"other", @"Other", 220)]);
            Check(BQObserve(feedback,screen,app,policy,overlay), @"Ordinary source must pass actual scene gates");
            CPBias(model,screen,node,nil); PGOperate *op = Choice(model,screen);
            Check([feedback prepareOperate:op screen:screen] == PGTargetReadinessWait, @"First observed selection is not permission");
            [feedback finishStep]; clock += .1;
            Check(BQObserve(feedback,screen,app,policy,overlay), @"Preparation needs another admitted observation");
            Check([feedback prepareOperate:op screen:screen] == PGTargetReadinessReady, @"Unchanged target becomes ready");
            PGErrorBindingFixture *stale = BQElement(node,node.identifier,node.label);
            PGErrorBindingFixture *duplicate = BQElement(node,node.identifier,node.label);
            duplicate.frame = CGRectMake(20,400,80,44);
            stale.failAfterRead = [mode isEqual:@"final_retry"] ? 2 : 1;
            if([mode isEqual:@"transport_reobserve"]) stale.knownError = YES;
            app.queryFixture.elements = @[stale,duplicate];
            PGExecutionReceipt *receipt = nil;
            PGOperateResult result = [PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
                resolveElement:YES screen:screen.screenSize policy:policy receipt:&receipt];
            BOOL coordinateRecovered = [mode isEqual:@"transport_reobserve"] && result == PGOperateResultSuccess && receipt.injectionAttempted;
            if(!coordinateRecovered) CoreRunnerFailure(model,op,result,receipt,log);
            [feedback noteExecution:op result:result screen:screen receipt:receipt]; [feedback finishStep];
            if(coordinateRecovered)
            {
                Check(!receipt.bindingRetryable && [log.rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'coordinate_fallback'"]].count == 1,
                    @"A persistent known snapshot transport failure must be resolved by one guarded source-coordinate recovery");
                Check([log.rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'binding_reobserve'"]].count == 0,
                    @"A successful coordinate recovery must not schedule a redundant ordinary re-observation");
            }
            else
            {
                Check(result == PGOperateResultTargetNotFound && !receipt.injectionAttempted && PGTestTapCount == 0,
                    @"Initial snapshot failure stays a real zero-injection failure");
            }
            if([mode isEqual:@"transport_reobserve"] && !coordinateRecovered)
            {
                Check(receipt.bindingRetryable, @"A persistent known snapshot transport failure must be identified separately from ordinary target loss");
                Check([log.rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'binding_reobserve'"]].count == 1,
                    @"The first transport failure must request one fresh ordinary observation");
                Check([log.rows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"event_type == 'preparation_budget' AND reason == 'execution_not_injected'"]].count == 0,
                    @"A known transport miss must not consume the ordinary preparation cooldown on its first zero-injection failure");
            }
            Check(feedback.pendingOperate == nil && (coordinateRecovered || model.graph.transitions.count == 0),
                @"Failure consumes no frontier attempt and queues no old executable action");
            NSInteger staleReads = stale.snapshotReads;
            if(coordinateRecovered)
            {
                NSUInteger failures = 0;
                for(NSDictionary *e in log.rows)
                    if([e[@"event_type"] isEqual:@"action_end"] && [e[@"result"] isEqual:@"target_not_found"]) failures++;
                Check(failures == 0 && PGTestTapCount == 1, @"A successful coordinate recovery has no target-not-found failure or duplicate input");
                row[@"passed"] = @YES; row[@"recorded_failures"] = @(failures); row[@"queries"] = @(PGTestQueryCount);
                row[@"injections"] = @(PGTestTapCount); row[@"events"] = log.rows ?: @[];
                goto binding_query_feedback_done;
            }
            if([mode isEqual:@"background_next"]) app.state = XCUIApplicationStateRunningBackground;
            if([mode isEqual:@"protected_between"])
            {
                node = CoreNode(@"purchase", @"Subscribe premium $9.99 per month",20);
                screen = CoreScreen(@"Generic.Query", @[node]);
            }
            clock += 2.1; // Expire existing cooldown; never an internal Player retry.
            BOOL admitted = BQObserve(feedback,screen,app,policy,overlay);
            if([mode isEqual:@"protected_between"] || [mode isEqual:@"background_next"])
            {
                Check(!admitted && feedback.pendingOperate == nil && PGTestQueryCount == 1 && PGTestTapCount == 0,
                    @"Protected/background observation cancels the ordinary intent before any second query");
            }
            else
            {
                Check(admitted, @"Retry must return through the ordinary scene gates");
                CPBias(model,screen,node,nil); PGOperate *next = Choice(model,screen);
                Check([feedback prepareOperate:next screen:screen] == PGTargetReadinessWait,
                    @"A failed Ready token cannot be reused after cooldown");
                [feedback finishStep]; clock += .1;
                Check(BQObserve(feedback,screen,app,policy,overlay), @"Second retry observation must also pass gates");
                Check([feedback prepareOperate:next screen:screen] == PGTargetReadinessReady, @"Fresh preparation completes");
                PGErrorBindingFixture *fresh = BQElement(node,node.identifier,node.label);
                PGErrorBindingFixture *other = BQElement(node,node.identifier,@"Different action"); other.failAfterRead = 1;
                if([mode isEqual:@"ambiguous_next"]) { other.label = node.label; other.failAfterRead = 0; }
                app.queryFixture.predicate = nil; app.queryFixture.elements = @[fresh,other];
                result = [PGOperatePlayer traceOperate:next nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
                    resolveElement:YES screen:screen.screenSize policy:policy receipt:&receipt];
                CoreRunnerFailure(model,next,result,receipt,log);
                [feedback noteExecution:next result:result screen:screen receipt:receipt];
                if([mode isEqual:@"ambiguous_next"])
                    Check(result == PGOperateResultTargetNotFound && PGTestTapCount == 0 && !receipt.injectionAttempted,
                        @"Freshly ambiguous objects must stop the new attempt too");
                else
                    Check(result == PGOperateResultSuccess && PGTestTapCount == 1 && receipt.injectionAttempted &&
                        other.snapshotReads == 0 && stale.snapshotReads == staleReads,
                        @"One fresh complete-identity query injects once; unrelated or stale handles are never read");
                Check(PGTestQueryCount == 2, @"Two separately admitted attempts, with no concealed per-action retry");
            }
            NSUInteger failures = 0, permanent = 0;
            for(NSDictionary *e in log.rows)
            {
                if([e[@"event_type"] isEqual:@"action_end"] && [e[@"result"] isEqual:@"target_not_found"]) failures++;
                if([e[@"event_type"] isEqual:@"action_feedback"] && [e[@"blacklisted"] boolValue]) permanent++;
            }
            Check(failures == ([mode isEqual:@"ambiguous_next"] ? 2 : 1) && permanent == 0,
                @"The original failure and zero-injection rollback remain visible even after a later success");
            row[@"passed"] = @YES; row[@"recorded_failures"] = @(failures); row[@"queries"] = @(PGTestQueryCount);
            row[@"injections"] = @(PGTestTapCount); row[@"events"] = log.rows ?: @[];
binding_query_feedback_done:;
        }
        @catch(NSException *exception) { row[@"passed"] = @NO; row[@"reason"] = exception.reason ?: exception.name; row[@"events"] = log.rows ?: @[]; }
        [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
        [results addObject:row];
    }
    return results;
}
