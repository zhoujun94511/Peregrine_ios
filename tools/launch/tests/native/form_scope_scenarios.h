// Recorded and adversarial sequences run real classification, form recovery,
// protected permits, Player, receipts and log aggregation. Device acquisition
// and XCTest transport are substituted; this is not a device replay.
static PGStepScreen *FSRecorded(NSDictionary *fixture, NSString *name)
{
    for(NSDictionary *c in fixture[@"cases"])
        if([c[@"name"] isEqual:name])
        {
            NSError *error=nil;
            PGStepScreen *s=[PGObservationTrace screenFromFrame:c[@"frame"] error:&error];
            Check(s!=nil && error==nil,@"Original recorded frame must pass the production codec");
            return s;
        }
    Check(NO,@"Missing recorded form sequence frame");return nil;
}
static PGStepScreen *FSOrdinary(NSArray *nodes)
{
    PGStepScreen *s=CoreScreen(@"Generic.TaskHost",nodes);s.fingerprint=1;s.observationID=NSUUID.UUID.UUIDString;
    return s;
}
static NSArray *FSBackground(void)
{
    NSMutableArray *nodes=[NSMutableArray new];
    for(NSUInteger i=0;i<5;i++)
    {
        PGElementNode *n=CoreNode([NSString stringWithFormat:@"background.%lu",(unsigned long)i],
            [NSString stringWithFormat:@"Reward %lu",(unsigned long)i],280);
        n.rect=(PGElementRect){280,50+(NSInteger)i*100,80,32};[nodes addObject:n];
    }
    return nodes;
}
static PGStepScreen *FSSubmissionForm(NSString *submit, NSString *fieldType, NSArray *background)
{
    PGElementNode *entry=CoreNode(@"task.entry",@"",50);entry.type=fieldType;entry.rect=(PGElementRect){50,300,260,40};
    PGElementNode *send=CoreNode(@"task.submit",submit,50);send.rect=(PGElementRect){50,400,260,44};
    PGElementNode *close=CoreNode(@"task.close",@"Close",180);close.rect=(PGElementRect){180,480,30,30};
    return FSOrdinary([background arrayByAddingObjectsFromArray:@[entry,send,close]]);
}
static PGOperateResult FSExecute(PGOverlayGate *gate, PGOverlayDecision *decision, PGStepScreen *screen,
                                PGPreparationLog *log, BOOL fail, BOOL feedback)
{
    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
    [policy observeDecision:decision scene:@"overlay"];
    PGOperate *ordinary=[PGOperate clickOnNode:CoreNode(@"ordinary",@"Open",40)];
    Check([policy denialForOperate:ordinary nodes:screen.nodes foreground:YES resolveElement:NO]!=nil,
        @"A form decision must retain its dedicated permit and deny ordinary content");
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    XCUIElement *keyboard=[XCUIElement new];keyboard.exists=YES;
    app.keyboards=[XCUIElementQuery new];app.keyboards.allElementsBoundByIndex=@[keyboard];
    PGTestSnapshotNodes=screen.nodes;
    PGTestInjectionFailures=fail ? 1 : 0;PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:decision.operate nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:NO screen:screen.screenSize policy:policy receipt:&receipt];
    Check(receipt.injectionAttempted && (fail ? result==PGOperateResultExecutionFailed : result==PGOperateResultSuccess),
        @"The real dedicated Player and current receipt must execute the test action");
    if(feedback) [gate noteDecision:decision succeeded:result==PGOperateResultSuccess];
    return result;
}
static NSUInteger FSPhase(NSArray *rows, NSString *phase)
{
    NSUInteger count=0;for(NSDictionary *e in rows)
        if([e[@"event_type"] isEqual:@"form_recovery"] && [e[@"phase"] isEqual:phase]) count++;
    return count;
}
static void FSWait(PGOverlayDecision *d)
{Check(d.action==PGOverlayActionOperate && d.operate.act.length==0,@"A provisional departure must wait without another recovery input");}

