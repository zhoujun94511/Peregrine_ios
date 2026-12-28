// Recorded trees are intact. Mutated role/boundary cases and the post-click
// response are explicitly controlled; host transport cannot prove device effect.
static NSDictionary *PWNavigationEvent(PGFreshPaywallLog *log)
{
    [log finish];
    NSString *text=[NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    NSDictionary *last=nil;
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
    {
        NSDictionary *r=[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if([r[@"event_type"] isEqual:@"paywall_exit"] && ![r[@"phase"] isEqual:@"candidates"]) last=r;
    }
    return last;
}
static NSArray *PGPaywallNavigationScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_PAYWALL_NAVIGATION_FIXTURE"];
    NSDictionary *fixture=path?[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL]:nil;
    NSArray *modes=@[@"recorded_control",@"control_still_protected",@"failed_prior",@"failed_control",@"sealed_control",
        @"no_feedback",@"duplicate",@"before_return",@"unread",@"legacy_metadata",@"unknown_boundary",
        @"already_attempted",@"close_is_not_back",@"content_namespace",@"commerce_label",@"value_is_not_role",
        @"disabled",@"unnamed",@"offscreen",@"changing_back_names_bounded",@"restart_disabled",
        @"localized_Back",@"localized_返回",@"localized_戻る",@"localized_뒤로",@"localized_Retour",@"localized_رجوع",
        @"resource_navigationBackButton",@"resource_toolbar_back_icon",@"competing_close",@"competing_used_back",
        @"competing_disabled_back",@"unknown_late_receipt",@"skipped_overlay_late_receipt",@"interrupted_after_control"];
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in modes)
    {
        PGResetTestTransport();PGHostStepSnapshotNodes=nil;
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGFreshPaywallLog *log=[[PGFreshPaywallLog alloc] initWithDirectory:dir];
        NSMutableDictionary *row=[@{@"name":[@"paywall_navigation_" stringByAppendingString:mode],
            @"input_kind":[mode hasPrefix:@"recorded"]?@"exact three recorded protected frames; controlled post-click response":@"explicit synthetic role or boundary mutation of recorded frames"} mutableCopy];
        @try {
            Require([fixture[@"version"] isEqual:@1],@"Complete original navigation window must be configured");
            NSDictionary *f=fixture[@"frames"];
            PGStepScreen *first=PWFrame(f[@"first"]),*second=PWFrame(f[@"second"]),*back=PWFrame(f[@"back"]);
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;gate.allowsRestart=![mode isEqual:@"restart_disabled"];
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:gate.allowsRestart];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            log.clock=first.captureStartedAt;
            PGOverlayDecision *d=PWDecide(gate,policy,app,first);
            Require([d.outcomeScene isEqual:@"paywall"] && [d.operate.act isEqual:@"CLICK"],@"First recorded overlay selects its close");
            PWPlay(gate,policy,app,first,d,log,NO);
            log.clock=second.captureStartedAt;d=PWDecide(gate,policy,app,second);
            Require([d.operate.act isEqual:@"CLICK"] && d.operate.rect.left==10 && d.operate.rect.top==59,@"Second recorded full-page Back uses the remaining close request");
            PGOverlayDecision *previous=d;
            if([mode hasSuffix:@"late_receipt"])
            {
                // Inject the actual second command but deliberately keep its
                // first feedback pending until after the interruption.
                PGExecutionReceipt *receipt=nil;
                PGOperateResult result=[PGClockOperatePlayer traceOperate:d.operate nodes:second.nodes inApp:app cases:nil log:log timeoutMillis:8000
                    resolveElement:NO screen:second.screenSize policy:policy receipt:&receipt];
                Require(result==PGOperateResultSuccess && receipt.injectionAttempted,@"The deferred first feedback must belong to a real input");
                log.clock=MAX(log.clock,second.captureStartedAt)+.1;
            }
            else if(![mode isEqual:@"no_feedback"]) PWPlay(gate,policy,app,second,d,log,[mode isEqual:@"failed_prior"]);
            PGElementNode *exit=PWExit(back,@[@20,@71,@20,@20]);
            if([mode isEqual:@"already_attempted"]) {exit.type=@"Button";exit.label=@"nav.icon.back";}
            if([mode isEqual:@"close_is_not_back"]) exit.label=@"Close";
            if([mode isEqual:@"content_namespace"]) exit.label=@"article.icon.back";
            if([mode isEqual:@"commerce_label"]) {exit.label=@"Back and Subscribe";exit.identifier=@"nav.icon.back";}
            if([mode isEqual:@"value_is_not_role"]) {exit.type=@"TextField";exit.label=@"";exit.identifier=@"";exit.value=@"Back";}
            if([mode isEqual:@"disabled"]) exit.enabled=@NO;
            if([mode isEqual:@"unnamed"]) {exit.label=@"";exit.identifier=@"";}
            if([mode isEqual:@"offscreen"]) exit.rect=(PGElementRect){-200,71,20,20};
            if([mode hasPrefix:@"localized_"]) exit.label=[mode substringFromIndex:10];
            if([mode hasPrefix:@"resource_"]) exit.label=[mode substringFromIndex:9];
            if([mode hasPrefix:@"competing_"])
            {
                PGElementNode *other=Node(@"Button",@"",[mode isEqual:@"competing_close"]?@"Close":@"nav.icon.back",(PGElementRect){8,50,12,12});
                if([mode isEqual:@"competing_disabled_back"]) other.enabled=@NO;
                back.nodes=[back.nodes arrayByAddingObject:other];
            }
            if([mode isEqual:@"duplicate"]) {back.observationID=second.observationID;back.captureStartedAt=second.captureStartedAt;}
            if([mode isEqual:@"before_return"]) back.captureStartedAt=log.clock-.01;
            if([mode isEqual:@"legacy_metadata"]) {back.observationID=nil;back.captureStartedAt=0;}
            if([mode isEqual:@"unread"]) back.hierarchyInspected=NO;
            if([mode isEqual:@"unknown_boundary"] || [mode isEqual:@"unknown_late_receipt"])
            {PGStepScreen *unknown=[PGStepScreen new];Require(PWDecide(gate,policy,app,unknown).operate.act.length==0,@"Unknown input keeps protection and cancels return correlation");}
            if([mode isEqual:@"skipped_overlay_late_receipt"]) {[gate beginStep];[gate beginStep];}
            if([mode hasSuffix:@"late_receipt"])
                Require(![gate noteDecision:previous succeeded:YES returnedAt:log.clock+.01],@"A receipt from before an unknown or skipped overlay boundary cannot restore correlation");
            log.clock=MAX(log.clock,back.captureStartedAt);d=PWDecide(gate,policy,app,back);
            BOOL control=[mode hasPrefix:@"localized_"] || [mode hasPrefix:@"resource_"] ||
                [mode hasPrefix:@"competing_"] ||
                [@[@"recorded_control",@"control_still_protected",@"failed_prior",@"failed_control",@"sealed_control",@"changing_back_names_bounded",@"restart_disabled",@"interrupted_after_control"] containsObject:mode];
            row[@"third_action"]=d.operate.act ?: @"";
            Require([d.outcomeScene isEqual:@"paywall"],@"Underlying offer evidence stays protected even after overlay dismissal");
            if(control)
            {
                Require([d.operate.act isEqual:@"CLICK"] && d.operate.rect.left==20 && d.operate.rect.top==71,
                    @"An untried safe current Back must use the existing navigation slot instead of a blind edge gesture");
                NSDictionary *event=PWNavigationEvent(log);
                Require([event[@"phase"] isEqual:@"back_requested"] && [event[@"navigation_method"] isEqual:@"control"] &&
                    [event[@"close_requests"] isEqual:@2] && [event[@"back_requests"] isEqual:@1] && [event[@"restart_requests"] isEqual:@0],
                    @"Control navigation consumes exactly the old Back slot; requests are not evidence of exit");
                if([mode isEqual:@"sealed_control"])
                {
                    d.operate.rect=(PGElementRect){21,71,20,20};PGExecutionReceipt *receipt=nil;
                    PGOperateResult result=[PGClockOperatePlayer traceOperate:d.operate nodes:back.nodes inApp:app cases:nil log:log timeoutMillis:8000
                        resolveElement:NO screen:back.screenSize policy:policy receipt:&receipt];
                    Require(result!=PGOperateResultSuccess && !receipt.injectionAttempted,@"A modified protected command cannot inject");
                    log.clock+=.1;[gate noteDecision:d succeeded:NO];
                }
                else PWPlay(gate,policy,app,back,d,log,[mode isEqual:@"failed_control"]);
                row[@"navigation_request"]=event;
                if([mode isEqual:@"recorded_control"] || [mode hasPrefix:@"localized_"] || [mode hasPrefix:@"resource_"] ||
                    [mode hasPrefix:@"competing_"] || [mode isEqual:@"failed_prior"])
                {
                    PGStepScreen *ordinary=PWFrame(f[@"ordinary"]);PWFresh(ordinary,log);
                    Require(PWDecide(gate,policy,app,ordinary).operate.act.length==0,@"One controlled ordinary response cannot confirm departure");
                    PWFresh(ordinary,log);Require(PWDecide(gate,policy,app,ordinary).action==PGOverlayActionNone && PGTestLaunchCount==0,
                        @"Two independent controlled ordinary observations end protection without restart");
                    row[@"post_click_response"]=@"controlled ordinary response, not historical device effect";
                }
                else
                {
                    if([mode isEqual:@"interrupted_after_control"])
                    {PGStepScreen *unknown=[PGStepScreen new];Require(PWDecide(gate,policy,app,unknown).operate.act.length==0,@"An interruption cannot authorize input");}
                    NSMutableArray *acts=[NSMutableArray new];
                    for(NSUInteger i=0;i<8;i++)
                    {
                        if([mode isEqual:@"changing_back_names_bounded"]) exit.label=[NSString stringWithFormat:@"%@",i%2?@"nav.icon.back":@"Back"];
                        PWFresh(back,log);d=PWDecide(gate,policy,app,back);[acts addObject:d.operate.act ?: @""];
                        if(d.operate.act.length) PWPlay(gate,policy,app,back,d,log,NO);
                    }
                    row[@"following_actions"]=acts;
                    Require([acts[0] isEqual:gate.allowsRestart?@"RESTART":@""] && [acts.lastObject length]==0 &&
                        PGTestLaunchCount==(gate.allowsRestart?1:0),@"Continued protection cannot issue extra Back or close requests");
                    for(NSUInteger i=1;i<acts.count;i++) Require([acts[i] length]==0,@"Renaming controls cannot renew exhausted navigation");
                }
            }
            else if([@[@"duplicate",@"before_return",@"unread"] containsObject:mode])
                Require(d.operate.act.length==0,@"Known stale or unread observations cannot spend a navigation request");
            else
            {
                Require([d.operate.act isEqual:@"BACK"],@"Missing freshness, role, eligibility or new identity retains the original edge gesture");
                NSDictionary *event=PWNavigationEvent(log);
                Require([event[@"close_requests"] isEqual:@2] && [event[@"back_requests"] isEqual:@1] &&
                    [event[@"restart_requests"] isEqual:@0],@"Rejected control navigation cannot reset or over-spend any request budget");
                PWPlay(gate,policy,app,back,d,log,NO);
                PWFresh(back,log);d=PWDecide(gate,policy,app,back);
                Require([d.operate.act isEqual:@"RESTART"],@"Fallback must keep its old finite restart limit");
            }
            row[@"passed"]=@YES;
        } @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        @finally {[log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];}
        [rows addObject:row];
    }
    return rows;
}
