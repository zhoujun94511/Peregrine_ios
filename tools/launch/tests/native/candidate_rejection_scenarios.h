#pragma once

static NSDictionary *CRLast(PGPreparationLog *log)
{
    for(NSDictionary *row in log.rows.reverseObjectEnumerator)
        if([row[@"event_type"] isEqual:@"candidate_preparation"]) return row;
    return @{};
}
static void CRGeometry(NSDictionary *fields,PGElementNode *target,PGElementNode *blocker,NSString *test)
{
    Check([fields[@"reason"] isEqual:@"target_covered"],@"Existing geometric refusal must remain unchanged");
    NSArray *names=@[@"candidate",@"blocker"],*nodes=@[target,blocker];
    for(NSUInteger i=0;i<2;i++)
    {
        PGElementNode *node=nodes[i];
        NSDictionary *expected=@{@"type":node.type?:@"",@"label":node.label?:@"",@"identifier":node.identifier?:@"",
            @"rect":@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)]};
        Check([fields[names[i]] isEqual:expected],@"Diagnostic must describe the complete actual pair, including the blocker's type, identity and geometry");
    }
    Check([fields[@"overlap_test"] isEqual:test] && [fields[@"evidence_basis"] isEqual:@"geometry_only"] &&
          [fields[@"actual_receiver_known"] isEqual:@NO],@"Geometry must never be represented as a proven touch receiver");
    Check([fields[@"candidate"][@"rect"] isEqual:@[@(target.rect.left),@(target.rect.top),@(target.rect.width),@(target.rect.height)]],
          @"Diagnostic geometry must retain the refused candidate's original region");
}
static NSArray *PGCandidateRejectionScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    for(NSString *mode in @[@"center",@"intersection",@"clear_center",@"owned_decoration",@"no_stale_pair",@"same_named_blockers"])
    {
        NSMutableDictionary *row=[@{@"name":[@"candidate_rejection_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            PGResetTestTransport();PGElementNode *a=PDNode(@"Ordinary branch",20),*cover=PDNode(@"Independent panel",45);
            cover.rect=(PGElementRect){45,210,25,25};cover.enabled=@NO;
            if([mode isEqual:@"intersection"]) {a.type=@"Image";cover.rect=(PGElementRect){20,200,8,8};}
            if([mode isEqual:@"clear_center"]) cover.rect=(PGElementRect){20,200,8,8};
            if([mode isEqual:@"owned_decoration"])
            {
                a.ownership=[PGNodeOwnership ownershipWithGeneration:@"current" path:@"0/1" ownerPath:nil];
                cover.type=@"Image";cover.label=@"";cover.enabled=@YES;
                cover.ownership=[PGNodeOwnership ownershipWithGeneration:@"current" path:@"0/1/0" ownerPath:@"0/1"];
            }
            NSArray *nodes=@[a,cover];
            if([mode isEqual:@"same_named_blockers"])
            {
                PGElementNode *corner=PDNode(cover.label,20);corner.enabled=@NO;corner.identifier=@"panel.corner";
                corner.rect=(PGElementRect){20,200,8,8};cover.identifier=@"panel.center";a.identifier=@"ordinary.branch";
                nodes=@[a,corner,cover];
            }
            PGTargetReadiness *ready=[PGTargetReadiness new];__block NSDictionary *last=nil;
            ready.eventHandler=^(NSDictionary *fields){last=fields;};PGOperate *op=[PGOperate clickOnNode:a];
            BOOL allowed=[@[@"clear_center",@"owned_decoration"] containsObject:mode];
            Check([ready prepareOperate:op sourceNodes:nodes observedNodes:nodes activity:@"Generic.Main" readable:YES now:1]==
                (allowed?PGTargetReadinessWait:PGTargetReadinessCancelled),@"Diagnostics cannot change geometric preparation eligibility");
            if(allowed)
            {
                Check(last[@"blocker"]==nil,@"Allowed preparation must not inherit a cancelled pair");
                Check([ready prepareOperate:op sourceNodes:nodes observedNodes:nodes activity:@"Generic.Main" readable:YES now:1.1]==PGTargetReadinessReady,
                    @"Clear center and proven owned decorations retain their normal two-observation path");
            }
            else CRGeometry(last,a,cover,[mode isEqual:@"intersection"]?@"frame_intersection":@"bound_center");
            if([mode isEqual:@"no_stale_pair"])
            {
                [ready interrupt];PGOperate *unsupported=[PGOperate new];unsupported.act=@"BACK";
                [ready prepareOperate:unsupported sourceNodes:nodes observedNodes:nodes activity:@"Generic.Main" readable:YES now:2];
                Check([last[@"reason"] isEqual:@"unsupported"] && last[@"blocker"]==nil && last[@"overlap_test"]==nil,
                    @"The next non-geometric refusal must not reuse the old pair");
            }
            Check(PGTestQueryCount==0 && PGTestElementSnapshotCount==0 && PGTestHittableReadCount==0 && PGTestTapCount==0,
                @"Preparation descriptions must use current in-memory geometry without device access or input");row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        [results addObject:row];
    }
    for(NSUInteger index=0;index<2;index++)
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[NSString stringWithFormat:@"candidate_rejection_original_frame_%lu",(unsigned long)index]} mutableCopy];
        @try
        {
            NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_CANDIDATE_REJECTION_FIXTURE"];
            NSDictionary *fixture=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
            Check([fixture[@"frames"] count]==2,@"Both actual snapshot observations must be supplied");
            PGStepScreen *s=SCScreen(fixture[@"frames"][index][@"payload"]);
            Check([s.source isEqual:@"snapshot"] && s.usePoints && s.hierarchyInspected,@"Execution request trees are not ordinary observations");
            PGElementNode *a=nil,*b=nil;
            for(PGElementNode *n in s.nodes)
            {
                if([n.type isEqual:@"Button"] && n.rect.left==0 && n.rect.top==0 && n.rect.width==119) a=n;
                if([n.type isEqual:@"Image"] && n.rect.left==334 && n.rect.top==541) b=n;
            }
            Check(a && b,@"Original geometry must locate the recorded refused and alternative controls");
            r=PDSetup();RSObserve(r,s);[r.feedback finishStep];RSObserve(r,s);
            CPBias(r.model,s,a,b);PGOperate *op=Choice(r.model,s);
            Check([PGElementQuery nodeForOperate:op inNodes:s.nodes]!=a,@"Original refused geometry must remain excluded from ordinary selection");
            NSDictionary *event=CRLast(r.log);BOOL found=NO;
            for(NSDictionary *sample in event[@"rejection_samples"])
                if([sample[@"candidate"][@"label"] isEqual:a.label])
                {Check([sample[@"overlap_test"] isEqual:@"bound_center"] && [sample[@"evidence_basis"] isEqual:@"geometry_only"],@"Original conflict retains its actual geometric branch");found=YES;}
            Check(found,@"The original ignored candidate must be attributable in selection diagnostics");
            r.model.selector.target=b.label;PGOperate *alternative=Choice(r.model,s);
            Check([PGElementQuery nodeForOperate:alternative inNodes:s.nodes]==b,@"A usable alternative remains selectable");
            PDPlay(r,alternative,s);Check(PGTestTapCount==1,@"Only the freshly prepared alternative gets an actual input receipt");
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        @finally {if(r) {row[@"events"]=r.log.rows?:@[];RSClose(r);}}
        [results addObject:row];
    }
    for(NSString *mode in @[@"bounded_cache",@"observation_boundary",@"protected_boundary",@"source_boundary",@"bounded_strings",@"mixed_cache"])
    {
        PGRouteScenario *r=nil;NSMutableDictionary *row=[@{@"name":[@"candidate_rejection_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            r=PDSetup();NSMutableArray *nodes=[NSMutableArray new],*targets=[NSMutableArray new];
            // The limit falls inside an emoji surrogate pair. Truncation
            // must stay serializable, not just satisfy an NSString length.
            NSString *longText=[[@"Ordinary" stringByPaddingToLength:127 withString:@"x" startingAtIndex:0]
                stringByAppendingString:@"😀extra ordinary text"];
            for(NSUInteger i=0;i<70;i++)
            {
                PGElementNode *a=PDNode([mode isEqual:@"bounded_strings"]?longText:[NSString stringWithFormat:@"Section %lu",(unsigned long)i],20+(NSInteger)(i%5)*110);
                a.rect=(PGElementRect){a.rect.left,100+(NSInteger)(i/5)*70,80,44};
                a.identifier=[NSString stringWithFormat:@"ordinary.%lu",(unsigned long)i];
                if([mode isEqual:@"bounded_strings"]) a.identifier=[longText stringByAppendingFormat:@"%lu",(unsigned long)i];
                PGElementNode *cover=PDNode(@"Independent panel",a.rect.left+30);cover.rect=(PGElementRect){a.rect.left+30,a.rect.top+10,20,24};cover.enabled=@NO;
                [nodes addObject:a];if(![mode isEqual:@"mixed_cache"] || i%2==0) [nodes addObject:cover];[targets addObject:a];
            }
            PGStepScreen *s=CoreScreen(@"Generic.Main",nodes);s.observationID=@"first-real-capture-token";s.captureStartedAt=12.5;
            // This is a bounded callback contract test, not a claim that the
            // synthetic 70-control surface represents a real Gate scene.
            Observe(r.feedback,s);
            if([mode isEqual:@"mixed_cache"])
            {
                // Exercise cache hits BEFORE the cap could hide a missing
                // allowed-result cache entry behind an unknown return.
                for(NSUInteger pass=0;pass<3;pass++)
                {
                    for(NSUInteger i=0;i<12;i++) r.model.selector.nodePreparationRejection(targets[i],@"CLICK");
                    r.model.selector.preparationPreferenceHandler(@{@"stage":@"contract_probe",@"reason_counts":@{}});
                    NSDictionary *partial=CRLast(r.log);
                    Check([partial[@"observation_preview_count"] integerValue]==12 && [partial[@"rejection_samples"] count]==6 &&
                        [partial[@"rejection_samples_omitted"] integerValue]==0,@"Both allowed and refused previews must hit cache before the 64-budget limit can mask a miss");
                }
            }
            for(NSUInteger i=0;i<targets.count;i++)
            {
                NSString *reason=r.model.selector.nodePreparationRejection(targets[i],@"CLICK");
                if([mode isEqual:@"mixed_cache"] && i<64)
                    Check(i%2==0?[reason isEqual:@"target_covered"]:reason==nil,@"Mixed cache must preserve both actual refusal and no-immediate-refusal results");
            }
            r.model.selector.preparationPreferenceHandler(@{@"stage":@"contract_probe",@"reason_counts":@{}});
            NSDictionary *first=CRLast(r.log);NSArray *samples=first[@"rejection_samples"];
            Check([first[@"observation_preview_count"] integerValue]==64 && samples.count==8 &&
                [first[@"rejection_samples_omitted"] integerValue]==([mode isEqual:@"mixed_cache"]?24:56),@"Only checked refusals count; allowed entries and the six unknown entries cannot increase omitted");
            Check([first[@"observation_id"] isEqual:s.observationID] && [first[@"source"] isEqual:s.source] &&
                [first[@"capture_started_at"] isEqual:@12.5] && [first[@"rejection_samples_scope"] isEqual:@"current_observation_preview"],
                @"Samples must carry the current observation provenance independently of pool reason counts");
            for(NSUInteger j=0;j<3;j++)
            {
                for(PGElementNode *n in targets) r.model.selector.nodePreparationRejection(n,@"CLICK");
                r.model.selector.preparationPreferenceHandler(@{@"stage":@"contract_probe",@"reason_counts":@{}});
                NSDictionary *again=CRLast(r.log);
                Check([again[@"rejection_samples"] isEqual:samples] && [again[@"rejection_samples_omitted"] isEqual:first[@"rejection_samples_omitted"]] &&
                    [again[@"observation_preview_count"] isEqual:first[@"observation_preview_count"]],@"Cache hits and repeated publication cannot create new refusals or omitted samples");
            }
            if([mode isEqual:@"bounded_strings"])
                for(NSDictionary *sample in samples)
                    Check([sample[@"candidate"][@"label"] length]<=128 && [sample[@"candidate"][@"identifier"] length]<=128 &&
                        [sample[@"candidate"][@"type"] length]<=64 &&
                        [NSJSONSerialization dataWithJSONObject:sample options:0 error:NULL]!=nil,@"Descriptions retain bounded serializable scalar values only");
            if(![@[@"bounded_cache",@"bounded_strings",@"mixed_cache"] containsObject:mode])
            {
                if([mode isEqual:@"protected_boundary"])
                {
                    PGOverlayDecision *decision=[PGOverlayDecision new];decision.action=PGOverlayActionOperate;decision.outcomeScene=@"paywall";
                    [r.feedback observeProtectedDecision:decision];
                    Check(r.model.selector.nodePreparationRejection(targets[0],@"CLICK")==nil,@"A protected boundary exposes no old ordinary preview");
                    NSUInteger count=r.log.rows.count;r.model.selector.preparationPreferenceHandler(@{@"stage":@"contract_probe"});
                    Check(r.log.rows.count==count,@"Protection cannot publish the previous ordinary samples");
                }
                PGElementNode *next=PDNode(@"New ordinary branch",20),*cover=PDNode(@"New independent panel",50);
                cover.rect=(PGElementRect){50,210,20,24};cover.enabled=@NO;
                PGStepScreen *fresh=CoreScreen(s.activity,@[next,cover,PDNode(@"Clear branch",220)]);
                if([mode isEqual:@"source_boundary"]) fresh.source=@"stub";
                fresh.observationID=@"second-real-capture-token";fresh.captureStartedAt=13.5;Observe(r.feedback,fresh);
                Check([r.model.selector.nodePreparationRejection(next,@"CLICK") isEqual:@"target_covered"],@"Fresh observation recomputes its own current refusal");
                r.model.selector.preparationPreferenceHandler(@{@"stage":@"contract_probe",@"reason_counts":@{}});
                NSDictionary *after=CRLast(r.log);
                Check([after[@"observation_id"] isEqual:fresh.observationID] && [after[@"source"] isEqual:fresh.source] &&
                    [after[@"rejection_samples"] count]==1 && [after[@"rejection_samples_omitted"] integerValue]==0 &&
                    [after[@"observation_preview_count"] integerValue]==1,@"Observation/source/protection boundaries must reset the whole cache and sample accounting");
                CRGeometry([after[@"rejection_samples"] firstObject],next,cover,@"bound_center");
            }
            Check(PGTestQueryCount==0 && PGTestElementSnapshotCount==0 && PGTestHittableReadCount==0 && PGTestTapCount==0,
                @"Candidate diagnostic callbacks add no device access or ordinary input");row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        @finally {if(r) {row[@"events"]=r.log.rows?:@[];RSClose(r);}}
        [results addObject:row];
    }
    return results;
}
