#import "PGExplorationState.h"

// Saved complete pre-gap device frames are inputs only. Production still owns
// choice, readiness, final binding, execution receipt, feedback and graph state.
static PGElementNode *PRTarget(NSArray *nodes, NSDictionary *fields)
{
    NSArray *r=fields[@"pos"];PGElementNode *found=nil;
    for(PGElementNode *n in [PGElementNode flattenedNodes:nodes])
        if(r.count==4 && n.rect.left==[r[0] integerValue] && n.rect.top==[r[1] integerValue] &&
           n.rect.width==[r[2] integerValue] && n.rect.height==[r[3] integerValue])
        { if(found) return nil; found=n; }
    return found;
}
static NSArray *PRLayout(NSString *type, BOOL named, NSUInteger anchors, BOOL row)
{
    NSMutableArray *nodes=[NSMutableArray new];
    for(NSUInteger i=0;i<anchors;i++)
    {
        PGElementNode *n=CoreNode([NSString stringWithFormat:@"anchor.%lu",(unsigned long)i],@"Open",20+i*24);
        n.rect=(PGElementRect){20+(NSInteger)(i%10)*32,100+(NSInteger)(i/10)*45,20,20};[nodes addObject:n];
    }
    for(NSUInteger i=0;i<2;i++)
    {
        PGElementNode *n=CoreNode(named ? @"shared" : @"",named ? @"Repeated" : @"",40);
        n.type=type;n.rect=(PGElementRect){40,300+(NSInteger)i*100,30,30};
        if(row)
        {
            PGElementNode *cell=[PGElementNode new];cell.type=@"Cell";cell.identifier=[NSString stringWithFormat:@"row.%lu",(unsigned long)i];
            cell.label=@"";cell.visible=YES;cell.rect=(PGElementRect){0,290+(NSInteger)i*100,300,60};cell.children=@[];[nodes addObject:cell];
        }
        [nodes addObject:n];
    }
    return nodes;
}
static void PRMove(NSArray *nodes, NSInteger displacement)
{
    for(PGElementNode *n in nodes) if([n.identifier isEqual:@"shared"] ||
        (n.identifier.length==0 && n.label.length==0 && ![n.type isEqual:@"Cell"]))
    {PGElementRect r=n.rect;r.left+=displacement;n.rect=r;}
}
static NSArray *PGPlanningReceiptScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(void))=^(NSString *name,void (^body)(void)) {
        @try {PGResetTestTransport();body();[results addObject:@{@"name":name,@"passed":@YES}];}
        @catch(NSException *e) {[results addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason ?: e.name}];}
    };
    scenario(@"planning_receipt_old_lifecycle_delivery",^{
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;
        log.clock=^NSTimeInterval{return now;};PGModel *m=[PGModel new];m.skipRestart=YES;
        [m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
        NSArray *nodes=PRLayout(@"Image",YES,10,NO);PGStepScreen *screen=CoreScreen(@"Generic.Host",nodes);
        Observe(f,screen);PGOperate *launch=[PGOperate new];launch.act=@"START";
        Check([f prepareOperate:launch screen:screen]==PGTargetReadinessReady,@"A current lifecycle command follows real preparation");
        PGExecutionReceipt *old=CoreInject(f,launch,screen,log,NO);
        Observe(f,screen);CPBias(m,screen,nodes[0],nil);PGOperate *next=Choice(m,screen);
        Check([f prepareOperate:next screen:screen]==PGTargetReadinessWait,@"A fresh ordinary choice must wait after the actual launch");
        [f noteExecution:launch result:PGOperateResultSuccess screen:screen receipt:old];
        Check(f.pendingOperate==next && [m valueForKey:@"latestOperate"]==next,
            @"An old lifecycle receipt cannot interrupt the new ordinary plan");
        [f finishStep];now+=.6;Observe(f,screen);
        Check([f prepareOperate:next screen:screen]==PGTargetReadinessReady,@"The new prepared input survives old lifecycle delivery");
        PGExecutionReceipt *current=CoreInject(f,next,screen,log,NO);NSUInteger attributed=0;
        for(NSDictionary *e in log.rows) if([e[@"execution_id"] isEqual:current.executionID] && [e[@"attempt_recorded"] boolValue]) attributed++;
        Check(PGTestLaunchCount==1 && PGTestTapCount==1 && attributed==1,@"One real launch and one real input retain separate current receipts");
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    });
    for(NSNumber *fails in @[@NO,@YES])
        scenario([@"planning_receipt_old_injected_delivery_" stringByAppendingString:fails.boolValue?@"failed":@"success"],^{
            NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;
            log.clock=^NSTimeInterval{return now;};PGModel *m=[PGModel new];m.skipRestart=YES;
            [m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
            NSArray *nodes=PRLayout(@"Image",YES,10,NO);PGStepScreen *screen=CoreScreen(@"Generic.Host",nodes);
            Observe(f,screen);CPBias(m,screen,nodes[0],nil);PGOperate *first=Choice(m,screen);
            PGTestInjectionFailures=fails.boolValue?1:0;
            PGExecutionReceipt *old=CoreExecute(f,first,screen,log);now+=.6;Observe(f,screen);
            CPBias(m,screen,nodes[1],nodes[0]);PGOperate *next=Choice(m,screen);
            Check([f prepareOperate:next screen:screen]==PGTargetReadinessWait,@"A new independent candidate must be waiting before duplicate delivery");
            NSUInteger records=log.rows.count;
            for(NSUInteger i=0;i<3;i++) [f noteExecution:first result:fails.boolValue?PGOperateResultExecutionFailed:PGOperateResultSuccess screen:screen receipt:old];
            Check(f.pendingOperate==next && [m valueForKey:@"latestOperate"]==next,
                @"An old attempted receipt must not discard the current waiting choice");
            Check(log.rows.count==records,@"Duplicate attempted delivery cannot spend preparation, model or outcome budgets");
            [f finishStep];now+=.6;Observe(f,screen);
            Check([f prepareOperate:next screen:screen]==PGTargetReadinessReady,@"The new choice must keep its own readiness and origin");
            PGExecutionReceipt *current=CoreInject(f,next,screen,log,NO);NSUInteger attributed=0;
            for(NSDictionary *e in log.rows) if([e[@"execution_id"] isEqual:current.executionID] && [e[@"attempt_recorded"] boolValue]) attributed++;
            Check(PGTestTapCount==2 && attributed==1 && m.graph.transitions.count==0,
                @"Only two real inputs may consume their own attempts without fake navigation");
            [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
        });
    for(NSString *act in @[@"CLICK",@"DOUBLE_TAP",@"LONG_PRESS"])
        for(NSString *mode in @[@"known",@"recovered_identity",@"finite_event"])
            scenario([NSString stringWithFormat:@"planning_receipt_independent_preference_%@_%@",act,mode],^{
                NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
                PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;
                log.clock=^NSTimeInterval{return now;};PGModel *m=[PGModel new];m.skipRestart=YES;
                PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
                PGElementNode *node=CoreNode(@"open",@"Open",20);PGStepScreen *screen=CoreScreen(@"Generic.Host",@[node]);
                BOOL unknown=[mode isEqual:@"recovered_identity"];screen.hierarchyInspected=!unknown;
                PGPreference *preference=[PGPreference new];
                NSDictionary *body=@{@"act":act,@"name":node.type,@"id":node.identifier,@"text":node.label,
                    @"pos":@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)]};
                NSString *command=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:body options:0 error:NULL] encoding:NSUTF8StringEncoding];
                if([mode isEqual:@"finite_event"])
                    [preference loadEvents:@[@{@"times":@1,@"require":@[@"Open"],@"actions":@[@"once"]}]
                        actions:@[@{@"name":@"once",@"cmd":command}]];
                else [preference addCommand:command matchingText:@"Open"];
                Observe(f,screen);
                PGOperate *op=[PGOperateChoice operateForNodes:screen.nodes tree:@"{\"source\":\"xcui-snapshot-tree\"}"
                    cycle:[PGActionCycle new] model:m preference:preference session:nil activity:screen.activity actionSource:0 screen:screen.screenSize];
                Check([op.restartSource isEqual:@"preference_command"] && [op.act isEqual:act],@"The production preference path must create the independent command");
                Check([f prepareOperate:op screen:screen]==PGTargetReadinessWait,@"Independent commands retain first-frame preparation");
                [f finishStep];now+=.6;screen.hierarchyInspected=YES;Observe(f,screen);
                Check(m.planningState!=nil && f.pendingOperate==op && [f prepareOperate:op screen:screen]==PGTargetReadinessReady,
                    @"An independent command with a stable target must not be cancelled for lacking a model choice origin");
                PGExecutionReceipt *receipt=CoreInject(f,op,screen,log,NO);
                Check(receipt.injectionAttempted && m.graph.transitions.count==0 && m.pendingPlanningExecutionID==nil,
                    @"Independent input must execute without inventing a model attempt or graph edge");
                if([mode isEqual:@"finite_event"])
                    Check([preference decisionForNodes:screen.nodes activity:screen.activity screenSize:screen.screenSize].kind==PGPreferenceDecisionNone,
                        @"The once-only event must be consumed exactly once and its actual input must not be lost");
                for(NSDictionary *e in log.rows) Check(![e[@"reason"] isEqual:@"planning_origin_unavailable"] && ![e[@"attempt_recorded"] boolValue],
                    @"Independent commands cannot consume the model's preparation failure or semantic attempt budget");
                [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
            });
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_PLANNING_RECEIPT_FIXTURE"];
    NSDictionary *saved=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    for(NSUInteger index=0;index<3;index++) scenario([NSString stringWithFormat:@"planning_receipt_recorded_wait_%lu",(unsigned long)index],^{
        Check([saved[@"samples"] count]==3,@"The three unmodified real pre-gap device inputs are required");
        NSDictionary *sample=saved[@"samples"][index];NSError *error=nil;
        PGStepScreen *before=[PGObservationTrace screenFromFrame:sample[@"choice_frame"][@"payload"][@"frame"] error:&error];
        PGStepScreen *ready=[PGObservationTrace screenFromFrame:sample[@"execution_frame"][@"payload"][@"frame"] error:&error];
        Check(before && ready && !error,@"Real complete frames must roundtrip through the production codec");
        PGElementNode *target=PRTarget(before.nodes,sample[@"execution_input"][@"payload"][@"operate"]);
        Check(target!=nil,@"Exactly the recorded target must be selected from its source frame");
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
        PGModel *m=[PGModel new];m.skipRestart=YES;[m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
        Observe(f,before);CPBias(m,before,target,nil);PGOperate *op=Choice(m,before);
        Check(op.rect.left==target.rect.left && op.rect.top==target.rect.top,@"Production choice reproduces the saved target");
        PGState *origin=m.graph.states.lastObject;
        Check([f prepareOperate:op screen:before]==PGTargetReadinessWait,@"First observation cannot inject");
        [f finishStep];now+=.7;Observe(f,ready);
        Check([f prepareOperate:op screen:ready]==PGTargetReadinessReady,@"Stable local target remains ready despite unrelated node motion");
        PGExecutionReceipt *receipt=CoreInject(f,op,ready,log,NO);
        Check(receipt.injectionAttempted && ![[m.graph unexploredActionIDsForState:origin] containsObject:op.actionID],
            @"The actual receipt must consume the selected source frontier even when observation changes during readiness");
        for(NSDictionary *e in log.rows) Check(![e[@"reason"] isEqual:@"stale_execution"],@"The recorded coherent page must not lose its real execution as stale");
        now+=.2;Observe(f,ready);
        Check(![m.planningOutcome[@"result"] isEqual:@"navigation"] && m.graph.transitions.count==0,@"Moving repeated controls cannot create a navigation edge");
        CPBias(m,ready,PRTarget(ready.nodes,sample[@"execution_input"][@"payload"][@"operate"]),nil);
        Check(![Choice(m,ready).actionID isEqual:op.actionID],@"Next choice must reach another unattempted action");
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    });
    for(NSString *mode in @[@"named_images",@"named_buttons",@"anonymous",@"row",@"valued",@"sparse",@"whole_layout",@"changed_semantics",@"changed_count"])
        scenario([@"planning_page_correspondence_" stringByAppendingString:mode],^{
            BOOL positive=[@[@"named_images",@"named_buttons"] containsObject:mode];
            NSArray *nodes=PRLayout([mode isEqual:@"valued"] ? @"Slider" : ([mode isEqual:@"named_buttons"]?@"Button":@"Image"),
                ![mode isEqual:@"anonymous"],[mode isEqual:@"sparse"]?2:20,[mode isEqual:@"row"]);
            if([mode isEqual:@"whole_layout"])
                for(PGElementNode *n in nodes) {n.identifier=@"shared";n.label=@"Repeated";}
            PGExplorationStateMemory *memory=[PGExplorationStateMemory new];PGExplorationState *first=[memory observeNodes:nodes activity:@"Generic.Host"];
            PGElementNode *stable=nodes.firstObject;NSString *stableAction=[first actionKeyForNode:stable];
            PRMove(nodes,35);
            if([mode isEqual:@"changed_semantics"]) ((PGElementNode *)nodes.firstObject).label=@"Different";
            if([mode isEqual:@"changed_count"]) nodes=[nodes subarrayWithRange:NSMakeRange(0,nodes.count-2)];
            PGExplorationState *next=[memory observeNodes:nodes activity:@"Generic.Host"];
            Check(positive ? [first.pageKey isEqual:next.pageKey] : ![first.pageKey isEqual:next.pageKey],
                @"Only a complete, strongly anchored named non-row motion correspondence may retain the family");
            if(positive)
            {
                Check([stableAction isEqual:[next actionKeyForNode:stable]],@"Stable independent targets retain their attempt identity");
                for(PGElementNode *n in nodes) if([n.identifier isEqual:@"shared"])
                    Check([next actionKeyForNode:n]==nil,@"Family correspondence never grants a moved duplicate target identity");
                PRMove(nodes,-35);next=[memory observeNodes:nodes activity:@"Generic.Host"];
                Check([first.pageKey isEqual:next.pageKey],@"Returning to the original target anchors must retain the family");
                for(PGElementNode *n in nodes) if([n.identifier isEqual:@"shared"])
                    Check([[first actionKeyForNode:n] isEqual:[next actionKeyForNode:n]],@"Motion must never rewrite retained target geometry");
            }
        });
    scenario(@"planning_page_duplicate_translation_requires_independent_support",^{
        NSMutableArray *nodes=[NSMutableArray new];
        for(NSUInteger i=0;i<100;i++)
        {
            PGElementNode *n=CoreNode(@"shared",@"Repeated",20+(NSInteger)i*32);
            n.rect=(PGElementRect){20+(NSInteger)i*32,100,20,20};[nodes addObject:n];
        }
        PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
        PGExplorationState *first=[memory observeNodes:nodes activity:@"Generic.Host"];PRMove(nodes,29);
        PGExplorationState *next=[memory observeNodes:nodes activity:@"Generic.Host"];
        Check(![first.pageKey isEqual:next.pageKey],@"Nearest-neighbor coincidences in a translated repeated group are not independent fixed page support");
    });
    scenario(@"planning_page_partial_duplicate_motion_does_not_relabel_occurrences",^{
        NSMutableArray *nodes=[PRLayout(@"Image",YES,30,NO) mutableCopy];
        [nodes removeObjectsInRange:NSMakeRange(30,2)];
        for(NSUInteger i=0;i<3;i++)
        {
            PGElementNode *n=CoreNode(@"shared",@"Repeated",20+(NSInteger)i*40);
            n.rect=(PGElementRect){20+(NSInteger)i*40,400,20,20};[nodes addObject:n];
        }
        PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
        PGExplorationState *first=[memory observeNodes:nodes activity:@"Generic.Host"];
        for(NSUInteger i=30;i<33;i++)
        {PGElementNode *n=nodes[i];PGElementRect r=n.rect;r.left=i==32?200:r.left+40;n.rect=r;}
        PGExplorationState *next=[memory observeNodes:nodes activity:@"Generic.Host"];
        Check([first.pageKey isEqual:next.pageKey],@"Thirty independent fixed controls can retain the page family");
        for(NSUInteger i=30;i<33;i++) Check([next actionKeyForNode:nodes[i]]==nil,
            @"Partial group motion cannot transfer an old occurrence's attempt to its neighbor");
    });
    for(NSString *mode in @[@"attempted_stale",@"failed_stale",@"not_injected_stale",@"duplicate_stale",@"protected_boundary",@"replaced_choice"])
        scenario([@"planning_receipt_origin_" stringByAppendingString:mode],^{
            PGModel *m=[PGModel new];m.skipRestart=YES;
            NSMutableArray *events=[NSMutableArray new];m.planningEventHandler=^(NSDictionary *e){[events addObject:e];};
            PGElementNode *a=CoreNode(@"alpha",@"Alpha",20),*b=CoreNode(@"beta",@"Beta",220);
            [m observePlanningNodes:@[a,b] activity:@"Generic.First"];PGOperate *op=[m operateForNodes:@[a,b] activity:@"Generic.First"];
            PGState *origin=m.graph.states.lastObject;NSString *oldID=[op.actionID copy];
            PGElementNode *other=CoreNode(@"other",@"Elsewhere",20);
            [m observePlanningNodes:@[other] activity:@"Generic.Second"];PGState *current=m.graph.states.lastObject;
            if([mode isEqual:@"protected_boundary"]) [m interruptPlanning];
            if([mode isEqual:@"replaced_choice"]) [m operateForNodes:@[other] activity:@"Generic.Second"];
            [m.graph noteAvailableActionIDs:[NSSet setWithObject:oldID] forState:current];
            [events removeAllObjects];
            BOOL attempted=![mode isEqual:@"not_injected_stale"];
            [m notePlanningExecution:op succeeded:attempted && ![mode isEqual:@"failed_stale"] attempted:attempted executionID:@"real-receipt"];
            if([mode isEqual:@"duplicate_stale"]) [m notePlanningExecution:op succeeded:YES attempted:YES executionID:@"real-receipt"];
            BOOL mayConsume=attempted && ![@[@"protected_boundary",@"replaced_choice"] containsObject:mode];
            Check([[m.graph unexploredActionIDsForState:origin] containsObject:oldID]!=mayConsume,
                @"A real current plan attempt belongs only to its frozen origin, including a stale-result receipt");
            Check([[m.graph unexploredActionIDsForState:current] containsObject:oldID],@"Old receipt cannot charge a different current page");
            Check(m.graph.transitions.count==0 && m.pendingPlanningExecutionID==nil,@"Source uncertainty/boundary cannot fabricate navigation or a pending association");
            BOOL boundary=[@[@"protected_boundary",@"replaced_choice"] containsObject:mode];
            Check(events.count==(boundary?0:1),@"A duplicate receipt cannot produce another attribution event");
            if(!boundary) Check([events[0][@"attempt_recorded"] boolValue]==mayConsume && [events[0][@"result"] isEqual:@"unknown"],
                @"Unknown receipt diagnostics must say whether the origin attempt was retained");
        });
    for(NSString *mode in @[@"ambiguous_family",@"uninspected_snapshot",@"interrupted_origin",@"unknown_persists",@"retained_origin",@"known_to_ambiguous",@"known_to_uninspected"])
        scenario([@"planning_receipt_readable_origin_" stringByAppendingString:mode],^{
            NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;
            log.clock=^NSTimeInterval{return now;};
            PGModel *m=[PGModel new];m.skipRestart=YES;[m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
            NSMutableArray *common=[PRLayout(@"Image",YES,10,NO) mutableCopy];
            PGElementNode *target=common.firstObject;target.type=@"Image";
            // Same semantic multiset throughout: preparation scope must not
            // cancel this candidate for an unrelated label/count change.
            PGElementNode *extraA=CoreNode(@"",@"",20),*extraB=CoreNode(@"",@"",26),*extraGap=CoreNode(@"",@"",23);
            extraA.type=extraB.type=extraGap.type=@"Image";
            extraA.rect=(PGElementRect){20,600,20,20};extraB.rect=(PGElementRect){26,600,20,20};
            extraGap.rect=(PGElementRect){23,600,20,20};
            PGStepScreen *a=CoreScreen(@"Generic.Host",[common arrayByAddingObject:extraA]);
            PGStepScreen *b=CoreScreen(@"Generic.Host",[common arrayByAddingObject:extraB]);
            PGStepScreen *gap=CoreScreen(@"Generic.Host",[common arrayByAddingObject:extraGap]);
            BOOL retain=[mode isEqual:@"retained_origin"], interrupted=[mode isEqual:@"interrupted_origin"];
            BOOL unknown=[mode isEqual:@"unknown_persists"];
            BOOL loses=[mode hasPrefix:@"known_to_"];
            if([mode isEqual:@"ambiguous_family"] || [mode isEqual:@"known_to_ambiguous"])
            {
                Observe(f,a);Check(m.planningState!=nil,@"First real family must be readable");[f finishStep];
                Observe(f,b);Check(m.planningState!=nil,@"A second distinct family must be readable");[f finishStep];
            }
            else if(!retain) gap.hierarchyInspected=NO;
            PGStepScreen *choiceScreen=(retain || interrupted || loses) ? a : gap;
            Observe(f,choiceScreen);
            Check((m.planningState!=nil)==(retain || interrupted || loses),@"The real observation boundary must reproduce known/unknown choice origin");
            CPBias(m,choiceScreen,target,nil);PGOperate *old=Choice(m,choiceScreen);
            Check(old.rect.left==target.rect.left && old.rect.top==target.rect.top,@"The generic source target must be selected");
            Check([f prepareOperate:old screen:choiceScreen]==PGTargetReadinessWait,@"The source choice waits before any input");
            [f finishStep];now+=.6;
            if(loses)
            {
                Observe(f,gap);
                Check(m.planningState==nil && f.pendingOperate==nil,@"Losing a known semantic origin must release the waiting plan before local readiness injects it");
                Check([f prepareOperate:old screen:gap]==PGTargetReadinessCancelled && PGTestTapCount==0,
                    @"The cancelled semantic plan cannot silently become a visual attempt");
                CPBias(m,gap,common[1],target);
                PGOperate *visual=Choice(m,gap);
                Check(visual!=old && ![visual.stateID hasPrefix:@"e1:"],@"An unknown page must still allow a new guarded visual choice");
                CoreExecute(f,visual,gap,log);
                Check(PGTestTapCount==1 && m.graph.transitions.count==0,@"A new visual input cannot fabricate semantic navigation");
                [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];return;
            }
            if(interrupted)
            {
                Observe(f,gap);Check(m.planningState==nil && f.pendingOperate==nil,
                    @"An unavailable semantic capture must release the old known-origin plan");
                [f finishStep];now+=.1;
            }
            if(unknown)
            {
                Observe(f,gap);
                Check(m.planningState==nil && f.pendingOperate==old && [f prepareOperate:old screen:gap]==PGTargetReadinessReady,
                    @"Persistently unknown observations must retain the existing guarded visual path");
                CoreInject(f,old,gap,log,NO);
                Check(PGTestTapCount==1 && m.graph.states.count==0 && m.graph.transitions.count==0,
                    @"Unknown execution cannot fabricate semantic attempts or navigation");
                [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];return;
            }
            Observe(f,a);
            Check(m.planningState!=nil,@"An independently admitted current observation restores the semantic planner");
            if(retain)
            {
                Check(f.pendingOperate==old && [f prepareOperate:old screen:a]==PGTargetReadinessReady,
                    @"An intact frozen semantic origin must retain its prepared candidate");
                CoreInject(f,old,a,log,NO);
            }
            else
            {
                Check(f.pendingOperate==nil,@"A waiting choice without a semantic origin must be replanned before injection on a now-readable page");
                Check([f prepareOperate:old screen:a]==PGTargetReadinessCancelled && PGTestTapCount==0,
                    @"The old unknown-origin candidate cannot acquire the new page's preparation permission");
                CPBias(m,a,target,nil);PGOperate *planned=Choice(m,a);
                Check(planned!=old && [planned.actionID hasPrefix:@"e1:"],@"The next choice must use the current shared semantic action identity");
                PGState *origin=m.graph.states.lastObject;
                CoreExecute(f,planned,a,log);
                Check(![[m.graph unexploredActionIDsForState:origin] containsObject:planned.actionID],
                    @"Only the new real injection may consume its frozen frontier");
                NSUInteger cancellations=0;for(NSDictionary *e in log.rows)
                    if([e[@"event_type"] isEqual:@"preparation_budget"] && [e[@"stage"] isEqual:@"cancelled"] &&
                        [e[@"reason"] isEqual:@"planning_origin_unavailable"]) cancellations++;
                Check(cancellations==1,@"The origin boundary must emit one identified finite preparation failure");
            }
            Check(PGTestTapCount==1 && m.graph.transitions.count==0,@"Replanning must inject once and cannot fabricate navigation");
            for(NSDictionary *e in log.rows) Check(![e[@"reason"] isEqual:@"stale_execution"],@"The admitted receipt must retain its actual choice origin");
            [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
        });
    for(NSNumber *loses in @[@NO,@YES])
    scenario([@"planning_receipt_readable_origin_churn_is_bounded_" stringByAppendingString:loses.boolValue?@"loss":@"recovery"],^{
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;
        log.clock=^NSTimeInterval{return now;};PGModel *m=[PGModel new];m.skipRestart=YES;
        [m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
        NSArray *nodes=PRLayout(@"Image",YES,10,NO);PGStepScreen *gap=CoreScreen(@"Generic.Host",nodes),*ready=CoreScreen(@"Generic.Host",nodes);
        gap.hierarchyInspected=NO;PGBlockRecovery *guard=[PGBlockRecovery new];PGOperate *recovery=nil;
        for(NSUInteger i=0;i<8 && recovery==nil;i++)
        {
            PGStepScreen *source=loses.boolValue?ready:gap,*next=loses.boolValue?gap:ready;
            Observe(f,source);CPBias(m,source,nodes[i],nil);PGOperate *op=Choice(m,source);
            Check([f prepareOperate:op screen:source]==PGTargetReadinessWait,@"Each source candidate initially waits without input");
            [f finishStep];now+=.6;Observe(f,next);
            Check(f.pendingOperate==nil,@"Every missing-origin candidate must be released before injection");
            recovery=[f recoveryForSignature:@"same" guard:guard allowsRestart:NO];
            [f finishStep];now+=.1;
        }
        Check([recovery.act isEqual:@"BACK"] && [recovery.recoverySource isEqual:@"preparation_budget"] && PGTestTapCount==0,
            @"Repeated semantic uncertainty must reach the existing finite preparation escape, never an unbounded replan or invented progress");
        Check(m.graph.transitions.count==0,@"Uninjected cancellation cannot create navigation");
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    });
    scenario(@"planning_receipt_continuous_twenty_independent_frontiers",^{
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
        PGModel *m=[PGModel new];m.skipRestart=YES;[m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
        NSArray *nodes=PRLayout(@"Image",YES,20,NO);PGStepScreen *screen=CoreScreen(@"Generic.Host",nodes);
        NSMutableSet *attempted=[NSMutableSet new];
        for(NSUInteger i=0;i<20;i++)
        {
            Observe(f,screen);PGElementNode *target=nodes[i];CPBias(m,screen,target,nil);PGOperate *op=Choice(m,screen);
            Check(op.rect.left==target.rect.left && op.rect.top==target.rect.top,@"The real frontier chooses the next independently reachable branch");
            Check(![attempted containsObject:op.actionID],@"Unrelated repeated-node motion must not reselect a real attempted branch");
            Check([f prepareOperate:op screen:screen]==PGTargetReadinessWait,@"Each point action keeps bounded two-observation readiness");
            [f finishStep];now+=.6;PRMove(nodes,i%2==0?35:-35);Observe(f,screen);
            Check([f prepareOperate:op screen:screen]==PGTargetReadinessReady,@"Stable selected target remains locally prepared");
            CoreInject(f,op,screen,log,NO);[attempted addObject:op.actionID];
            now+=.2;Observe(f,screen);
            Check([m.planningOutcome[@"result"] isEqual:@"unchanged"] && m.graph.transitions.count==0,
                @"Twenty real unchanged injections must consume attempts without fabricated navigation or progress");
            [f finishStep];
        }
        Check(attempted.count==20 && PGTestTapCount==20,@"Known independent branches require twenty actual unique injections");
        for(NSUInteger i=0;i<20;i++)
        {
            Observe(f,screen);CPBias(m,screen,nodes[i],nil);PGOperate *next=Choice(m,screen);
            Check(![attempted containsObject:next.actionID],@"Historical attempts remain excluded on returning to all original anchors");
            [m cancelUninjectedOperate:next];[f finishStep];
        }
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    });
    return results;
}
