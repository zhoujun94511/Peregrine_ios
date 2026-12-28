#pragma once
#import "PGElementGeometry.h"
#import "PGTreeIntegrity.h"

// Compile the identical contracts against the frozen pre-change production.
@interface PGPreparationBudget (PGPreparationCenterContract)
- (BOOL)observeNodes:(NSArray *)nodes activity:(NSString *)activity source:(NSString *)source readable:(BOOL)readable allowsBoundCenter:(BOOL)allowed;
@end
static BOOL PCObserve(PGPreparationBudget *budget,NSArray *nodes,BOOL allowed)
{
    if([budget respondsToSelector:@selector(observeNodes:activity:source:readable:allowsBoundCenter:)])
        return [budget observeNodes:nodes activity:@"Generic.Host" source:@"snapshot" readable:YES allowsBoundCenter:allowed];
    return [budget observeNodes:nodes activity:@"Generic.Host" source:@"snapshot" readable:YES];
}

static NSArray *PGPreparationCenterScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(PGRouteScenario *))=^(NSString *name,void (^body)(PGRouteScenario *)) {
        PGRouteScenario *r=PDSetup();NSMutableDictionary *row=[@{@"name":[@"preparation_center_" stringByAppendingString:name]} mutableCopy];
        @try {body(r);row[@"passed"]=@YES;} @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        row[@"events"]=r.log.rows?:@[];[rows addObject:row];RSClose(r);
    };
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_PREPARATION_CENTER_FIXTURE"];
    NSDictionary *fixture=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
    for(NSUInteger i=0;i<7;i++) scenario([NSString stringWithFormat:@"recorded_%lu",(unsigned long)i],^(PGRouteScenario *r) {
        Check([fixture[@"windows"] count]==7,@"All seven original scope-cancellation windows are mandatory");
        NSDictionary *w=fixture[@"windows"][i];
        PGStepScreen *a=SCScreen(w[@"original_preparation_frame"][@"payload"]),*b=SCScreen(w[@"original_cancellation_frame"][@"payload"]);
        // PGTestRun enriches the admitted foreground frame AFTER capture_end.
        // Keep archived raw evidence unchanged and apply that real boundary here.
        a.activity=b.activity=fixture[@"target_activity"];
        NSArray *rect=w[@"trigger"][@"payload"][@"target"];PGElementNode *target=nil;
        for(PGElementNode *n in a.nodes) if([@[@(n.rect.left),@(n.rect.top),@(n.rect.width),@(n.rect.height)] isEqual:rect] && [n.type isEqual:@"Button"]) target=n;
        Check(target!=nil,@"The original pending Button exists without changing application semantics");
        for(PGStepScreen *s in @[a,b]) Check([r.gate decisionForScreen:s application:r.app].action==PGOverlayActionNone,@"Production protection gates must admit both original observations");
        RSObserve(r,a);[r.feedback finishStep];RSObserve(r,a);CPBias(r.model,a,target,nil);r.model.selector.target=target.label;
        PGOperate *op=Choice(r.model,a);r.model.selector.target=nil;
        Check([PGElementQuery nodeForOperate:op inNodes:a.nodes]==target,@"The production selector chooses the original pending target");
        Check([r.feedback prepareOperate:op screen:a]==PGTargetReadinessWait,@"The original first observation waits without input");
        [r.feedback finishStep];RSObserve(r,b);
        if([w[@"expect_continuation"] boolValue])
        {
            Check(r.feedback.pendingOperate==op && [r.feedback prepareOperate:op screen:b]==PGTargetReadinessReady,@"A current clear bound center must retain the original bounded wait across edge-only animation");
            PGExecutionReceipt *receipt=CoreInject(r.feedback,op,b,r.log,NO);NSUInteger attempts=0;
            for(NSDictionary *e in r.log.rows) if([e[@"event_type"] isEqual:@"exploration_planning"] && [e[@"execution_id"] isEqual:receipt.executionID] && [e[@"attempt_recorded"] boolValue]) attempts++;
            Check(receipt.injectionAttempted && PGTestTapCount==1 && attempts==1,@"Fresh real Player binding must inject and record exactly once");
            NSDictionary *continuity=nil;for(NSDictionary *e in r.log.rows) if([e[@"stage"] isEqual:@"layout_continuity"]) continuity=e;
            Check([continuity[@"action_id"] isEqual:op.actionID] && [continuity[@"edge_overlaps"] integerValue]>0 &&
                [continuity[@"actual_receiver_known"] isEqual:@NO],@"Measured continuity must be attributed to the real plan without inventing receiver evidence");
        }
        else Check(r.feedback.pendingOperate==nil && PGTestTapCount==0,@"A true scope change or current covered center still cancels before input");
    });
    for(NSString *mode in @[@"edge",@"same_owner_edge",@"covered_center",@"source_geometry",@"current_geometry",@"anonymous",@"nonbutton",@"duplicate_source",@"duplicate_current",@"hidden_duplicate",@"duplicate_frame",@"moved_target",@"one_point_move",@"source_context_unknown",@"current_context_unknown",@"unsupported_action",@"source_boundary",@"protected_boundary",@"unknown_boundary",@"changed_label",@"changed_owner",@"label_only_edge",@"label_only_duplicate",@"target_label",@"target_identifier",@"target_controller",@"target_disabled"])
        scenario(mode,^(PGRouteScenario *r) {
            NSArray *aa=SCNodes(@"valid",YES),*bb=SCNodes(@"valid",YES);
            PGElementNode *a=aa[0],*b=bb[0],*imageA=aa[8],*imageB=bb[8];
            imageA.rect=(PGElementRect){300,70,100,32};imageB.rect=(PGElementRect){5,70,100,32};
            if(![mode isEqual:@"same_owner_edge"])
            {
                imageA.ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:@"0/1/1" ownerPath:@"0/1"];
                imageB.ownership=imageA.ownership;
            }
            if([mode isEqual:@"covered_center"]) imageB.rect=(PGElementRect){80,70,100,32};
            if([mode isEqual:@"anonymous"]) {a.identifier=b.identifier=@"";a.label=b.label=@"";}
            if([mode hasPrefix:@"label_only_"]) a.identifier=b.identifier=@"";
            if([mode isEqual:@"nonbutton"]) a.type=b.type=@"Image";
            if([mode isEqual:@"moved_target"]) b.rect=(PGElementRect){80,70,220,40};
            if([mode isEqual:@"one_point_move"]) b.rect=(PGElementRect){21,70,220,40};
            if([mode isEqual:@"source_geometry"]) a.geometry=[PGElementGeometry geometryFromFields:@{@"frame":@[@20,@70,@220,@40],@"clip":@[@20,@70,@220,@40]}];
            if([mode isEqual:@"current_geometry"]) b.geometry=[PGElementGeometry geometryFromFields:@{@"frame":@[@20,@70,@220,@40],@"clip":@[@20,@70,@220,@40]}];
            if([@[@"duplicate_source",@"duplicate_current",@"hidden_duplicate"] containsObject:mode])
            {
                PGElementNode *copy=CoreNode(a.identifier,a.label,280);copy.rect=(PGElementRect){280,600,80,40};
                if([mode isEqual:@"hidden_duplicate"]) {copy.visible=NO;copy.clickable=copy.interactive=NO;}
                if([mode isEqual:@"duplicate_source"]) aa=[aa arrayByAddingObject:copy];else bb=[bb arrayByAddingObject:copy];
            }
            if([mode isEqual:@"duplicate_frame"])
            {PGElementNode *copy=PDNode(@"Independent same-frame sibling",20);copy.rect=b.rect;copy.visible=NO;bb=[bb arrayByAddingObject:copy];}
            if([mode isEqual:@"label_only_duplicate"])
            {PGElementNode *copy=PDNode(b.label,280);copy.rect=(PGElementRect){280,600,80,40};bb=[bb arrayByAddingObject:copy];}
            if([mode isEqual:@"target_label"]) b.label=@"Replaced target content";
            if([mode isEqual:@"target_identifier"]) b.identifier=@"replacement.control";
            if([mode isEqual:@"target_controller"]) b.controller=@"Other.Controller";
            if([mode isEqual:@"target_disabled"]) b.enabled=@NO;
            if([mode isEqual:@"changed_label"]) imageB.label=@"Changed independent content";
            if([mode isEqual:@"changed_owner"]) imageB.ownership=[PGNodeOwnership ownershipWithGeneration:@"snapshot" path:@"0/2/1" ownerPath:@"0/2"];
            PGStepScreen *before=CoreScreen(@"Generic.Host",aa),*after=CoreScreen(@"Generic.Host",bb);
            BOOL safe=[mode isEqual:@"edge"] || [mode isEqual:@"same_owner_edge"] || [mode isEqual:@"label_only_edge"];
            // Probe this exact scope boundary even for candidates the full
            // selector already rejects. This never grants an execution permit.
            PGPreparationBudget *budget=[[PGPreparationBudget alloc] initWithClock:^NSTimeInterval{return PGTestUptime;}];
            PCObserve(budget,aa,![mode isEqual:@"source_context_unknown"]);PGOperate *probe=[PGOperate clickOnNode:a];
            if([mode isEqual:@"unsupported_action"]) probe.act=@"TYPE";
            [budget beginOperate:probe nodes:aa];
            BOOL changed=PCObserve(budget,bb,![mode isEqual:@"current_context_unknown"]);
            if(![@[@"source_boundary",@"protected_boundary",@"unknown_boundary"] containsObject:mode]) Check(changed!=safe,@"Only a unique continuous named Button without geometry narrows the layout overlap test");
            if(!safe && ![@[@"covered_center",@"source_boundary",@"protected_boundary",@"unknown_boundary",@"changed_label",@"changed_owner"] containsObject:mode]) return;
            RSObserve(r,before);[r.feedback finishStep];RSObserve(r,before);CPBias(r.model,before,a,nil);r.model.selector.target=a.identifier;
            PGOperate *op=Choice(r.model,before);Check([PGElementQuery nodeForOperate:op inNodes:aa]==a,@"Continuous test begins with a real production choice");
            Check([r.feedback prepareOperate:op screen:before]==PGTargetReadinessWait,@"The first real observation must wait");[r.feedback finishStep];
            if([mode isEqual:@"source_boundary"]) after.source=@"stub";
            if([mode isEqual:@"unknown_boundary"]) {after.nodes=@[];after.hierarchyUnread=YES;}
            if([mode isEqual:@"protected_boundary"]) {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"paywall";[r.feedback observeProtectedDecision:d];}
            if([mode isEqual:@"unknown_boundary"]) Observe(r.feedback,after);else RSObserve(r,after);
            if(safe)
            {
                Check(r.feedback.pendingOperate==op && [r.feedback prepareOperate:op screen:after]==PGTargetReadinessReady,@"Edge-only image movement preserves the same bounded target readiness");
                PGExecutionReceipt *receipt=CoreInject(r.feedback,op,after,r.log,NO);Check(receipt.injectionAttempted && PGTestTapCount==1,@"A preserved plan still requires final Player binding and one actual injection");
            }
            else Check(r.feedback.pendingOperate==nil && PGTestTapCount==0,@"Source/protection/unknown/content/covered-center changes retain zero-input cancellation");
        });
    for(NSString *mode in @[@"feedback_nonpoint",@"feedback_uninspected",@"feedback_invalid_tree",@"feedback_stub",@"binding_refusal",@"duplicate_receipt",@"fixed_deadline",@"row_replaced",@"double_edge",@"double_covered",@"long_edge",@"long_covered"])
        scenario([@"review_" stringByAppendingString:mode],^(PGRouteScenario *r) {
            NSArray *aa=SCNodes(@"valid",YES),*bb=SCNodes(@"valid",YES);PGElementNode *target=aa[0];
            ((PGElementNode *)aa[8]).rect=(PGElementRect){300,70,100,32};
            ((PGElementNode *)bb[8]).rect=(PGElementRect){[mode hasSuffix:@"_covered"]?80:5,70,100,32};
            PGStepScreen *before=CoreScreen(@"Generic.Host",aa),*after=CoreScreen(before.activity,bb);
            if([mode isEqual:@"row_replaced"])
            {
                NSMutableArray *screens=[NSMutableArray arrayWithArray:@[before,after]];
                for(NSUInteger i=0;i<2;i++)
                {
                    PGStepScreen *s=screens[i];PGElementNode *cell=PDNode(@"",10),*caption=PDNode(i?@"Replacement item":@"Original item",25);
                    cell.type=@"Cell";cell.rect=(PGElementRect){10,60,250,60};caption.type=@"StaticText";caption.rect=(PGElementRect){25,70,100,20};
                    cell.clickable=cell.interactive=caption.clickable=caption.interactive=NO;s.nodes=[s.nodes arrayByAddingObjectsFromArray:@[cell,caption]];
                }
            }
            if([mode isEqual:@"feedback_stub"]) before.source=after.source=@"stub";
            if([mode hasPrefix:@"double_"]) r.mix.forcedGesture=@"DOUBLE_TAP";
            if([mode hasPrefix:@"long_"]) r.mix.forcedGesture=@"LONG_PRESS";
            RSObserve(r,before);[r.feedback finishStep];RSObserve(r,before);CPBias(r.model,before,target,nil);r.model.selector.target=target.identifier;
            PGOperate *op=Choice(r.model,before);Check([PGElementQuery nodeForOperate:op inNodes:before.nodes]==target,@"Review cases retain the real source choice");
            Check([r.feedback prepareOperate:op screen:before]==PGTargetReadinessWait,@"Review starts with the original bounded wait");[r.feedback finishStep];
            if([mode isEqual:@"feedback_nonpoint"]) after.usePoints=NO;
            if([mode isEqual:@"feedback_uninspected"]) after.hierarchyInspected=NO;
            if([mode isEqual:@"feedback_invalid_tree"]) after.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"rect":@1}}];
            if([mode isEqual:@"fixed_deadline"]) PGTestUptime+=3.1;
            // Test the actual caller boundary directly, including contexts
            // Runner normally stops at its earlier Gates. No input is granted.
            if([mode hasPrefix:@"feedback_"]) {PGTestUptime+=.2;Observe(r.feedback,after);}else RSObserve(r,after);
            BOOL rejected=[mode hasPrefix:@"feedback_"] || [mode hasSuffix:@"_covered"];
            if(rejected)
            {
                Check(r.feedback.pendingOperate==nil && PGTestTapCount==0,@"Ineligible caller context or covered center cannot keep a pending input");
                for(NSDictionary *e in r.log.rows) Check(![e[@"stage"] isEqual:@"layout_continuity"],@"Caller restrictions are enforced through real Feedback, not only a direct Budget flag");return;
            }
            PGTargetReadinessStatus status=[r.feedback prepareOperate:op screen:after];
            if([@[@"fixed_deadline",@"row_replaced"] containsObject:mode])
            {
                Check(status==PGTargetReadinessCancelled && PGTestTapCount==0,@"Continuity neither renews the three-second deadline nor replaces row intent");
                NSString *reason=[mode isEqual:@"fixed_deadline"]?@"wait_budget":@"row_changed";BOOL found=NO;
                for(NSDictionary *e in r.log.rows) if([e[@"event_type"] isEqual:@"target_readiness"] && [e[@"reason"] isEqual:reason]) found=YES;
                Check(found,@"The original downstream readiness reason must remain visible");return;
            }
            Check(status==PGTargetReadinessReady,@"A clear center can only continue through complete Readiness");
            BOOL refusal=[mode isEqual:@"binding_refusal"];PGExecutionReceipt *receipt=CoreInject(r.feedback,op,after,r.log,refusal);
            if([mode isEqual:@"duplicate_receipt"]) [r.feedback noteExecution:op result:PGOperateResultSuccess screen:after receipt:receipt];
            NSUInteger attempts=0;for(NSDictionary *e in r.log.rows) if([e[@"event_type"] isEqual:@"exploration_planning"] && [e[@"execution_id"] isEqual:receipt.executionID] && [e[@"attempt_recorded"] boolValue]) attempts++;
            Check(refusal ? (!receipt.injectionAttempted && PGTestTapCount==0 && attempts==0) : (receipt.injectionAttempted && PGTestTapCount==1 && attempts==1),@"Final binding denial remains zero-input; valid gestures and duplicate receipts record exactly one attempt");
        });
    return rows;
}
