#pragma once
#import "PGElementQuery.h"

static NSUInteger FrontierInputCount(PGPreparationLog *log)
{
    NSUInteger count=0;
    for(NSDictionary *event in log.rows) if([event[@"event_type"] isEqual:@"action_start"]) count++;
    return count;
}
// One failed exhausted-frontier Back is enough evidence to try another
// direction. Exercise the actual preparation, Player and bounded Probe wait.
static NSArray *PGFrontierEscapeScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"unchanged_back_diverts",@"caption_back_diverts",@"fresh_frontier_wins",
        @"queries_do_not_consume",@"source_boundary_releases",@"returned_back_waits",@"late_back_recovers_clears"])
    {
        PGResetTestTransport();
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        __block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"frontier_escape_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGStepScreen *lateDestination=CoreScreen(@"Generic.PreviouslyVisited",@[CoreNode(@"visited.open",@"Visited section",220)]);
            if([mode isEqual:@"late_back_recovers_clears"])
            {
                Observe(feedback,lateDestination);PGOperate *visited=Choice(model,lateDestination);
                CoreExecute(feedback,visited,lateDestination,log);CycleObserve(feedback,probe,lateDestination,&now);
                [feedback interrupt];
            }
            PGElementNode *open=CoreNode(@"generic.open",@"Open section",20);
            PGElementNode *caption=[PGElementNode new];caption.type=@"StaticText";caption.identifier=@"generic.caption";
            caption.label=@"Status A";caption.visible=YES;caption.enabled=@YES;caption.rect=(PGElementRect){20,350,200,30};
            PGStepScreen *screen=CoreScreen(@"Generic.Exhaustion",@[open,caption]);
            Observe(feedback,screen);PGOperate *first=Choice(model,screen);
            Check([first.act isEqual:@"CLICK"],@"Initial reachable frontier must be attempted before recovery");
            CoreExecute(feedback,first,screen,log);
            CycleObserve(feedback,probe,screen,&now);
            Observe(feedback,screen);PGOperate *back=Choice(model,screen);
            Check([back.act isEqual:@"BACK"] && [back.recoverySource isEqual:@"exploration_exhausted"],
                @"Exhausted frontier receives its original one safe Back opportunity");
            if([mode isEqual:@"queries_do_not_consume"])
            {
                for(NSUInteger i=0;i<20;i++)
                    Check(![Choice(model,screen).recoverySource isEqual:@"exploration_cycle"],
                        @"A proposed Back without a receipt cannot arm directional recovery");
            }
            else
            {
                Check([feedback prepareOperate:back screen:screen]==PGTargetReadinessReady,@"Back keeps its original nonpoint preparation");
                CoreInject(feedback,back,screen,log,NO);
                Check([probe shouldWaitForVerification],@"A returned Back still needs a fresh destination observation");
                if([mode isEqual:@"late_back_recovers_clears"])
                {
                    CycleObserve(feedback,probe,screen,&now);
                    Check([probe shouldWaitForVerification],@"One original-page capture cannot finish Back verification");
                    screen=lateDestination;
                }
                if([mode isEqual:@"returned_back_waits"])
                {
                    NSUInteger starts=FrontierInputCount(log);
                    for(NSUInteger i=0;i<3;i++)
                    {
                        CycleObserve(feedback,probe,screen,&now);
                        Check([probe shouldWaitForVerification],@"Early repeated captures cannot skip bounded destination verification");
                    }
                    Check(starts==FrontierInputCount(log),@"Verification waiting cannot add an input");
                }
                if([mode isEqual:@"caption_back_diverts"]) caption.label=@"Status B";
                for(NSUInteger i=0;i<40 && [probe shouldWaitForVerification];i++)
                { now+=.5;CycleObserve(feedback,probe,screen,&now); }
                BOOL delayed=[mode isEqual:@"late_back_recovers_clears"];
                Check(![probe shouldWaitForVerification] && [log.recovery.lastFinishedEpisode[@"result"] isEqual:delayed ? @"recovered" : @"not_recovered"],
                    @"Actual Probe must confirm the original state persists before the next recovery decision");
                if([mode isEqual:@"source_boundary_releases"]) screen.source=@"stub";
                if([mode isEqual:@"fresh_frontier_wins"])
                    screen=CoreScreen(@"Generic.NewBranch",@[CoreNode(@"new.branch",@"Open next section",220)]);
                Observe(feedback,screen);PGOperate *next=Choice(model,screen);
                row[@"next_action"]=next.act ?: @"";row[@"next_source"]=next.recoverySource ?: @"";
                if([mode isEqual:@"fresh_frontier_wins"])
                    Check([next.act isEqual:@"CLICK"] && ![next.recoverySource isEqual:@"exploration_cycle"],
                        @"A reachable new branch must take priority over an old failed escape");
                else if([mode isEqual:@"source_boundary_releases"] || delayed)
                    Check(![next.recoverySource isEqual:@"exploration_cycle"],@"Source changes release the old failed Back association");
                else Check([next.act isEqual:@"SWIPE_UP"] && [next.recoverySource isEqual:@"exploration_cycle"],
                    @"A confirmed ineffective frontier Back must change direction before another seven Back attempts");
            }
            row[@"passed"]=@YES;
        }
        @catch(NSException *exception) {row[@"passed"]=@NO;row[@"reason"]=exception.reason ?: exception.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return rows;
}

