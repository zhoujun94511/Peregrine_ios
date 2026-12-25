// Include after the real Choice/Feedback/transport helpers. Source transitions
// invalidate targets, while failed ordinary preparation remains one episode.
#import "PGTreeIntegrity.h"
static NSArray<NSDictionary *> *PGSourceContinuityScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"same_source",@"snapshot_stub",@"stub_snapshot",@"unknown_between_sources",@"pending_source_churn"])
    {
        PGResetTestTransport();__block NSTimeInterval now=100;
        PGModel *model=[PGModel new];
        NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:directory];log.clock=^NSTimeInterval{return now;};
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGBlockRecovery *guard=[PGBlockRecovery new];
        NSMutableDictionary *row=[@{@"name":[@"source_continuity_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGOperate *recovery=nil;NSUInteger failures=0,steps=0;
            for(;steps<16 && recovery==nil;steps++)
            {
                PGStepScreen *s=Screen([mode isEqual:@"pending_source_churn"]);
                s.source=[mode isEqual:@"stub_snapshot"] ? (steps%2 ? @"snapshot" : @"stub") :
                    ([mode isEqual:@"same_source"] ? @"snapshot" : (steps%2 ? @"stub" : @"snapshot"));
                if([mode isEqual:@"unknown_between_sources"] && steps%2)
                { s.usePoints=NO;s.hierarchyInspected=NO;s.nodes=@[]; }
                now+=.6;Observe(f,s);
                recovery=[f recoveryForSignature:@"ordinary-failed-preparation" guard:guard allowsRestart:NO];
                if(recovery==nil && s.usePoints)
                {
                    PGOperate *op=Choice(model,s);
                    if([f prepareOperate:op screen:s]==PGTargetReadinessCancelled) failures++;
                }
                [f finishStep];
            }
            row[@"observations"]=@(steps);row[@"failed_preparations"]=@(failures);
            row[@"recovery"]=recovery.act ?: @"";
            Check([recovery.recoverySource isEqual:@"preparation_budget"] && [recovery.act isEqual:@"BACK"],
                @"Alternating ordinary sources must reach the same finite preparation escape");
            Check(PGTestTapCount==0 && PGTestTextCount==0,@"Changing source cannot authorize old or covered targets");
            NSUInteger progressed=0;
            for(NSDictionary *e in log.rows)
                if([e[@"event_type"] isEqual:@"preparation_budget"] && [e[@"stage"] isEqual:@"progress"]) progressed++;
            Check(progressed==0,@"A source change or unknown observation cannot prove progress");
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    for(NSString *mode in @[@"verification_source_switch",@"verification_unknown_switch",
            @"verification_unread_switch",@"representation_stub_to_snapshot",@"representation_snapshot_to_stub",
            @"real_exit_after_source_switch",@"explicit_receipt_correlation",@"late_first_recovery_receipt",
            @"protected_boundary",@"outside_boundary",@"invalid_tree_boundary"])
    {
        PGResetTestTransport();__block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:directory];log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGBlockRecovery *guard=[PGBlockRecovery new];PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"source_continuity_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGStepScreen *s=Screen(NO);PGOperate *exit=nil;
            BOOL originStub=[mode isEqual:@"representation_stub_to_snapshot"];
            s.source=originStub ? @"stub" : @"snapshot";
            if(originStub) for(PGElementNode *n in s.nodes) {n.type=@"UIButton";n.controller=@"Generic.Controller";}
            for(NSUInteger i=0;i<16 && exit==nil;i++)
            {
                now+=.6;Observe(f,s);exit=[f recoveryForSignature:@"failed" guard:guard allowsRestart:NO];
                if(!exit) {[f prepareOperate:Choice(model,s) screen:s];[f finishStep];}
            }
            Check([exit.recoverySource isEqual:@"preparation_budget"],@"Establish a real exhausted preparation episode");
            s.captureStartedAt=now;s.observationID=NSUUID.UUID.UUIDString;
            [probe observeScreen:s decision:nil foreground:YES];
            [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle_recovery",@"recovery":@"BACK"}];
            RecoveryBoundary(f,exit);
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGTestSnapshotNodes=s.nodes;PGTestElements=@[];
            PGExecutionReceipt *receipt=nil;
            PGOperateResult result=[PGOperatePlayer traceOperate:exit nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
                resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
            Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Use actual Player/receipt for BACK");
            if([mode isEqual:@"explicit_receipt_correlation"])
            {
                NSUInteger count=log.rows.count;
                RecoveryResult(f,exit,result,nil);
                PGOperate *unrelated=[PGOperate new];unrelated.act=@"BACK";
                RecoveryResult(f,unrelated,result,receipt);
                Check(log.rows.count==count,@"Missing receipt or unrelated operation must not consume recovery feedback");
            }
            if(![mode isEqual:@"late_first_recovery_receipt"]) RecoveryResult(f,exit,result,receipt);
            [f finishStep];
            if([mode isEqual:@"explicit_receipt_correlation"])
            {
                NSUInteger count=log.rows.count;
                RecoveryResult(f,exit,result,receipt);
                PGExecutionReceipt *late=[[PGExecutionReceipt alloc] initWithExecutionID:receipt.executionID
                    injectionAttempted:YES finalState:XCUIApplicationStateRunningBackground finishedAt:receipt.finishedAt];
                RecoveryResult(f,exit,PGOperateResultExecutionFailed,late);
                Check(log.rows.count==count,@"Duplicate or late feedback cannot clear a later plan or update the recovery budget");
            }
            NSUInteger tapsAfterBack=PGTestTapCount;
            BOOL boundary=[mode hasSuffix:@"boundary"];
            NSUInteger waits=0;
            for(NSUInteger i=0;i<14 && log.recovery.awaitingObservation;i++)
            {
                now+=.7;s=Screen(NO);s.source=i%2 ? @"snapshot" : @"stub";
                if([mode hasPrefix:@"representation_"])
                {
                    s.source=originStub ? @"snapshot" : @"stub";
                    if(!originStub) for(PGElementNode *n in s.nodes) {n.type=@"UIButton";n.controller=@"Generic.Controller";}
                }
                if([mode isEqual:@"real_exit_after_source_switch"])
                {
                    s.source=i<2 ? @"stub" : @"snapshot";
                    if(i<2) for(PGElementNode *n in s.nodes) {n.type=@"UIButton";n.controller=@"Generic.Controller";}
                    else s.nodes=@[Node(@"Independent destination",80)];
                }
                if([mode isEqual:@"verification_unknown_switch"] && i%2==0)
                {s.usePoints=NO;s.hierarchyInspected=NO;s.nodes=@[];}
                if([mode isEqual:@"verification_unread_switch"] && i%2==0) s.hierarchyUnread=YES;
                s.captureStartedAt=now;s.observationID=NSUUID.UUID.UUIDString;
                [f beginStep];[probe observeScreen:s decision:nil foreground:YES];
                if([mode isEqual:@"real_exit_after_source_switch"] && i<2)
                    Check(log.recovery.active && ![log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"],
                        @"Two different-producer representations cannot prematurely confirm navigation");
                if(i==0 && boundary)
                {
                    if([mode isEqual:@"protected_boundary"])
                    {
                        PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"paywall";
                        [f observeProtectedDecision:d];
                    }
                    else
                    {
                        if([mode isEqual:@"outside_boundary"]) s.outside=YES;
                        else
                        {
                            PGTreeIntegrity *invalid=nil;
                            [PGElementNode nodesFromResult:@[@"malformed node"] integrity:&invalid];
                            s.treeIntegrity=invalid;
                            Check(invalid!=nil && !invalid.isValid,@"Exercise an actually rejected parsed tree");
                        }
                        // Invalid hierarchy follows the Runner's full interruption;
                        // outside is also never admitted as ordinary exploration.
                        [f interrupt];
                    }
                    [probe interrupt:@"higher_priority_boundary"];[f finishStep];break;
                }
                if([probe shouldWaitForVerification]) {waits++;[f holdForRecoveryVerificationWithScreen:s];}
                else [f observeScreen:s];
                Check(f.pendingOperate==nil,@"Verification never retains a queued target across source changes");
                [f finishStep];
            }
            row[@"verification_waits"]=@(waits);row[@"verification_result"]=log.recovery.lastFinishedEpisode[@"result"] ?: @"";
            BOOL realExit=[mode isEqual:@"real_exit_after_source_switch"];
            if(!boundary) Check(!log.recovery.active &&
                ([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"]==realExit),
                @"Only comparable confirmed exit can recover; changed producer representation is not navigation");
            if([mode isEqual:@"late_first_recovery_receipt"])
            {
                now+=.2;s=Screen(YES);s.source=@"stub";Observe(f,s);
                PGOperate *fresh=Choice(model,s);
                Check([f prepareOperate:fresh screen:s]==PGTargetReadinessWait,@"A new candidate starts after bounded verification");
                NSUInteger count=log.rows.count;
                PGExecutionReceipt *late=[[PGExecutionReceipt alloc] initWithExecutionID:receipt.executionID
                    injectionAttempted:YES finalState:XCUIApplicationStateRunningBackground finishedAt:receipt.finishedAt];
                RecoveryResult(f,exit,PGOperateResultExecutionFailed,late);
                Check(f.pendingOperate==fresh && log.rows.count==count,
                    @"The first old recovery receipt after observation cannot interrupt a new waiting candidate");
                [f finishStep];
            }
            PGOperate *next=nil;
            for(NSUInteger i=0;i<16 && next==nil;i++)
            {
                now+=.6;s=Screen(NO);s.source=@"stub";Observe(f,s);
                next=[f recoveryForSignature:@"after-returned-back" guard:guard allowsRestart:NO];
                if(!next) [f prepareOperate:Choice(model,s) screen:s];
                [f finishStep];
            }
            row[@"next_recovery"]=next.act ?: @"";row[@"next_source"]=next.recoverySource ?: @"";
            Check((boundary || realExit) ? [next.recoverySource isEqual:@"preparation_budget"] :
                (![next.recoverySource isEqual:@"preparation_budget"] && [next.act isEqual:@"SWIPE_UP"]),
                @"Only a real full boundary can rearm preparation BACK; ordinary verification must advance its finite ladder");
            Check(PGTestTapCount==tapsAfterBack && PGTestTextCount==0,@"Only the explicit BACK transport may inject in this scenario");
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    for(NSString *mode in @[@"pending_source_switch",@"new_candidate_and_confirmed_exit"])
    {
        PGResetTestTransport();__block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        PGTestUptime=now;
        NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:directory];log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGIdentityApplicationFixture *app=[PGIdentityApplicationFixture new];app.state=XCUIApplicationStateRunningForeground;
        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        PGOverlayGate *gate=[PGOverlayGate new];gate.allowsRestart=NO;
        NSMutableDictionary *row=[@{@"name":[@"source_continuity_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGStepScreen *s=Screen([mode isEqual:@"pending_source_switch"]);
            Check(BQObserve(f,s,app,policy,gate),@"Initial screen must pass actual ordinary Gates");
            PGOperate *old=Choice(model,s);
            PGTargetReadinessStatus before=[f prepareOperate:old screen:s];
            Check(before==([mode isEqual:@"pending_source_switch"] ? PGTargetReadinessWait : PGTargetReadinessCancelled),
                @"Establish either a queued old-source target or a real failed preparation");
            [f finishStep];now+=.2;PGTestUptime=now;
            s=Screen(YES);s.source=@"stub";
            Check(BQObserve(f,s,app,policy,gate),@"New producer must be separately admitted");
            Check(f.pendingOperate==nil,@"Source change must discard the queued old target");
            if(before==PGTargetReadinessWait)
                Check([f prepareOperate:old screen:s]==PGTargetReadinessCancelled,@"The old-source object cannot be resumed");
            PGOperate *op=Choice(model,s);
            Check([op.text isEqual:@"Beta"],@"Current unoccluded candidate remains available after the switch");
            Check([f prepareOperate:op screen:s]==PGTargetReadinessWait,@"Current target still needs independent preparation");
            [f finishStep];now+=.7;PGTestUptime=now;
            Check(BQObserve(f,s,app,policy,gate),@"Second current-source frame remains ordinary");
            Check([f prepareOperate:op screen:s]==PGTargetReadinessReady,@"A fresh current target must not starve behind the old failure");
            app.queryFixture=[PGIdentityQueryFixture new];
            app.queryFixture.elements=@[BFFLive(op,s)];PGOperateResult result;
            PGExecutionReceipt *receipt=BFFPlay(f,model,op,s,app,policy,log,8000,&result);
            Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Real Player must execute the new current target");
            PGStepScreen *destination=Screen(YES);destination.source=@"stub";
            destination.nodes=@[Node(@"Independent destination",80)];
            [PGElementNode assignPaths:destination.nodes parentPath:@""];
            for(NSUInteger i=0;i<2;i++)
            {
                now+=.7;PGTestUptime=now;Check(BQObserve(f,destination,app,policy,gate),@"Destination must pass actual Gates");
                if(i==0) [f finishStep];
            }
            Check([model.planningOutcome[@"result"] isEqual:@"navigation"],@"Two stable observations confirm the new input's navigation");
            Check(BFFCount(log,@"exploration_planning",@"execution_id",receipt.executionID)>=2,
                @"The new input must pass actual execution and outcome attribution");
            row[@"actual_input"]=receipt.injectionAttempted ? @YES : @NO;
            row[@"outcome"]=model.planningOutcome[@"result"];row[@"passed"]=@YES;[f finishStep];
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    return rows;
}
