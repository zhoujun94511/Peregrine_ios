#pragma once
#import "PGPreparationBudget.h"

// Original recorded frames plus generic ancestry transformations. Never replace
// the production identity/readiness implementation or feed a fabricated receipt.
static PGStepScreen *SCScreen(NSDictionary *record)
{
    NSError *error=nil;
    PGStepScreen *screen=[PGObservationTrace screenFromFrame:record[@"frame"] error:&error];
    Check(screen!=nil && error==nil,@"Original scope frames must pass the production codec");return screen;
}
static NSArray *SCNodes(NSString *mode,BOOL images)
{
    NSMutableArray *nodes=[NSMutableArray new];
    for(NSUInteger i=0;i<8;i++)
    {
        PGElementNode *button=CoreNode([NSString stringWithFormat:@"control.%lu",(unsigned long)i],
            [NSString stringWithFormat:@"Section %lu",(unsigned long)i],20);
        button.rect=(PGElementRect){20,70+(NSInteger)i*70,220,40};
        button.ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:[NSString stringWithFormat:@"0/%lu",(unsigned long)i] ownerPath:nil];
        [nodes addObject:button];
    }
    if(!images) return nodes;
    for(NSUInteger i=0;i<2;i++)
    {
        PGElementNode *owner=nodes[i];
        PGElementNode *image=CoreNode(@"",@"Different visual state",5);image.type=@"Image";
        // A clipped/overflowing child is not an owner's interchangeable locator.
        image.rect=(PGElementRect){5,owner.rect.top,250,40};
        image.ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:[NSString stringWithFormat:@"0/%lu/0",(unsigned long)i]
            ownerPath:owner.ownership.fields[@"path"]];
        if([mode isEqual:@"missing_owner"]) image.ownership=nil;
        if([mode isEqual:@"other_generation"]) image.ownership=[PGNodeOwnership ownershipWithGeneration:@"old" path:[NSString stringWithFormat:@"0/%lu/0",(unsigned long)i] ownerPath:owner.ownership.fields[@"path"]];
        if([mode isEqual:@"independent_id"]) image.identifier=[NSString stringWithFormat:@"independent.%lu",(unsigned long)i];
        if([mode isEqual:@"independent_value"]) image.value=@"Selected";
        if([mode isEqual:@"scrollable"]) image.scrollable=YES;
        if([mode isEqual:@"nested_button"]) image.type=@"Button";
        if([mode isEqual:@"controller_conflict"]) image.controller=@"Other.Controller";
        if([mode isEqual:@"enabled_conflict"]) image.enabled=@NO;
        if([mode isEqual:@"hidden_owner"]) owner.visible=NO;
        if([mode isEqual:@"duplicate_owner"]) [nodes addObject:owner];
        if([mode isEqual:@"duplicate_child"]) [nodes addObject:image];
        [nodes addObject:image];
    }
    return nodes;
}
static NSArray *PGPreparationScopeScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_PREPARATION_SCOPE_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *rows=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(PGPreparationLog *))=^(NSString *name,void (^body)(PGPreparationLog *)) {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];NSMutableDictionary *row=[@{@"name":[@"preparation_scope_" stringByAppendingString:name]} mutableCopy];
        @try {body(log);row[@"passed"]=@YES;} @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    scenario(@"recorded_family_and_target_continuity",^(PGPreparationLog *log) {
        Check([fixture[@"frames"] count]==7,@"All seven consecutive original frames are required");
        PGExplorationStateMemory *memory=[PGExplorationStateMemory new];NSString *page=nil,*action=nil;
        for(NSDictionary *record in fixture[@"frames"])
        {
            PGStepScreen *s=SCScreen(record);PGExplorationState *state=[memory observeNodes:s.nodes activity:s.activity];
            PGElementNode *target=nil;for(PGElementNode *n in s.nodes) if(n.rect.left==242 && n.rect.top==225 && [n.type isEqual:@"Image"]) target=n;
            Check(state && target && [state actionKeyForNode:target],@"The original unchanged target keeps a specific action identity");
            if(page) Check([page isEqual:state.pageKey] && [action isEqual:[state actionKeyForNode:target]],@"Two owned animation images cannot renew the whole page or unrelated target");
            page=state.pageKey;action=[state actionKeyForNode:target];
        }
    });
    for(NSString *mode in @[@"recorded_scope",@"recorded_continuous_player"])
        scenario(mode,^(PGPreparationLog *log) {
            Check([fixture[@"frames"] count]==7,@"Original frames are mandatory");
            PGStepScreen *a=SCScreen(fixture[@"frames"][4]),*b=SCScreen(fixture[@"frames"][5]);
            if([mode isEqual:@"recorded_scope"])
            {
                PGPreparationBudget *budget=[[PGPreparationBudget alloc] initWithClock:^NSTimeInterval{return 100;}];
                [budget observeNodes:a.nodes activity:a.activity source:a.source readable:YES];
                Check(![budget observeNodes:b.nodes activity:b.activity source:b.source readable:YES],@"Owned image disappearance cannot reset the ordinary preparation scope");return;
            }
            __block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
            PGModel *m=[PGModel new];m.skipRestart=YES;[m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            for(PGStepScreen *s in @[a,b]) Check([[PGOverlayGate new] decisionForScreen:s application:app].action==PGOverlayActionNone,@"Real gates must admit each original frame");
            Observe(f,a);PGElementNode *target=nil;for(PGElementNode *n in a.nodes) if(n.rect.left==242 && n.rect.top==225 && [n.type isEqual:@"Image"]) target=n;
            Check(target!=nil,@"Recorded independent target exists");CPBias(m,a,target,nil);PGOperate *op=Choice(m,a);
            Check(op.rect.left==242 && op.rect.top==225,@"The actual selector must select the unchanged original target");
            Check([f prepareOperate:op screen:a]==PGTargetReadinessWait,@"The first real observation must wait");[f finishStep];now+=1;Observe(f,b);
            Check(f.pendingOperate==op && [f prepareOperate:op screen:b]==PGTargetReadinessReady,@"An unrelated owned animation cannot cancel the second observation");
            CoreInject(f,op,b,log,NO);NSUInteger attempts=0;
            for(NSDictionary *r in log.rows) if([r[@"event_type"] isEqual:@"exploration_planning"] && [r[@"stage"] isEqual:@"execution"] && [r[@"attempted"] boolValue]) attempts++;
            Check(attempts==1,@"The actual injected plan must retain exactly one origin attempt");
        });
    for(NSString *mode in @[@"valid",@"missing_owner",@"other_generation",@"independent_id",@"independent_value",@"scrollable",@"nested_button",@"controller_conflict",@"enabled_conflict",@"hidden_owner",@"duplicate_owner",@"duplicate_child"])
        scenario([@"ancestry_" stringByAppendingString:mode],^(PGPreparationLog *log) {
            NSArray *a=SCNodes(mode,YES),*b=SCNodes(mode,NO);PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
            PGExplorationState *before=[memory observeNodes:a activity:@"Generic.Host"],*after=[memory observeNodes:b activity:@"Generic.Host"];
            PGPreparationBudget *budget=[[PGPreparationBudget alloc] initWithClock:^NSTimeInterval{return 100;}];
            [budget observeNodes:a activity:@"Generic.Host" source:@"snapshot" readable:YES];BOOL changed=[budget observeNodes:b activity:@"Generic.Host" source:@"snapshot" readable:YES];
            BOOL same=before && after && [before.pageKey isEqual:after.pageKey];
            Check([mode isEqual:@"valid"] ? (same && !changed) : (!same && changed),@"Only unique current ancestry without independent semantics may affect layout grouping");
            if([mode isEqual:@"valid"])
            {
                PGElementNode *image=a[8],*owner=a[0];
                Check([before actionKeyForNode:image] && ![[before actionKeyForNode:image] isEqual:[before actionKeyForNode:owner]],@"A layout relationship never grants its owner's action identity");
                // The existing static same-owner shortcut is deliberately not
                // changed here. Continuous cases below guard NEW occlusion.
            }
        });
    for(NSString *mode in @[@"unrelated_move",@"unrelated_disappear",@"unrelated_owner_jitter",@"new_relationship",@"changed_label",@"changed_owner",@"covering_move",@"covering_reappear",@"pending_image_new_owner",@"becomes_redundant_label",@"becomes_redundant_geometry",@"becomes_redundant_other_owner",@"becomes_redundant_count_offset",@"becomes_redundant_passive",@"source_boundary",@"unknown_boundary",@"protected_boundary"])
        scenario([@"continuous_" stringByAppendingString:mode],^(PGPreparationLog *log) {
            __block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
            PGModel *m=[PGModel new];m.skipRestart=YES;[m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return now;}];
            NSArray *aa=SCNodes(@"valid",![mode isEqual:@"new_relationship"]),*bb=SCNodes(@"valid",![mode isEqual:@"unrelated_disappear"]);
            PGStepScreen *a=CoreScreen(@"Generic.Host",aa),*b=CoreScreen(@"Generic.Host",bb);
            BOOL covering=[mode hasPrefix:@"covering_"];PGElementNode *target=covering ? aa[0] : aa[7];
            if([mode isEqual:@"covering_move"])
            {((PGElementNode *)aa[8]).rect=(PGElementRect){300,70,80,40};((PGElementNode *)bb[8]).rect=(PGElementRect){90,70,80,40};}
            if([mode isEqual:@"unrelated_move"]) ((PGElementNode *)bb[8]).rect=(PGElementRect){300,70,80,40};
            if([mode isEqual:@"unrelated_owner_jitter"]) ((PGElementNode *)bb[0]).rect=(PGElementRect){22,70,220,40};
            if([mode hasPrefix:@"becomes_redundant_"])
            {
                ((PGElementNode *)aa[8]).rect=(PGElementRect){300,70,80,40};
                ((PGElementNode *)bb[8]).rect=(PGElementRect){90,70,80,40};
                ((PGElementNode *)bb[8]).label=((PGElementNode *)bb[0]).label;
                if([mode isEqual:@"becomes_redundant_geometry"]) ((PGElementNode *)aa[8]).label=((PGElementNode *)aa[0]).label;
                if([mode isEqual:@"becomes_redundant_passive"])
                {((PGElementNode *)bb[8]).clickable=NO;((PGElementNode *)bb[8]).interactive=NO;}
                if([mode isEqual:@"becomes_redundant_other_owner"])
                {
                    ((PGElementNode *)bb[8]).ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:@"0/1/1" ownerPath:@"0/1"];
                    ((PGElementNode *)bb[8]).label=((PGElementNode *)bb[1]).label;
                    ((PGElementNode *)bb[8]).rect=(PGElementRect){90,140,80,40};
                }
                if([mode isEqual:@"becomes_redundant_count_offset"])
                {
                    PGElementNode *r=CoreNode(@"",((PGElementNode *)aa[0]).label,90);r.type=@"Image";r.rect=(PGElementRect){90,70,80,40};
                    r.ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:@"0/0/1" ownerPath:@"0/0"];
                    aa=[aa arrayByAddingObject:r];a=CoreScreen(@"Generic.Host",aa);
                }
            }
            if([mode isEqual:@"changed_label"]) ((PGElementNode *)bb[8]).label=@"Different business content";
            if([mode isEqual:@"changed_owner"]) ((PGElementNode *)bb[8]).ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:@"0/2/0" ownerPath:@"0/2"];
            if([mode isEqual:@"pending_image_new_owner"])
            {target=aa[8];target.ownership=nil;target.label=@"Unique child drawing";((PGElementNode *)bb[8]).label=target.label;((PGElementNode *)aa[8]).rect=(PGElementRect){300,70,60,40};((PGElementNode *)bb[8]).rect=(PGElementRect){302,70,60,40};}
            if([mode isEqual:@"covering_reappear"])
            {Observe(f,a);[f finishStep];a=CoreScreen(@"Generic.Host",SCNodes(@"valid",NO));target=a.nodes[0];}
            Observe(f,a);CPBias(m,a,target,nil);
            if([mode isEqual:@"pending_image_new_owner"]) m.selector.target=target.label;
            PGOperate *op=Choice(m,a);m.selector.target=nil;
            Check(op.rect.left==target.rect.left && op.rect.top==target.rect.top,@"A real selector choice must reproduce the intended pending target");
            Check([f prepareOperate:op screen:a]==PGTargetReadinessWait,@"Start the original bounded readiness wait");[f finishStep];now+=.5;
            if([mode isEqual:@"source_boundary"]) b.source=@"stub";
            if([mode isEqual:@"unknown_boundary"]) {b.hierarchyUnread=YES;b.nodes=@[];}
            if([mode isEqual:@"protected_boundary"])
            {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"paywall";[f observeProtectedDecision:d];}
            Observe(f,b);
            BOOL safe=[mode hasPrefix:@"unrelated_"];
            if(safe)
            {
                Check(f.pendingOperate==op && [f prepareOperate:op screen:b]==PGTargetReadinessReady,@"Only an unaffected current target can finish its same wait");
                CoreInject(f,op,b,log,NO);Check(PGTestTapCount==1,@"An admitted unchanged target executes exactly once");
            }
            else
            {
                if([mode isEqual:@"protected_boundary"])
                {Check(f.pendingOperate==nil && PGTestTapCount==0,@"Protected admission discards the pending ordinary choice; Runner never reuses it");return;}
                Check(f.pendingOperate==nil && [f prepareOperate:op screen:b]==PGTargetReadinessCancelled && PGTestTapCount==0,@"New semantics, owner, target-region changes or real boundaries cancel before input");
                for(NSDictionary *r in log.rows) Check(![r[@"attempt_recorded"] boolValue],@"A cancelled drawing exception cannot consume a semantic attempt");
            }
        });
    scenario(@"noninteractive_owner_keeps_only_operable_image",^(PGPreparationLog *log) {
        NSArray *nodes=SCNodes(@"valid",YES);PGElementNode *owner=nodes[0],*image=nodes[8];
        owner.clickable=owner.interactive=NO;
        PGExplorationState *state=[[PGExplorationStateMemory new] observeNodes:@[owner,image] activity:@"Generic.Host"];
        Check(state && [state actionKeyForNode:image],@"An inoperable wrapper cannot make its only operable child disappear from the page model");
    });
    return rows;
}