// Freeze the device witness as a continuous ordinary stream. A confirmed
// ineffective Back must not be forgotten by its own directional verification.
static void FrontierDrain(PGExplorationFeedback *feedback, PGRecoveryProbe *probe,
                          PGStepScreen *screen, NSTimeInterval *now)
{
    for(NSUInteger i=0;i<40 && [probe shouldWaitForVerification];i++)
    { *now+=.5;CycleObserve(feedback,probe,screen,now); }
    Check(![probe shouldWaitForVerification],@"Recovery verification must retain its finite observation budget");
}
static NSArray *PGFrontierCycleContinuationScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"unchanged_ladder",@"caption_ladder",@"duplicate_receipt",@"queries_do_not_advance",
        @"new_frontier",@"new_page",@"source_boundary",@"unread_boundary",@"invalid_boundary",
        @"protected_boundary",@"lifecycle_boundary",@"stale_capture_waits",
        @"replayed_destination",@"pre_input_destination",@"future_destination",@"background_destination",
        @"budget_duplicate",@"budget_fresh"])
    {
        PGResetTestTransport();
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        __block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"frontier_continuation_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGElementNode *caption=CoreNode(@"status",@"Status A",20);caption.type=@"StaticText";
            caption.clickable=NO;caption.interactive=NO;caption.rect=(PGElementRect){20,350,200,30};
            PGStepScreen *screen=CoreScreen(@"Generic.Continuous",@[CoreNode(@"open",@"Open section",20),caption]);
            CycleObserve(feedback,probe,screen,&now);
            PGOperate *first=Choice(model,screen);CoreExecute(feedback,first,screen,log);
            CycleObserve(feedback,probe,screen,&now);Observe(feedback,screen);
            PGOperate *back=Choice(model,screen);
            Check([back.act isEqual:@"BACK"] && [back.recoverySource isEqual:@"exploration_exhausted"],@"One original Back is still allowed");
            CoreExecute(feedback,back,screen,log);FrontierDrain(feedback,probe,screen,&now);Observe(feedback,screen);
            PGOperate *up=Choice(model,screen);
            Check([up.act isEqual:@"SWIPE_UP"] && [up.recoverySource isEqual:@"exploration_cycle"],@"Verified ineffective Back starts the directional ladder");
            PGExecutionReceipt *receipt=CoreExecute(feedback,up,screen,log);
            if([mode hasPrefix:@"budget_"])
            {
                NSUInteger edges=model.graph.transitions.count;
                for(NSUInteger i=0;i<11;i++)
                {
                    now+=.01;[feedback beginStep];[probe observeScreen:screen decision:nil foreground:YES];
                    Check([probe shouldWaitForVerification],@"Eleven stale samples retain only the finite verification wait");
                    [feedback holdForRecoveryVerificationWithScreen:screen];[feedback finishStep];
                }
                PGStepScreen *other=CoreScreen(@"Generic.LateArrival",@[CoreNode(@"other",@"Open other section",220)]);
                now+=.1;other.observationID=NSUUID.UUID.UUIDString;other.captureStartedAt=now-.01;
                [feedback beginStep];[probe observeScreen:other decision:nil foreground:YES];
                Check(![probe shouldWaitForVerification] && [log.recovery.lastFinishedEpisode[@"result"] isEqual:@"unknown"],@"One late fresh destination cannot confirm an exhausted twelve-sample episode");
                [feedback observeScreen:other];[feedback finishStep];
                Check(!model.pendingPlanningExecutionID.length,@"An expired unknown episode cannot leave its input pending for post-budget confirmation");
                if([mode isEqual:@"budget_fresh"])
                {now+=.2;other.observationID=NSUUID.UUID.UUIDString;other.captureStartedAt=now-.01;}
                [feedback beginStep];[probe observeScreen:other decision:nil foreground:YES];[feedback observeScreen:other];[feedback finishStep];
                Check(model.graph.transitions.count==edges,@"Neither a duplicate nor a new post-budget frame may revive the expired action's navigation");
                PGOperate *fresh=Choice(model,other);
                Check([fresh.act isEqual:@"CLICK"],@"Closing expired attribution must still permit exploration of the newly observed ordinary page");
                row[@"passed"]=@YES;
            }
            else if([mode hasSuffix:@"destination"])
            {
                PGStepScreen *other=CoreScreen(@"Generic.Unconfirmed",@[CoreNode(@"other",@"Open other section",220)]);
                NSString *identifier=NSUUID.UUID.UUIDString;
                NSUInteger edges=model.graph.transitions.count;
                for(NSUInteger i=0;i<2;i++)
                {
                    now+=.1;other.observationID=[mode isEqual:@"replayed_destination"] ? identifier : NSUUID.UUID.UUIDString;
                    other.captureStartedAt=[mode isEqual:@"pre_input_destination"] ? screen.captureStartedAt :
                        ([mode isEqual:@"future_destination"] ? now+10 : now-.01);
                    [feedback beginStep];[probe observeScreen:other decision:nil foreground:![mode isEqual:@"background_destination"]];
                    Check([probe shouldWaitForVerification],@"A duplicate, old, future or unowned frame cannot confirm recovery");
                    [feedback holdForRecoveryVerificationWithScreen:other];[feedback finishStep];
                }
                Check(model.graph.transitions.count==edges,@"Probe-rejected observations cannot confirm a navigation edge or renew novelty");
                [feedback interrupt];row[@"passed"]=@YES;
            }
            else
            {
            if([mode isEqual:@"duplicate_receipt"])
                [feedback noteExecution:up result:PGOperateResultSuccess screen:screen receipt:receipt];
            if([mode isEqual:@"stale_capture_waits"])
            {
                NSString *identifier=screen.observationID;NSTimeInterval capture=screen.captureStartedAt;
                NSUInteger inputs=FrontierInputCount(log);
                for(NSUInteger i=0;i<8;i++)
                {
                    screen.observationID=identifier;screen.captureStartedAt=capture;
                    [feedback beginStep];[probe observeScreen:screen decision:nil foreground:YES];
                    Check([probe shouldWaitForVerification],@"Replayed pre-input capture cannot finish verification");
                    [feedback holdForRecoveryVerificationWithScreen:screen];[feedback finishStep];
                }
                Check(inputs==FrontierInputCount(log),@"No ordinary input may occur while verifying stale captures");
            }
            BOOL boundary=[mode hasSuffix:@"boundary"];
            if([mode isEqual:@"source_boundary"]) screen.source=@"stub";
            if([mode isEqual:@"unread_boundary"]) {screen.hierarchyUnread=YES;screen.nodes=@[];}
            if([mode isEqual:@"invalid_boundary"])
                screen.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"visibility":@1}}];
            if([mode isEqual:@"protected_boundary"])
            {
                PGOverlayDecision *decision=[PGOverlayDecision new];decision.action=PGOverlayActionOperate;decision.outcomeScene=@"paywall";
                [feedback observeProtectedDecision:decision];
            }
            if([mode isEqual:@"lifecycle_boundary"])
                [feedback observeForeground:PGForegroundWatchTarget state:XCUIApplicationStateNotRunning recovery:PGAppWatchRecoveryNone];
            if([mode isEqual:@"caption_ladder"]) caption.label=@"Status B";
            if([mode isEqual:@"new_frontier"])
                screen=CoreScreen(@"Generic.Continuous",@[screen.nodes.firstObject,caption,CoreNode(@"next",@"Open another section",220)]);
            if([mode isEqual:@"new_page"])
                screen=CoreScreen(@"Generic.Destination",@[CoreNode(@"destination",@"Open destination",220)]);
            FrontierDrain(feedback,probe,screen,&now);
            if(boundary && ![mode isEqual:@"source_boundary"])
                screen=CoreScreen(@"Generic.Continuous",@[CoreNode(@"open",@"Open section",20),caption]);
            Observe(feedback,screen);PGOperate *next=Choice(model,screen);
            row[@"next_action"]=next.act ?: @"";row[@"next_source"]=next.recoverySource ?: @"";
            if(boundary)
                Check(![next.recoverySource isEqual:@"exploration_cycle"],@"Protection, source, integrity and lifecycle gaps revoke the previous ordinary recovery authority");
            else if([mode isEqual:@"new_frontier"] || [mode isEqual:@"new_page"])
                Check([next.act isEqual:@"CLICK"] && ![next.recoverySource isEqual:@"exploration_cycle"],@"A fresh reachable branch takes priority over the unfinished ladder");
            else
            {
                Check([next.act isEqual:@"SWIPE_DOWN"] && [next.recoverySource isEqual:@"exploration_cycle"],@"Same-page directional verification must continue without another exhausted Back");
                if([mode isEqual:@"queries_do_not_advance"])
                    for(NSUInteger i=0;i<20;i++)
                    {next=Choice(model,screen);Check([next.act isEqual:@"SWIPE_DOWN"] && !model.explorationExhausted,@"Unexecuted proposals cannot consume the next recovery stage");}
                CoreExecute(feedback,next,screen,log);FrontierDrain(feedback,probe,screen,&now);Observe(feedback,screen);
                PGOperate *retry=Choice(model,screen);
                Check([retry.act isEqual:@"BACK"] && [retry.recoverySource isEqual:@"exploration_cycle"],@"Keep the original single Back retry after the two directional gestures");
                CoreExecute(feedback,retry,screen,log);FrontierDrain(feedback,probe,screen,&now);Observe(feedback,screen);
                Choice(model,screen);
                Check(model.explorationExhausted && PGTestTerminateCount==0,@"No-restart policy ends the exhausted ladder without an endless input loop");
                Check(FrontierInputCount(log)==5,@"One frontier click and four bounded recovery inputs, without hidden extra Back or swipe");
            }
            row[@"passed"]=@YES;
            }
        }
        @catch(NSException *exception) {row[@"passed"]=@NO;row[@"reason"]=exception.reason ?: exception.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return rows;
}

static NSArray *PGFrontierSamePagePriorityScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"frontier_after_up",@"frontier_after_down",@"route_after_up"])
    {
        PGResetTestTransport();
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        __block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;log.clock=^NSTimeInterval{return now;};
        PGModel *model=[PGModel new];model.skipRestart=YES;
        [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"frontier_same_page_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            NSMutableArray<PGElementNode *> *nodes=[NSMutableArray new];
            for(NSUInteger i=0;i<10;i++)
            {
                PGElementNode *n=CoreNode([NSString stringWithFormat:@"stable.%lu",(unsigned long)i],
                    [NSString stringWithFormat:@"Open section %lu",(unsigned long)i],20);
                n.rect=(PGElementRect){20+(i%3)*120,100+(i/3)*90,80,44};[nodes addObject:n];
            }
            PGStepScreen *full=CoreScreen(@"Generic.StableFamily",nodes),*screen=full;
            NSString *destination=nil;
            if([mode isEqual:@"route_after_up"])
            {
                PGStepScreen *home=CoreScreen(@"Generic.RemoteFrontier",@[CoreNode(@"enter",@"Open collection",20),CoreNode(@"remaining",@"Browse other collection",220)]);
                CycleObserve(feedback,probe,home,&now);CPBias(model,home,home.nodes[0],home.nodes[1]);
                PGOperate *enter=Choice(model,home);CoreExecute(feedback,enter,home,log);
                CycleObserve(feedback,probe,full,&now);CycleObserve(feedback,probe,full,&now);
                CPBias(model,full,nodes[0],nil);PGOperate *exit=Choice(model,full);
                Check([PGElementQuery nodeForOperate:exit inNodes:full.nodes]==nodes[0],@"Earn the route through the intended available control, using the real selector");
                CoreExecute(feedback,exit,full,log);
                CycleObserve(feedback,probe,home,&now);CycleObserve(feedback,probe,home,&now);
                destination=[model.planningState.pageKey copy];
                Check(model.graph.transitions.count==2,@"Both route directions must be earned by actual input and independent observations");
                [feedback interrupt]; // New admitted origin, no synthetic navigation edge.
                screen=CoreScreen(full.activity,[nodes subarrayWithRange:NSMakeRange(1,9)]);
            }
            CycleObserve(feedback,probe,screen,&now);
            PGOperate *back=nil;
            for(NSUInteger i=0;i<12;i++)
            {
                Observe(feedback,screen);PGOperate *op=Choice(model,screen);
                if(![op.act isEqual:@"CLICK"]) {back=op;break;}
                CoreExecute(feedback,op,screen,log);CycleObserve(feedback,probe,screen,&now);
            }
            Check([back.act isEqual:@"BACK"] && [back.recoverySource isEqual:@"exploration_exhausted"],@"Current targets must all be actually attempted before recovery");
            NSString *origin=[model.planningState.pageKey copy];NSUInteger edges=model.graph.transitions.count;
            CoreExecute(feedback,back,screen,log);FrontierDrain(feedback,probe,screen,&now);Observe(feedback,screen);
            PGOperate *swipe=Choice(model,screen);
            Check([swipe.act isEqual:@"SWIPE_UP"] && [swipe.recoverySource isEqual:@"exploration_cycle"],@"Verified failed Back starts the real recovery ladder");
            CoreExecute(feedback,swipe,screen,log);
            if([mode isEqual:@"frontier_after_down"])
            {
                FrontierDrain(feedback,probe,screen,&now);Observe(feedback,screen);swipe=Choice(model,screen);
                Check([swipe.act isEqual:@"SWIPE_DOWN"] && [swipe.recoverySource isEqual:@"exploration_cycle"],@"Reach the second direction through actual recovery feedback");
                CoreExecute(feedback,swipe,screen,log);
            }
            PGElementNode *fresh=CoreNode(@"new.optional",@"Inspect additional section",220);fresh.rect=(PGElementRect){220,650,100,44};
            PGStepScreen *expanded=[mode isEqual:@"route_after_up"] ? full : CoreScreen(screen.activity,[screen.nodes arrayByAddingObject:fresh]);
            FrontierDrain(feedback,probe,expanded,&now);Observe(feedback,expanded);
            Check([model.planningState.pageKey isEqual:origin] && model.graph.transitions.count==edges,
                @"The optional candidate must preserve page identity and cannot manufacture navigation");
            Check([[model valueForKey:@"explorationEscapeStage"] unsignedIntegerValue]>0,@"Priority must be tested with the recovery ladder still retained");
            PGOperate *next=Choice(model,expanded);
            Check([next.act isEqual:@"CLICK"] && ![next.recoverySource isEqual:@"exploration_cycle"],@"Reachable work wins over the next recovery stage");
            if(destination)
                Check([[model valueForKey:@"routeExpected"] isEqual:destination] && [PGElementQuery nodeForOperate:next inNodes:expanded.nodes]==nodes[0],@"Reappearing earned route must lead to its still-untried remote frontier");
            else Check([PGElementQuery nodeForOperate:next inNodes:expanded.nodes]==fresh,@"The new same-family candidate must be selected");
            row[@"passed"]=@YES;
        }
        @catch(NSException *exception) {row[@"passed"]=@NO;row[@"reason"]=exception.reason ?: exception.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    }
    return rows;
}
