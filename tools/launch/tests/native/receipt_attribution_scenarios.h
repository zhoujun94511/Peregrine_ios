// Full saved frames from independently identified, unrecorded device inputs.
// The actual model chooses, readiness spans observations, and Player supplies
// a new receipt. No historical result is injected as a fresh device outcome.
static void PGReceiptUnownedImages(PGStepScreen *screen)
{
    NSArray *flat=[PGElementNode flattenedNodes:screen.nodes];
    for(PGElementNode *node in flat)
        if((([node.type isEqual:@"Image"] || [node.type isEqual:@"Icon"])) &&
           [PGNodeOwnership controlOwningRedundantDecoration:node inNodes:flat]==nil) node.ownership=nil;
}
static BOOL PGReceiptHistoryLosesOrigin(NSArray *history, NSDictionary *sample)
{
    PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
    for(NSDictionary *frame in history)
    {
        PGStepScreen *screen=[PGObservationTrace screenFromFrame:frame error:NULL];
        PGReceiptUnownedImages(screen);
        [memory observeNodes:screen.nodes activity:screen.activity];
    }
    PGStepScreen *before=[PGObservationTrace screenFromFrame:sample[@"choice_frame"] error:NULL];
    PGStepScreen *ready=[PGObservationTrace screenFromFrame:sample[@"execution_frame"] error:NULL];
    PGReceiptUnownedImages(before);PGReceiptUnownedImages(ready);
    PGExplorationState *origin=[memory observeNodes:before.nodes activity:before.activity];
    // Identity algorithms may legitimately change hashes. The guard contract
    // is a known origin followed by genuine ambiguity, not a historical hash.
    return origin!=nil &&
        [memory observeNodes:ready.nodes activity:ready.activity]==nil;
}
static NSArray *PGReceiptAttributionScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_RECEIPT_ATTRIBUTION_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    for(NSUInteger index=0;index<4;index++)
    for(NSString *mode in @[@"control",@"history",@"unowned_history"])
    {
        BOOL withHistory=![mode isEqual:@"control"],unowned=[mode isEqual:@"unowned_history"];
        NSString *name=[NSString stringWithFormat:@"receipt_attribution_real_%lu_%@",(unsigned long)index,mode];
        @try {
            PGResetTestTransport();Check([fixture[@"samples"] count]==4,@"All four saved device counterexamples are required");
            NSDictionary *sample=fixture[@"samples"][index];NSError *error=nil;
            PGStepScreen *before=[PGObservationTrace screenFromFrame:sample[@"choice_frame"] error:&error];
            PGStepScreen *ready=[PGObservationTrace screenFromFrame:sample[@"execution_frame"] error:&error];
            Check(before && ready && !error,@"Saved complete observations must pass the production codec");
            if(unowned) {PGReceiptUnownedImages(before);PGReceiptUnownedImages(ready);}
            PGElementNode *target=PRTarget(before.nodes,sample[@"operate"]);Check(target!=nil,@"Saved source target must be unique");
            NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];__block NSTimeInterval now=100;
            log.clock=^NSTimeInterval{return now;};PGModel *model=[PGModel new];model.skipRestart=YES;
            [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
            for(NSDictionary *frame in withHistory ? sample[@"history_frames"] : @[])
            {
                PGStepScreen *past=[PGObservationTrace screenFromFrame:frame error:&error];
                Check(past && !error,@"Every historical admitted observation must decode");
                if(unowned) PGReceiptUnownedImages(past);
                [model observePlanningNodes:past.nodes activity:past.activity];
            }
            Observe(feedback,before);CPBias(model,before,target,nil);PGOperate *op=Choice(model,before);
            Check(model.planningState!=nil,@"The saved source choice must have a readable semantic origin");
            NSString *frozenOrigin=[model.planningState.pageKey copy];
            Check(op.rect.left==target.rect.left && op.rect.top==target.rect.top,@"Actual choice must reproduce the saved target");
            Check([feedback prepareOperate:op screen:before]==PGTargetReadinessWait,@"The first point observation cannot inject");
            [feedback finishStep];now+=.9;Observe(feedback,ready);
            if(unowned)
            {
                Check(PGReceiptHistoryLosesOrigin(sample[@"history_frames"],sample),@"Without original image ancestry, the reduced witness must retain real identity ambiguity");
                Check(model.planningState==nil,@"The saved continuous history must reproduce actual identity ambiguity");
                Check(feedback.pendingOperate==nil &&
                    [feedback prepareOperate:op screen:ready]==PGTargetReadinessCancelled && PGTestTapCount==0,
                    @"A semantic choice that loses its origin must be cancelled before input");
                PGOperate *visual=Choice(model,ready);
                Check(visual!=op && ![visual.stateID hasPrefix:@"e1:"],@"Replanning on unknown observations cannot fabricate a semantic identity");
                PGExecutionReceipt *receipt=CoreExecute(feedback,visual,ready,log);
                Check(PGTestTapCount==1 && model.graph.transitions.count==0,@"Unknown remains usable through one fresh guarded visual input");
                for(NSDictionary *e in log.rows) Check(![e[@"attempt_recorded"] boolValue],@"No semantic attempt was injected or consumed");
                [feedback noteExecution:visual result:PGOperateResultSuccess screen:ready receipt:receipt];
                NSUInteger visualRecords=0;
                for(NSDictionary *e in log.rows) if([e[@"event_type"] isEqual:@"visual_exploration"] &&
                    [e[@"phase"] isEqual:@"attempt"] && [e[@"execution_id"] isEqual:receipt.executionID]) visualRecords++;
                Check(visualRecords==1,@"Each fresh unknown input needs one receipt-linked visual record, including duplicate delivery");
                [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
                [results addObject:@{@"name":name,@"passed":@YES}];continue;
            }
            if(withHistory) Check(model.planningState!=nil,@"Original owned-image history no longer destroys an unrelated stable origin");
            Check([frozenOrigin isEqual:model.planningState.pageKey],@"An attributed prepared input requires the same frozen runtime origin, not merely another known family");
            Check([feedback prepareOperate:op screen:ready]==PGTargetReadinessReady,@"The recorded locally stable target must become ready");
            NSString *state=model.planningState.pageKey ?: @"nil";
            BOOL latest=op==[model valueForKey:@"latestOperate"];
            PGExecutionReceipt *receipt=CoreInject(feedback,op,ready,log,NO);
            for(NSDictionary *e in log.rows) if([e[@"execution_id"] isEqual:receipt.executionID])
                Check(![e[@"reason"] isEqual:@"stale_execution"],@"An attempt recorded before stale detection cannot stand in for stable origin evidence");
            NSUInteger attributed=0;
            for(NSDictionary *e in log.rows) if([e[@"execution_id"] isEqual:receipt.executionID] && [e[@"attempt_recorded"] boolValue]) attributed++;
            Check(attributed==1,[NSString stringWithFormat:@"Each real input needs one attempt (got %lu; current state %@, latest %@)",(unsigned long)attributed,state,latest?@"yes":@"no"]);
            [feedback noteExecution:op result:PGOperateResultSuccess screen:ready receipt:receipt];
            NSUInteger repeated=0;
            for(NSDictionary *e in log.rows) if([e[@"execution_id"] isEqual:receipt.executionID] && [e[@"attempt_recorded"] boolValue]) repeated++;
            Check(repeated==1,@"A duplicate receipt cannot record a second attempt");
            [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
            [results addObject:@{@"name":name,@"passed":@YES}];
        } @catch(NSException *e) {[results addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason ?: e.name}];}
    }
    return results;
}