static NSArray *PGFormScopeScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_FORM_SCOPE_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *rows=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(PGPreparationLog *))=^(NSString *name,void (^body)(PGPreparationLog *)) {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        NSMutableDictionary *row=[@{@"name":[@"form_scope_" stringByAppendingString:name]} mutableCopy];
        @try {Check(fixture[@"cases"]!=nil,@"The unmodified real sequence must be configured");body(log);row[@"passed"]=@YES;}
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    for(NSString *mode in @[@"success",@"failed_close",@"unreported_close",@"duplicate_feedback",@"duplicate_observation",@"duplicate_across_gap",@"interrupted",@"unreadable",@"reappeared",@"reentry"])
        scenario([@"recorded_" stringByAppendingString:mode],^(PGPreparationLog *log) {
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            Check(FRDecide(gate,FSRecorded(fixture,@"pre_form")).action==PGOverlayActionNone,@"Save the actual preceding ordinary observation, not a reconstructed page");
            PGStepScreen *first=FSRecorded(fixture,@"before_fill"),*filled=FSRecorded(fixture,@"before_close");
            PGOverlayDecision *d=FRDecide(gate,first);Check([d.operate.act isEqual:@"TYPE"],@"Recorded initial task must fill once");
            FSExecute(gate,d,first,log,NO,YES);
            d=FRDecide(gate,filled);Check([d.operate.act isEqual:@"CLICK"] && [d.operate.text containsString:@"icon.close"],
                @"Real sequence must select its close role, never the Submit or background reward controls");
            BOOL failed=[mode isEqual:@"failed_close"],unreported=[mode isEqual:@"unreported_close"];
            FSExecute(gate,d,filled,log,failed,!unreported);
            if([mode isEqual:@"duplicate_feedback"]) for(NSUInteger i=0;i<8;i++) [gate noteDecision:d succeeded:YES];
            NSUInteger inputs=PGTestTapCount;
            PGStepScreen *left=FSRecorded(fixture,@"after_close"),*next=FSRecorded(fixture,@"after_back");
            Check(left.nodes.count>=40,@"All underlying task controls must remain in the original observation");
            FSWait(FRDecide(gate,left));
            if([mode isEqual:@"duplicate_observation"]) for(NSUInteger i=0;i<3;i++) FSWait(FRDecide(gate,left));
            if([mode isEqual:@"duplicate_across_gap"])
            {
                [gate beginStep];[gate beginStep];FSWait(FRDecide(gate,left));
                FSWait(FRDecide(gate,next));next=FSRecorded(fixture,@"after_dismiss");
            }
            if([mode isEqual:@"interrupted"]) {[gate beginStep];[gate beginStep];FSWait(FRDecide(gate,next));next=FSRecorded(fixture,@"after_dismiss");}
            if([mode isEqual:@"unreadable"])
            {
                PGStepScreen *gap=FSRecorded(fixture,@"after_close");gap.hierarchyUnread=YES;
                FSWait(FRDecide(gate,gap));FSWait(FRDecide(gate,next));next=FSRecorded(fixture,@"after_dismiss");
            }
            if([mode isEqual:@"reappeared"])
            {
                d=FRDecide(gate,filled);Check(d.action==PGOverlayActionOperate && ![d.operate.act isEqual:@"TYPE"],
                    @"Reappearing submit evidence retains the visit and invalidates provisional success");
                [gate noteDecision:d succeeded:NO];left.observationID=NSUUID.UUID.UUIDString;FSWait(FRDecide(gate,left));
            }
            Check(FRDecide(gate,next).action==PGOverlayActionNone,@"Two new readable departures must release after the actual form disappears, despite persistent background buttons");
            Check(PGTestTapCount==inputs && PGTestDrags.count==0 && PGTestTerminateCount==0 && PGTestLaunchCount==0,
                @"Confirmation must not inject Back/Dismiss/Restart on the already closed form");
            BOOL confirmed=!failed && !unreported && ![@[@"duplicate_across_gap",@"interrupted",@"unreadable",@"reappeared"] containsObject:mode];
            Check(FSPhase(log.rows,confirmed ? @"exited" : @"unconfirmed_exit")==1 && FSPhase(log.rows,confirmed ? @"unconfirmed_exit" : @"exited")==0,
                @"Observed release and successful attributed recovery must remain distinct");
            if([mode isEqual:@"reentry"])
            {
                Check([FRDecide(gate,first).operate.act isEqual:@"TYPE"],@"A confirmed new visit receives its own single fill budget");
                Check(![FRDecide(gate,first).operate.act isEqual:@"TYPE"],@"The new visit cannot repeatedly refill");
            }
        });
    for(NSString *label in @[@"Submit",@"提交",@"Enviar",@"Envoyer",@"제출",@"送信",@"إرسال",@"जमा करें"])
        scenario([@"localized_submission_" stringByAppendingString:label],^(PGPreparationLog *log) {
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;NSArray *background=FSBackground();
            Check(FRDecide(gate,FSOrdinary(background)).action==PGOverlayActionNone,@"Establish the preceding ordinary context");
            PGStepScreen *form=FSSubmissionForm(label,@"TextField",background);
            PGOverlayDecision *d=FRDecide(gate,form);Check([d.operate.act isEqual:@"TYPE"],@"Localized submission with an entry is task evidence");
            [gate noteDecision:d succeeded:YES];d=FRDecide(gate,form);Check([d.operate.act isEqual:@"CLICK"],@"Use a named safe close");
            [gate noteDecision:d succeeded:YES];FSWait(FRDecide(gate,FSOrdinary(background)));
            Check(FRDecide(gate,FSOrdinary(background)).action==PGOverlayActionNone,@"Semantic roles must exclude unrelated background controls for every supported submission language");
        });
    for(NSString *mode in @[@"submit_still_present",@"disabled_submit",@"four_words_with_submit",@"numeric_with_submit",@"real_word_bank",@"word_bank_with_submit",@"numeric_bank",@"word_bank_without_entry",@"source_changed",@"ad_precedence",@"paywall_precedence"])
        scenario(mode,^(PGPreparationLog *log) {
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            NSArray *words=[mode isEqual:@"numeric_bank"] ? @[@"1",@"2",@"3",@"4",@"5",@"6"] : @[@"café",@"東京",@"العربية",@"हिन्दी",@"한글",@"คำ"];
            PGStepScreen *form=([mode isEqual:@"submit_still_present"] || [mode isEqual:@"disabled_submit"]) ? FSSubmissionForm(@"Submit",@"TextField",FSBackground()) : FRChoices(words,[mode isEqual:@"word_bank_without_entry"] ? nil : @"TextField");
            if([mode isEqual:@"four_words_with_submit"]) form=FRChoices(@[@"café",@"東京",@"العربية",@"हिन्दी"],@"TextField");
            if([mode isEqual:@"numeric_with_submit"])
            {
                form=FRValueMenu(@[@"1",@"2",@"3",@"4",@"5",@"6"]);
                PGElementNode *entry=CoreNode(@"entry",@"",40);entry.type=@"TextField";
                form.nodes=[form.nodes arrayByAddingObject:entry];
            }
            form.fingerprint=1;form.observationID=NSUUID.UUID.UUIDString;
            if([@[@"word_bank_with_submit",@"four_words_with_submit",@"numeric_with_submit"] containsObject:mode])
                form.nodes=[form.nodes arrayByAddingObject:CoreNode(@"send",@"Submit",40)];
            if([mode isEqual:@"disabled_submit"])
                for(PGElementNode *n in form.nodes) if([n.identifier isEqual:@"task.submit"]) {n.enabled=@NO;n.clickable=NO;}
            PGOverlayDecision *d=FRDecide(gate,form);Check([d.outcomeScene isEqual:@"form"],@"Establish a real dedicated form visit");[gate noteDecision:d succeeded:YES];
            NSMutableArray *partial=[NSMutableArray new];
            for(PGElementNode *n in form.nodes) if(![n.type.lowercaseString containsString:@"field"] && ![n.identifier isEqual:@"send"]) [partial addObject:n];
            PGStepScreen *missing=FSOrdinary(partial);missing.activity=form.activity;
            if([mode isEqual:@"source_changed"]) missing.source=@"stub";
            if([mode hasSuffix:@"precedence"])
            {
                NSArray *cover=CSScene([mode hasPrefix:@"ad"] ? @"ad" : @"paywall",@"Button",nil);
                PGStepScreen *protected=FSOrdinary([missing.nodes arrayByAddingObjectsFromArray:cover]);
                Check([FRDecide(gate,protected).outcomeScene isEqual:[mode hasPrefix:@"ad"] ? @"ad" : @"paywall"],@"Form continuity cannot override a higher priority protected scene");
            }
            else for(NSUInteger i=0;i<5;i++)
            {
                missing.observationID=NSUUID.UUID.UUIDString;d=FRDecide(gate,missing);
                Check(d.action==PGOverlayActionOperate && ![d.operate.act isEqual:@"TYPE"],@"A retained submit role or real known word bank cannot leak to ordinary exploration or refill");
                [gate noteDecision:d succeeded:YES];
            }
            Check(FSPhase(log.rows,@"exited")==0,@"Continuing task evidence cannot be a confirmed exit");
        });
    for(NSString *change in @[@"label",@"geometry",@"source",@"activity",@"new_image",@"multiplicity",@"no_origin",@"same_origin_id",@"uninspected"])
        scenario([@"context_rejects_" stringByAppendingString:change],^(PGPreparationLog *log) {
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            PGStepScreen *origin=FSOrdinary(FSBackground());
            if(![change isEqual:@"no_origin"]) Check(FRDecide(gate,origin).action==PGOverlayActionNone,@"Start from an ordinary context");
            PGStepScreen *form=FSSubmissionForm(@"Submit",@"TextField",FSBackground());
            PGOverlayDecision *d=FRDecide(gate,form);[gate noteDecision:d succeeded:YES];
            d=FRDecide(gate,form);[gate noteDecision:d succeeded:YES];
            PGStepScreen *left=FSOrdinary(FSBackground());PGElementNode *n=left.nodes.firstObject;
            if([change isEqual:@"label"]) n.label=@"Different task";
            if([change isEqual:@"geometry"]) {PGElementRect r=n.rect;r.top+=10;n.rect=r;}
            if([change isEqual:@"source"]) left.source=@"stub";
            if([change isEqual:@"activity"]) left.activity=@"Different.Scene";
            if([change isEqual:@"new_image"]) {PGElementNode *image=CoreNode(@"new.overlay",@"New overlay",40);image.type=@"Image";left.nodes=[left.nodes arrayByAddingObject:image];}
            if([change isEqual:@"multiplicity"]) left.nodes=[left.nodes arrayByAddingObject:CoreNode(n.identifier,n.label,n.rect.left)];
            if([change isEqual:@"uninspected"]) left.hierarchyInspected=NO;
            if([change isEqual:@"activity"])
            {
                FSWait(FRDecide(gate,left));left.observationID=NSUUID.UUID.UUIDString;
                Check(FRDecide(gate,left).action==PGOverlayActionNone,@"A changed activity retains the existing independent departure path");
                for(NSDictionary *event in log.rows)
                    if([event[@"event_type"] isEqual:@"form_classification"])
                        Check(![event[@"pre_form_context_observed"] boolValue],@"A changed activity must never match the saved origin");
                return;
            }
            for(NSUInteger i=0;i<4;i++)
            {
                left.observationID=[change isEqual:@"same_origin_id"] ? origin.observationID : NSUUID.UUID.UUIDString;
                d=FRDecide(gate,left);
                Check(d.action==PGOverlayActionOperate && ![d.operate.act isEqual:@"TYPE"],@"An absent, stale, incomplete or changed origin cannot override known bank continuity");
                [gate noteDecision:d succeeded:NO];
            }
            Check(FSPhase(log.rows,@"exited")==0,@"Context rejection must never report a recovery");
        });
    for(NSString *mode in @[@"mixed_departure_basis",@"initial_source_change",@"initial_activity_change",@"initial_size_change"])
        scenario(mode,^(PGPreparationLog *log) {
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            Check(FRDecide(gate,FSOrdinary(FSBackground())).action==PGOverlayActionNone,@"Record the ordinary origin");
            PGStepScreen *form=FSSubmissionForm(@"Submit",@"TextField",FSBackground());
            if([mode isEqual:@"initial_source_change"]) form.source=@"stub";
            if([mode isEqual:@"initial_activity_change"]) form.activity=@"Other.Scene";
            if([mode isEqual:@"initial_size_change"]) form.screenSize=CGSizeMake(844,390);
            PGOverlayDecision *d=FRDecide(gate,form);[gate noteDecision:d succeeded:YES];
            if([mode isEqual:@"mixed_departure_basis"])
            {
                d=FRDecide(gate,form);[gate noteDecision:d succeeded:YES];
            }
            if([mode isEqual:@"mixed_departure_basis"])
            {
                PGElementNode *n=CoreNode(@"other",@"Unrelated",40);
                FSWait(FRDecide(gate,FSOrdinary(@[n])));
                FSWait(FRDecide(gate,FSOrdinary(FSBackground())));
                Check(FRDecide(gate,FSOrdinary(FSBackground())).action==PGOverlayActionNone,@"Changing departure evidence must require two fresh observations with the new basis");
            }
            else
            {
                for(NSUInteger i=0;i<3;i++)
                {
                    PGStepScreen *left=FSOrdinary(FSBackground());
                    d=FRDecide(gate,left);
                    if(![mode isEqual:@"initial_activity_change"])
                        Check(d.action==PGOverlayActionOperate,@"A different source/size on the first form frame cannot inherit the previous page origin");
                    for(NSDictionary *event in log.rows)
                        if([event[@"event_type"] isEqual:@"form_classification"])
                            Check(![event[@"pre_form_context_observed"] boolValue],@"A different first form scope must invalidate the origin at binding time");
                    [gate noteDecision:d succeeded:NO];
                }
            }
        });
    return rows;
}
