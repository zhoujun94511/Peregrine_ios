#pragma once

static PGNodeOwnership *RCPath(NSString *generation,NSString *path)
{return [PGNodeOwnership ownershipWithGeneration:generation path:path ownerPath:nil];}
static PGStepScreen *RCScreen(NSString *generation,NSString *title,NSString *background)
{
    PGElementNode *cell=PDNode(@"",0);cell.type=@"Cell";cell.identifier=@"stable.row";
    cell.rect=(PGElementRect){0,120,390,180};cell.clickable=cell.interactive=NO;cell.ownership=RCPath(generation,@"0/2");
    PGElementNode *target=CoreNode(@"ordinary.play",@"Open",40);target.ownership=RCPath(generation,@"0/2/0");
    PGElementNode *caption=PDNode(title,180);caption.type=@"StaticText";caption.clickable=caption.interactive=NO;
    caption.rect=(PGElementRect){180,140,160,30};caption.ownership=RCPath(generation,@"0/2/1");
    PGElementNode *outside=PDNode(background,160);outside.type=@"StaticText";outside.clickable=outside.interactive=NO;
    outside.rect=(PGElementRect){160,250,180,30};outside.ownership=RCPath(generation,@"0/1/0");
    return CoreScreen(@"Generic.Rows",@[cell,target,caption,outside]);
}
static NSArray *PGRowContextScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"outside_text",@"real_recycle",@"missing_label_ancestry",@"mixed_generation",@"duplicate_label_path",
        @"duplicate_target_path",@"duplicate_row_path",@"target_not_descendant",@"missing_target_ancestry",@"missing_row_ancestry",
        @"numeric_prefix",@"raw_path_moves",@"actionable_cover",@"moving_budget",@"protected_boundary",@"source_boundary",
        @"external_identity_only",@"row_label_recycle",@"mixed_row_generation",
        @"missing_internal_ancestry",@"mixed_internal_generation",@"duplicate_internal_path"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"row_context_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGResetTestTransport();PGStepScreen *before=RCScreen(@"capture-A",@"Item A",@"Background one");
            PGStepScreen *after=RCScreen(@"capture-B",[mode isEqual:@"real_recycle"]?@"Item B":@"Item A",@"Background two");
            PGElementNode *a=before.nodes[1],*b=after.nodes[1],*label=after.nodes[3],*cell=after.nodes[0];
            if([mode isEqual:@"external_identity_only"])
            {
                before.nodes[0].identifier=cell.identifier=@"";before.nodes[2].label=after.nodes[2].label=@"";
                before.nodes[3].label=@"Project A";label.label=@"Project B";
            }
            if([mode isEqual:@"row_label_recycle"]) {before.nodes[0].label=@"Item A";cell.label=@"Item B";}
            if([mode isEqual:@"mixed_row_generation"]) cell.ownership=RCPath(@"old-capture",@"0/2");
            if([mode isEqual:@"missing_label_ancestry"]) label.ownership=nil;
            if([mode isEqual:@"mixed_generation"]) label.ownership=RCPath(@"old-capture",@"0/1/0");
            if([mode isEqual:@"missing_internal_ancestry"]) after.nodes[2].ownership=nil;
            if([mode isEqual:@"mixed_internal_generation"]) after.nodes[2].ownership=RCPath(@"old-capture",@"0/2/1");
            if([mode isEqual:@"target_not_descendant"]) b.ownership=RCPath(@"capture-B",@"0/3/0");
            if([mode isEqual:@"missing_target_ancestry"]) b.ownership=nil;
            if([mode isEqual:@"missing_row_ancestry"]) cell.ownership=nil;
            if([mode hasPrefix:@"duplicate_"])
            {
                PGElementNode *duplicate=PDNode(@"Hidden duplicate",350);duplicate.visible=NO;duplicate.clickable=duplicate.interactive=NO;
                duplicate.ownership=[mode isEqual:@"duplicate_target_path"]?b.ownership:([mode isEqual:@"duplicate_row_path"]?cell.ownership:
                    ([mode isEqual:@"duplicate_internal_path"]?after.nodes[2].ownership:label.ownership));
                after.nodes=[after.nodes arrayByAddingObject:duplicate];
            }
            if([mode isEqual:@"numeric_prefix"]) label.ownership=RCPath(@"capture-B",@"0/20/0");
            if([mode isEqual:@"raw_path_moves"])
            {
                cell.ownership=RCPath(@"capture-B",@"0/6/2");b.ownership=RCPath(@"capture-B",@"0/6/2/0");
                after.nodes[2].ownership=RCPath(@"capture-B",@"0/6/2/1");
            }
            if([mode isEqual:@"actionable_cover"])
            {
                PGElementNode *cover=PDNode(@"Independent overlay",65);cover.rect=(PGElementRect){65,210,25,25};
                cover.ownership=RCPath(@"capture-B",@"0/1/1");after.nodes=[after.nodes arrayByAddingObject:cover];
            }
            if([@[@"protected_boundary",@"source_boundary"] containsObject:mode])
            {
                r=PDSetup();RSObserve(r,before);[r.feedback finishStep];RSObserve(r,before);r.model.selector.target=a.identifier;
                PGOperate *op=Choice(r.model,before);
                Check([r.feedback prepareOperate:op screen:before]==PGTargetReadinessWait,@"Ordinary scoped row begins with a real waiting plan");
                [r.feedback finishStep];
                if([mode isEqual:@"protected_boundary"])
                {PGOverlayDecision *d=[PGOverlayDecision new];d.action=PGOverlayActionOperate;d.outcomeScene=@"paywall";[r.feedback observeProtectedDecision:d];}
                else after.source=@"stub";
                RSObserve(r,after);
                Check(r.feedback.pendingOperate==nil,@"Protection or source change still cancels the old scoped row plan");
                Check(PGTestTapCount==0 && PGTestQueryCount==0,@"Ancestry never grants input across a boundary");
            }
            else
            {
                PGTargetReadiness *ready=[PGTargetReadiness new];__block NSDictionary *last=nil;
                ready.eventHandler=^(NSDictionary *e){last=e;};PGOperate *op=[PGOperate clickOnNode:a];
                Check([ready prepareOperate:op sourceNodes:before.nodes observedNodes:before.nodes activity:before.activity readable:YES now:1]==PGTargetReadinessWait,
                    @"Source row cannot be ready on its first observation");
                if([mode isEqual:@"moving_budget"]) b.rect=(PGElementRect){55,200,80,44};
                PGTargetReadinessStatus status=[ready prepareOperate:op sourceNodes:before.nodes observedNodes:after.nodes activity:after.activity readable:YES now:1.1];
                BOOL allow=[@[@"outside_text",@"numeric_prefix",@"raw_path_moves"] containsObject:mode];
                if(allow)
                {
                    Check(status==PGTargetReadinessReady,@"Known external text must not replace the current row's unchanged semantic identity");
                    Check([last[@"row_context"][@"source_basis"] isEqual:@"same_observation_ancestry"] &&
                        [last[@"row_context"][@"observed_excluded_labels"] integerValue]>0,@"The actual readiness event must attribute the bounded ancestry exclusion");
                }
                else if([mode isEqual:@"moving_budget"])
                {
                    Check(status==PGTargetReadinessWait,@"Excluding unrelated text does not stabilize a moving target");
                    PGStepScreen *third=RCScreen(@"capture-C",@"Item A",@"Background three");third.nodes[1].rect=(PGElementRect){70,200,80,44};
                    Check([ready prepareOperate:op sourceNodes:before.nodes observedNodes:third.nodes activity:third.activity readable:YES now:1.2]==PGTargetReadinessCancelled &&
                        [last[@"reason"] isEqual:@"target_unstable"] && [last[@"observations"] integerValue]==3,@"Unrelated text changes cannot renew the three-observation preparation budget");
                }
                else Check(status==PGTargetReadinessCancelled && [last[@"reason"] isEqual:([mode isEqual:@"actionable_cover"]?@"target_covered":@"row_changed")],
                    @"True replacement, uncertain ancestry and actionable overlaps retain conservative cancellation");
                Check(PGTestTapCount==0 && PGTestQueryCount==0 && PGTestElementSnapshotCount==0 && PGTestHittableReadCount==0,
                    @"Row context reasoning has no device access and is not an input permit");
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        @finally {if(r){row[@"events"]=r.log.rows?:@[];RSClose(r);}}
        [rows addObject:row];
    }
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_ROW_CONTEXT_FIXTURE"];
    NSDictionary *fixture=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
    for(NSUInteger index=0;index<7;index++)
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[NSString stringWithFormat:@"row_context_recorded_%lu",(unsigned long)index]} mutableCopy];
        @try
        {
            Check([fixture[@"windows"] count]==7,@"All original preparation/cancellation windows must be available");
            NSDictionary *window=fixture[@"windows"][index];PGStepScreen *before=SCScreen(window[@"original_preparation_frame"][@"payload"]);
            PGStepScreen *after=SCScreen(window[@"original_cancellation_frame"][@"payload"]);
            NSArray *rect=nil;for(NSDictionary *e in window[@"event_window"])
                if([e[@"event_type"] isEqual:@"preparation_budget"] && [e[@"reason"] isEqual:@"row_changed"]) {rect=e[@"target"];break;}
            PGElementNode *target=nil;for(PGElementNode *n in before.nodes)
                if([n.type isEqual:@"Button"] && [@[@(n.rect.left),@(n.rect.top),@(n.rect.width),@(n.rect.height)] isEqual:rect]) target=n;
            Check(target!=nil && [before.source isEqual:@"snapshot"] && before.usePoints,@"Locate the exact original ordinary source target without rewriting its semantic evidence");
            r=PDSetup();RSObserve(r,before);[r.feedback finishStep];RSObserve(r,before);r.model.selector.target=target.label;
            CPBias(r.model,before,target,nil);PGOperate *op=Choice(r.model,before);
            Check([PGElementQuery nodeForOperate:op inNodes:before.nodes]==target,@"Actual Model/Selector must choose the original eligible target");
            Check([r.feedback prepareOperate:op screen:before]==PGTargetReadinessWait,@"Original source begins its bounded wait");
            [r.feedback finishStep];RSObserve(r,after);
            Check([r.feedback prepareOperate:op screen:after]==PGTargetReadinessReady,@"Original external subtitle change must not cancel the unchanged scoped row");
            NSDictionary *readyEvent=nil;for(NSDictionary *e in r.log.rows.reverseObjectEnumerator)
                if([e[@"event_type"] isEqual:@"target_readiness"] && [e[@"phase"] isEqual:@"ready"]) {readyEvent=e;break;}
            Check(op.actionID.length>0 && [readyEvent[@"row_context"][@"action_id"] isEqual:op.actionID],@"Scoped readiness diagnostics must retain the actual Model action identity for later receipt attribution");
            PGExecutionReceipt *receipt=CoreInject(r.feedback,op,after,r.log,NO);
            Check(receipt.injectionAttempted && PGTestTapCount==1,@"Only the actual freshly bound Player target earns an injection receipt");
            NSUInteger attempts=0;for(NSDictionary *e in r.log.rows)
                if([e[@"event_type"] isEqual:@"exploration_planning"] && [e[@"execution_id"] isEqual:receipt.executionID] && [e[@"attempt_recorded"] boolValue]) attempts++;
            Check(attempts==1,@"The new row preparation must retain exact-once model attempt accounting");
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        @finally {if(r){row[@"events"]=r.log.rows?:@[];RSClose(r);}}
        [rows addObject:row];
    }
    return rows;
}
