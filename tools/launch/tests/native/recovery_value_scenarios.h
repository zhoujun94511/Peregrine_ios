// Include after preparation_feedback_scenarios.m: reuse its transport, clock,
// real Choice/Feedback helpers. Registration is deliberately left to the caller.
#import "PGRecoveryIdentity.h"
#import "PGTreeIntegrity.h"

@interface PGRecoveryValueScreen : PGStepScreen
@property (nonatomic, strong) PGStepSnapshot *fixtureSnapshot;
@end
@implementation PGRecoveryValueScreen
- (PGStepSnapshot *)capturedSnapshot { return self.fixtureSnapshot; }
@end

static PGRecoveryValueScreen *RVScreen(NSString *type, BOOL covered)
{
    PGStepScreen *base=Screen(!covered);
    PGRecoveryValueScreen *s=[PGRecoveryValueScreen new];
    s.source=base.source;s.usePoints=YES;s.hierarchyInspected=YES;
    s.activity=base.activity;s.nodes=base.nodes;s.screenSize=base.screenSize;s.pixelSize=base.pixelSize;
    s.nodes[0].type=type;s.nodes[0].identifier=@"ordinary.control";s.nodes[0].value=@"0";
    s.fixtureSnapshot=[PGStepSnapshot new];s.fixtureSnapshot.nodes=s.nodes;return s;
}
static void RVObserve(PGRecoveryProbe *probe,PGPreparationLog *log,PGStepScreen *s,
                      PGOverlayDecision *decision,BOOL foreground,NSTimeInterval *now)
{
    *now+=.7;s.captureStartedAt=*now;s.observationID=NSUUID.UUID.UUIDString;*now+=.001;
    if([s isKindOfClass:PGRecoveryValueScreen.class])
    {
        PGStepSnapshot *snapshot=((PGRecoveryValueScreen *)s).fixtureSnapshot;
        snapshot.nodes=s.nodes;snapshot.sourceObservationID=s.observationID;
    }
    [probe observeScreen:s decision:decision foreground:foreground];
}
static NSUInteger RVCount(PGPreparationLog *log,NSString *type,NSString *stage)
{
    NSUInteger n=0;for(NSDictionary *row in log.rows)
        if([row[@"event_type"] isEqual:type] && (!stage || [row[@"stage"] isEqual:stage])) n++;
    return n;
}
static PGOperate *RVExhaust(PGExplorationFeedback *f,PGModel *model,PGStepScreen *s,
                             PGBlockRecovery *guard,NSTimeInterval *now)
{
    PGOperate *exit=nil;
    for(NSUInteger i=0;i<20 && exit==nil;i++)
    {
        Observe(f,s);exit=[f recoveryForSignature:@"value-same-page" guard:guard allowsRestart:NO];
        if(!exit) {[f prepareOperate:Choice(model,s) screen:s];[f finishStep];*now+=.5;}
    }
    Check([exit.recoverySource isEqual:@"preparation_budget"],@"Real preparation failures must first exhaust into one BACK");
    return exit;
}
static void RVBack(PGExplorationFeedback *f,PGRecoveryProbe *probe,PGPreparationLog *log,
                    PGStepScreen *s,PGOperate *exit,BOOL modelBack,NSTimeInterval *now)
{
    RVObserve(probe,log,s,nil,YES,now);
    [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle_recovery",@"recovery":@"BACK"}];
    if(modelBack)
    {
        exit=[PGOperate new];exit.act=@"BACK";exit.actionID=@"BACK";exit.recoverySource=@"model_cycle";
        *now+=3;Observe(f,s);RVObserve(probe,log,s,nil,YES,now);
        Check([f prepareOperate:exit screen:s]==PGTargetReadinessReady,
            @"Model Back must become current after the actual candidate cooldown, before transport");
    }
    else RecoveryBoundary(f,exit);
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    PGTestSnapshotNodes=s.nodes;PGTestElements=@[];PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:exit nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
    Check(result==PGOperateResultSuccess && receipt.injectionAttempted,@"Actual BACK transport must return an injection receipt");
    if(modelBack) [f noteExecution:exit result:result screen:s receipt:receipt];
    else RecoveryResult(f,exit,result,receipt);
    [f finishStep];
}
static void RVFeedbackObservation(PGExplorationFeedback *f,PGRecoveryProbe *probe,PGPreparationLog *log,
                                   PGStepScreen *s,NSTimeInterval *now)
{
    [f beginStep];RVObserve(probe,log,s,nil,YES,now);
    if([probe shouldWaitForVerification]) [f holdForRecoveryVerificationWithScreen:s];
    else [f observeScreen:s];
    [f finishStep];
}
static void RVRequest(PGPreparationLog *log)
{
    [log recordEventType:@"hang_detected" fields:@{@"reason":@"same_signature"}];
    [log recordEventType:@"action_start" fields:@{@"scene":@"explore",@"recovery_source":@"preparation_budget",
        @"action":@{@"type":@"BACK",@"action_id":@"BACK"}}];
    [log recordEventType:@"action_end" fields:@{@"result":@"success"}];
}
static PGOverlayDecision *RVDecision(NSString *scene)
{
    PGOverlayDecision *d=[PGOverlayDecision new];
    if(scene.length) {d.action=PGOverlayActionOperate;d.outcomeScene=scene;}
    return d;
}
static NSArray<NSDictionary *> *PGRecoveryValueScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    void (^test)(NSString *,void (^)(PGPreparationLog *,PGRecoveryProbe *,NSTimeInterval *))=
    ^(NSString *name,void (^body)(PGPreparationLog *,PGRecoveryProbe *,NSTimeInterval *)) {
        PGResetTestTransport();__block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];log.clock=^NSTimeInterval{return now;};
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"recovery_value_" stringByAppendingString:name]} mutableCopy];
        @try {body(log,probe,&now);row[@"passed"]=@YES;}
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];row[@"metrics"]=[log.anomalies fields][@"anomalies"] ?: @{};
        [results addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    NSArray *ordinaryTypes=@[@"Button",@"UIButton",@"Cell",@"Image",@"CustomControl",@"TextField",
        @"SecureTextField",@"TextView",@"SearchField",@"UITextField",@"UITextView",@"UISearchBar"];
    for(NSString *type in ordinaryTypes)
        test([@"identity_ignores_mutable_" stringByAppendingString:type],^(PGPreparationLog *log,PGRecoveryProbe *p,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=RVScreen(type,NO);
            NSDictionary *before=[PGRecoveryIdentity evidenceForScreen:s salt:@"same-run"];
            s.nodes[0].value=@"private edited value 983";s.fingerprint=9183;s.nodes[0].rect=(PGElementRect){21,201,80,44};
            NSDictionary *after=[PGRecoveryIdentity evidenceForScreen:s salt:@"same-run"];
            Check([before[@"key"] length]>0 && [before[@"key"] isEqual:after[@"key"]],@"Value/geometry/pixels alone must not alter the recovery key");
            Check(![[after description] containsString:@"private edited"],@"Recovery evidence cannot log input text");
            Check(![after[@"key"] isEqual:[PGRecoveryIdentity evidenceForScreen:s salt:@"other-run"][@"key"]],@"Identity must stay run-salted");
        });
    for(NSString *type in @[@"Switch",@"UISwitch",@"Slider",@"Stepper",@"PickerWheel"])
        test([@"explicit_state_control_" stringByAppendingString:type],^(PGPreparationLog *log,PGRecoveryProbe *p,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=RVScreen(type,NO);
            NSString *before=[PGRecoveryIdentity evidenceForScreen:s salt:@"run"][@"key"];
            s.nodes[0].value=@"1";
            Check(![before isEqual:[PGRecoveryIdentity evidenceForScreen:s salt:@"run"][@"key"]],@"Existing explicit state-control comparison remains available; this is not coverage credit");
        });
    for(NSString *type in @[@"Button",@"UIButton",@"TextField",@"SecureTextField",@"TextView",@"SearchField"])
        for(NSNumber *modelBack in @[@NO,@YES])
            test([NSString stringWithFormat:@"continuous_%@_%@",type,modelBack.boolValue?@"model_back":@"explicit_back"],
            ^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
                PGModel *model=[PGModel new];model.skipRestart=YES;
                PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:log.clock];
                PGBlockRecovery *guard=[PGBlockRecovery new];PGRecoveryValueScreen *s=RVScreen(@"Button",YES);
                PGElementNode *dynamic=s.nodes[0];
                if(![type containsString:@"Button"])
                {
                    dynamic=Node(@"Editable input",220);dynamic.type=type;dynamic.identifier=@"editable.input";dynamic.value=@"0";
                    s.nodes=[s.nodes arrayByAddingObject:dynamic];[PGElementNode assignPaths:s.nodes parentPath:@""];
                    model.selector.target=@"Alpha"; // Fail the covered button; typing has its own Player readiness.
                }
                else dynamic.type=type;
                PGOperate *exit=RVExhaust(f,model,s,guard,now);RVBack(f,probe,log,s,exit,modelBack.boolValue,now);
                // Counter pauses at each new value for two independent observations.
                // This is the old false-positive condition, not just endless churn.
                for(NSUInteger i=0;i<4;i++)
                {dynamic.value=i<2?@"1":@"2";s.fingerprint=100+i;RVFeedbackObservation(f,probe,log,s,now);}
                Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"not_recovered"],@"Same-page value updates must finish as original_state_persists, never recovered");
                Check(RVCount(log,@"preparation_budget",@"progress")==0,@"False recovery must not reset preparation failures");
                PGOperate *next=nil;
                for(NSUInteger i=0;i<20 && !next;i++)
                {
                    *now+=.6;dynamic.value=[NSString stringWithFormat:@"%lu",(unsigned long)i+3];Observe(f,s);
                    next=[f recoveryForSignature:@"animated-count" guard:guard allowsRestart:NO];
                    if(!next) {[f prepareOperate:Choice(model,s) screen:s];[f finishStep];}
                }
                Check(next.act.length && ![next.recoverySource isEqual:@"preparation_budget"] && ![next.act isEqual:@"BACK"],@"Retained failures must reach a different bounded recovery instead of rearming BACK");
                Check(RVCount(log,@"preparation_budget",@"exhausted")==1,@"Only one preparation BACK budget is allowed in this continuous failure episode");
            });
    for(NSString *mode in @[@"new_controls",@"animated_destination",@"edited_input_destination",@"counter_then_real_exit"])
        test([@"real_exit_" stringByAppendingString:mode],^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
            PGModel *model=[PGModel new];model.skipRestart=YES;
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:log.clock];
            PGBlockRecovery *guard=[PGBlockRecovery new];PGRecoveryValueScreen *s=RVScreen(@"Button",YES);
            RVBack(f,probe,log,s,RVExhaust(f,model,s,guard,now),NO,now);
            if([mode isEqual:@"counter_then_real_exit"])
            {
                for(NSUInteger i=0;i<2;i++) {s.nodes[0].value=@"1";RVFeedbackObservation(f,probe,log,s,now);}
                Check(log.recovery.awaitingObservation && RVCount(log,@"preparation_budget",@"progress")==0,
                    @"A counter plateau must keep verification and failures before a subsequent real exit");
            }
            PGRecoveryValueScreen *destination=RVScreen([mode isEqual:@"edited_input_destination"]?@"TextField":@"Button",YES);
            destination.nodes[0].identifier=@"different.page.control";destination.nodes[0].label=@"Another page";
            for(NSUInteger i=0;i<2;i++)
            {
                destination.nodes[0].value=[mode isEqual:@"new_controls"]?@"0":[NSString stringWithFormat:@"%lu",(unsigned long)i];
                RVFeedbackObservation(f,probe,log,destination,now);
            }
            Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"],@"Two fresh changed-page observations must confirm even while destination values change");
            Check(RVCount(log,@"preparation_budget",@"progress")==1,@"Exact matched confirmed exit must release failures once");
            Observe(f,destination);[f finishStep];
            Check(RVCount(log,@"preparation_budget",@"progress")==1,@"Repeated ordinary observation cannot repeat the reset");
            // A new covered button provides the next failure episode even when
            // the arriving page also has an editable field.
            destination.nodes[0].type=@"Button";
            PGOperate *again=RVExhaust(f,model,destination,[PGBlockRecovery new],now);
            Check([again.act isEqual:@"BACK"] && RVCount(log,@"preparation_budget",@"exhausted")==2,@"New failed episode after real exit must get its own finite budget");
        });
    for(NSString *mode in @[@"unread_origin",@"cached_origin",@"invalid_origin",@"pixel_origin",@"empty_origin",
        @"unread_destination",@"cached_destination",@"invalid_destination",@"pixel_destination",@"empty_destination",
        @"background_destination",@"duplicate_capture",@"pre_action_capture",@"unknown_scene"])
        test([@"unknown_" stringByAppendingString:mode],^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=RVScreen(@"Button",NO);
            BOOL origin=[mode hasSuffix:@"origin"];
            void (^invalidate)(void)=^{
                if([mode hasPrefix:@"unread"]) s.hierarchyUnread=YES;
                if([mode hasPrefix:@"cached"]) {s.hierarchyInspected=NO;s.source=@"corrected";}
                if([mode hasPrefix:@"invalid"]) s.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"visibility":@1}}];
                if([mode hasPrefix:@"pixel"]) {s.usePoints=NO;s.source=@"screenshot";}
                if([mode hasPrefix:@"empty"]) s.nodes=@[];
            };
            if(origin) invalidate();RVObserve(probe,log,s,nil,YES,now);RVRequest(log);
            s=RVScreen(@"Button",NO);s.nodes[0].identifier=@"other.page";s.nodes[0].value=@"1";
            // Rebind to the new destination for the negative mutations above.
            if(!origin)
            {
                if([mode hasPrefix:@"unread"]) s.hierarchyUnread=YES;
                if([mode hasPrefix:@"cached"]) {s.hierarchyInspected=NO;s.source=@"corrected";}
                if([mode hasPrefix:@"invalid"]) s.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"visibility":@1}}];
                if([mode hasPrefix:@"pixel"]) {s.usePoints=NO;s.source=@"screenshot";}
                if([mode hasPrefix:@"empty"]) s.nodes=@[];
            }
            NSString *captureID=NSUUID.UUID.UUIDString;NSTimeInterval oldCapture=*now;
            for(NSUInteger i=0;i<12;i++)
            {
                if([mode isEqual:@"unknown_scene"]) {*now+=.71;[probe observeUnavailable:@"unknown" foreground:YES];}
                else if([mode isEqual:@"duplicate_capture"] || [mode isEqual:@"pre_action_capture"])
                {
                    *now+=.71;s.captureStartedAt=[mode isEqual:@"duplicate_capture"]?*now-.001:oldCapture;
                    s.observationID=captureID;[probe observeScreen:s decision:nil foreground:YES];
                }
                else RVObserve(probe,log,s,nil,![mode isEqual:@"background_destination"],now);
            }
            Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"unknown"],@"Unknown/stale/nonforeground evidence must exhaust as unknown, never recovered");
            Check(RVCount(log,@"recovery_episode",@"finished")==1,@"Bounded verification must produce exactly one terminal episode");
        });
    for(NSString *scene in @[@"ad",@"paywall",@"form",@"image_preview",@"review"])
        test([@"protected_" stringByAppendingString:scene],^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=RVScreen(@"Button",NO);PGOverlayDecision *d=RVDecision(scene);
            RVObserve(probe,log,s,d,YES,now);
            [log recordEventType:@"action_start" fields:@{@"scene":@"overlay",@"action":@{@"type":@"BACK",@"action_id":@"BACK"}}];
            [log recordEventType:@"action_end" fields:@{@"result":@"success"}];
            for(NSUInteger i=0;i<2;i++) {s.nodes[0].value=@"1";RVObserve(probe,log,s,d,YES,now);}
            Check(log.recovery.awaitingObservation,@"Protected value change cannot release its dedicated verification");
            for(NSUInteger i=0;i<2;i++) {s.nodes[0].value=[NSString stringWithFormat:@"%lu",(unsigned long)i+2];RVObserve(probe,log,s,nil,YES,now);}
            Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"],@"Explicit protected-to-ordinary exit remains confirmable despite ordinary counter animation");
        });
    for(NSString *mode in @[@"control_counter",@"anchor_value",@"input_payload",@"ordinary_origin"])
        test([@"anonymous_" stringByAppendingString:mode],^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
            PGRecoveryValueScreen *origin=RVScreen(@"Button",NO);
            RVObserve(probe,log,origin,[mode isEqual:@"ordinary_origin"]?nil:RVDecision(@"image_preview"),YES,now);
            if([mode isEqual:@"ordinary_origin"]) RVRequest(log);
            else
            {
                [log recordEventType:@"action_start" fields:@{@"scene":@"image",@"action":@{@"type":@"BACK",@"action_id":@"BACK"}}];
                [log recordEventType:@"action_end" fields:@{@"result":@"success"}];
            }
            PGRecoveryValueScreen *s=RVScreen(@"Button",NO);
            PGElementNode *title=Node(@"Independent heading",20),*body=Node(@"Independent business text",120),*control=Node(@"",220);
            title.type=body.type=@"StaticText";title.clickable=title.interactive=body.clickable=body.interactive=NO;
            if([mode isEqual:@"input_payload"]) control.type=@"TextField";
            s.nodes=@[title,body,control];[PGElementNode assignPaths:s.nodes parentPath:@""];
            s.fixtureSnapshot.navigationOnly=@NO;s.fixtureSnapshot.bodyAvailable=YES;
            s.fixtureSnapshot.bodyTextPaths=@[title.path,body.path];
            for(NSUInteger i=0;i<([mode isEqual:@"ordinary_origin"]?12:2);i++)
            {
                if([mode isEqual:@"anchor_value"]) title.value=[NSString stringWithFormat:@"%lu",(unsigned long)i];
                else control.value=[NSString stringWithFormat:@"%lu",(unsigned long)i];
                RVObserve(probe,log,s,nil,YES,now);
            }
            Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:[mode isEqual:@"ordinary_origin"]?@"unknown":@"recovered"],
                @"Anonymous content must ignore mutable payloads while retaining the protected-origin-only exit rule");
        });
    test(@"input_execution_is_progress_without_new_page",^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
        PGModel *model=[PGModel new];model.skipRestart=YES;
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:log.clock];
        PGRecoveryValueScreen *s=RVScreen(@"TextField",NO);s.nodes=@[s.nodes[0]];
        s.nodes[0].label=@"Search term";s.nodes[0].value=@"";[PGElementNode assignPaths:s.nodes parentPath:@""];
        Observe(f,s);NSString *page=[model.planningState.pageKey copy];PGOperate *op=Choice(model,s);
        Check([op.act isEqual:@"TYPE"],@"Ordinary input must still choose TYPE");
        Check([f prepareOperate:op screen:s]==PGTargetReadinessReady,@"TYPE keeps its dedicated Player input-readiness path");
        XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
        XCUIElement *keyboard=[XCUIElement new];keyboard.exists=YES;
        app.keyboards=[XCUIElementQuery new];app.keyboards.allElementsBoundByIndex=@[keyboard];
        XCUIElement *field=[XCUIElement new];field.elementType=XCUIElementTypeTextField;field.exists=YES;field.enabled=YES;
        field.identifier=s.nodes[0].identifier;field.label=s.nodes[0].label;field.value=@"";field.frame=CGRectMake(20,200,80,44);
        PGTestElements=@[field];PGTestSnapshotNodes=s.nodes;PGExecutionReceipt *receipt=nil;
        PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
            resolveElement:NO screen:s.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
        Check(result==PGOperateResultSuccess && receipt.injectionAttempted && PGTestTextCount==1,@"Normal TYPE must actually reach the host transport");
        [f noteExecution:op result:result screen:s receipt:receipt];[f finishStep];
        for(NSUInteger i=0;i<2;i++) {*now+=.7;s.nodes[0].value=op.text;Observe(f,s);[f finishStep];}
        Check([page isEqual:model.planningState.pageKey],@"Edited input must stay in the same planner page family");
        BOOL changed=NO;for(NSDictionary *row in log.rows)
            if([row[@"event_type"] isEqual:@"exploration_planning"] && [row[@"result"] isEqual:@"value_changed"]) changed=YES;
        Check(changed,@"Real TYPE value progress must remain observable separately from page navigation");
        Check(RVCount(log,@"recovery_episode",@"finished")==0,@"Input value progress must not fabricate a recovery episode");
    });
    return results;
}
