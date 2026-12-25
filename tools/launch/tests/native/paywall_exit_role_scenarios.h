// Real frame is unchanged; all mutations below are explicitly synthetic.
#import "PGObservationTrace.h"

static NSArray *PGPaywallExitRoleScenarios(void)
{
    NSString *path = NSProcessInfo.processInfo.environment[@"PEREGRINE_PAYWALL_EXIT_FIXTURE"];
    NSDictionary *fixture = path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSDictionary *frame = fixture[@"gate_input_and_actual_decision"][@"payload"][@"frame"];
    NSMutableArray *cases = [NSMutableArray arrayWithObjects:
        @{@"mode":@"original", @"expected":@"nav"},
        @{@"mode":@"original_reversed", @"expected":@"nav"},
        @{@"mode":@"benefit_smaller", @"expected":@"nav"},
        @{@"mode":@"benefit_larger", @"expected":@"nav"}, nil];
    NSArray *exits = @[@"Back", @"返回", @"Volver", @"Voltar", @"Retour", @"Zurück", @"戻る", @"뒤로", @"Indietro", @"Назад", @"رجوع", @"Kembali", @"Geri", @"Quay lại", @"กลับ", @"वापस", @"Close", @"关闭", @"Cancelar", @"Fechar", @"Fermer", @"Schließen", @"閉じる", @"닫기", @"Chiudi", @"Закрыть", @"إغلاق", @"Tutup", @"Kapat", @"Đóng", @"ปิด", @"बंद"];
    exits=[exits arrayByAddingObjectsFromArray:@[@"X", @"×", @"✕", @"Skip", @"跳过", @"Saltar", @"Pular", @"Passer", @"Überspringen", @"スキップ", @"건너뛰기", @"Salta", @"Пропустить", @"تخطي", @"Lewati", @"Geç", @"Bỏ qua", @"ข้าม", @"छोड़ें"]];
    for(NSString *label in exits) [cases addObject:@{@"mode":@"localized_exit", @"label":label, @"expected":@"nav"}];
    for(NSString *label in @[@"nav.icon.back", @"navigation_back_button", @"closeButton", @"toolbar.close", @"ic_close"])
        [cases addObject:@{@"mode":@"resource_exit", @"label":label, @"expected":@"nav"}];
    for(NSString *label in @[@"Cancel anytime", @"Close friends", @"Skip intro", @"Money back guarantee", @"关闭好友推荐", @"随时取消", @"Cancel subscription", @"Cancel and subscribe", @"button.cancel.anytime", @"navigation.backup", @"icon.close.friends", @"benefits.icon.cancel", @"benefits.cancel.icon", @"account.nav.back"])
    {
        [cases addObject:@{@"mode":@"content_competition", @"label":label, @"expected":@"nav"}];
        [cases addObject:@{@"mode":@"content_without_exit", @"label":label, @"expected":@"return"}];
    }
    for(NSString *mode in @[@"unnamed_corner", @"named_content_corner", @"input_value", @"input_label", @"identifier_cannot_override_content", @"disabled_exit", @"invisible_exit", @"value_cannot_authorize", @"payment_close_text", @"noninteractive_close", @"noninteractive_value", @"inline_clear_without_exit"])
        [cases addObject:@{@"mode":mode, @"expected":@"return"}];
    [cases addObject:@{@"mode":@"inline_clear_with_exit", @"expected":@"nav"}];
    [cases addObject:@{@"mode":@"disabled_exit_with_alternative", @"expected":@"alternative"}];
    [cases addObject:@{@"mode":@"identifier_only_exit", @"expected":@"nav"}];
    [cases addObject:@{@"mode":@"link_exit", @"expected":@"nav"}];
    [cases addObject:@{@"mode":@"no_exit_finite_recovery", @"expected":@"return"}];
    [cases addObject:@{@"mode":@"fresh_next_page_no_extra_back", @"expected":@"nav"}];
    NSMutableArray *results = [NSMutableArray new]; NSUInteger index = 0;
    for(NSDictionary *test in cases)
    {
        NSString *mode=test[@"mode"];
        NSMutableDictionary *row=[@{@"name":[NSString stringWithFormat:@"paywall_exit_role_%lu_%@",(unsigned long)index++,mode], @"input_kind":[mode isEqual:@"original"] ? @"original recorded frame" : @"synthetic mutation of recorded frame"} mutableCopy];
        @try
        {
            PGResetTestTransport(); PGHostStepSnapshotNodes=nil; NSError *error=nil;
            PGStepScreen *screen=[PGObservationTrace screenFromFrame:frame error:&error];
            Require(screen!=nil && error==nil,@"Original complete frame must decode through production codec");
            NSMutableArray *nodes=[screen.nodes mutableCopy];
            PGElementNode *nav=nil,*benefit=nil;
            for(PGElementNode *n in nodes) { if(n.rect.left==10 && n.rect.top==59 && n.rect.width==44) nav=n; if(n.rect.left==33 && n.rect.top==641 && n.rect.width==30) benefit=n; }
            Require(nav!=nil && benefit!=nil,@"Both recorded navigation and benefit nodes must remain intact");
            if([mode isEqual:@"original_reversed"]) nodes=[[[nodes reverseObjectEnumerator] allObjects] mutableCopy];
            if([mode isEqual:@"benefit_smaller"]) benefit.rect=(PGElementRect){33,641,12,12};
            if([mode isEqual:@"benefit_larger"]) benefit.rect=(PGElementRect){30,620,80,80};
            if([mode isEqual:@"localized_exit"] || [mode isEqual:@"resource_exit"]) nav.label=test[@"label"];
            if([mode hasPrefix:@"content_"]) { benefit.label=test[@"label"]; benefit.rect=(PGElementRect){330,59,24,24}; }
            if([mode isEqual:@"identifier_only_exit"]) { nav.identifier=@"navigation.back.button"; nav.label=@""; }
            if([mode isEqual:@"link_exit"]) nav.type=@"Link";
            if([test[@"expected"] isEqual:@"return"] || [mode isEqual:@"disabled_exit_with_alternative"])
                [nodes removeObject:nav];
            if([mode isEqual:@"unnamed_corner"] || [mode isEqual:@"named_content_corner"])
            { benefit.label=[mode isEqual:@"unnamed_corner"] ? @"" : @"Offer details"; benefit.rect=(PGElementRect){10,59,30,30}; }
            if([mode isEqual:@"input_value"] || [mode isEqual:@"input_label"])
            { benefit.type=@"TextField"; benefit.label=[mode isEqual:@"input_label"] ? @"Close" : @""; benefit.value=@"Close"; }
            if([mode isEqual:@"value_cannot_authorize"]) { benefit.label=@""; benefit.value=@"Close"; }
            if([mode isEqual:@"identifier_cannot_override_content"]) { benefit.label=@"Cancel anytime"; benefit.identifier=@"navigation.close.button"; benefit.rect=(PGElementRect){10,59,30,30}; }
            if([mode isEqual:@"disabled_exit"] || [mode isEqual:@"disabled_exit_with_alternative"])
            { benefit.label=@"Close"; benefit.enabled=@NO; benefit.rect=(PGElementRect){10,59,24,24}; }
            if([mode isEqual:@"invisible_exit"]) { benefit.label=@"Close"; benefit.visible=NO; }
            if([mode isEqual:@"payment_close_text"]) { benefit.label=@"Close and buy $9.99"; benefit.rect=(PGElementRect){10,59,24,24}; }
            if([mode hasPrefix:@"noninteractive_"])
            { benefit.type=@"StaticText"; benefit.clickable=NO; benefit.interactive=NO;
                benefit.label=[mode isEqual:@"noninteractive_close"] ? @"Close" : @"Back";
                benefit.value=[mode isEqual:@"noninteractive_value"] ? @"Close" : @""; }
            if([mode hasPrefix:@"inline_clear_"])
            { PGElementNode *entry=Node(@"TextField",@"",@"Promo code",(PGElementRect){24,400,300,44});
                benefit.label=@"Close";benefit.rect=(PGElementRect){300,410,24,24};[nodes addObject:entry]; }
            PGElementNode *alternative=nil;
            if([mode isEqual:@"disabled_exit_with_alternative"])
            { alternative=Node(@"Button",@"",@"Close",(PGElementRect){335,59,44,44});[nodes addObject:alternative]; }
            screen.nodes=nodes;
            NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log=[[PGEventLog alloc] initWithDirectory:directory];
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            NSMutableArray *observed=[NSMutableArray new];row[@"steps"]=observed;
            NSUInteger rounds=[mode isEqual:@"no_exit_finite_recovery"] ? 3 : 1;
            for(NSUInteger round=0;round<rounds;round++)
            {
                // Each round represents a new post-command capture, rather
                // than three calls against the same old observation object.
                if(round>0) {screen.observationID=NSUUID.UUID.UUIDString;screen.captureStartedAt=[log currentUptime];}
                [policy beginStep];[gate beginStep];
                PGOverlayDecision *d=[gate decisionForScreen:screen application:app];
                [policy observeDecision:d scene:@"overlay"];
                Require([d.outcomeScene isEqual:@"paywall"] && policy.protectedScene,@"Role rejection must never release paywall to generic exploration");
                PGExecutionReceipt *receipt=nil;
                PGOperateResult result=[PGClockOperatePlayer traceOperate:d.operate nodes:nodes inApp:app cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:screen.screenSize policy:policy receipt:&receipt];
                [gate noteDecision:d succeeded:result==PGOperateResultSuccess];
                [observed addObject:@{@"act":d.operate.act ?: @"",@"text":d.operate.text ?: @"",@"rect":@[@(d.operate.rect.left),@(d.operate.rect.top),@(d.operate.rect.width),@(d.operate.rect.height)],@"result":@(result),@"injection_attempted":@(receipt.injectionAttempted)}];
                Require(result==PGOperateResultSuccess,@"Selected action must pass actual protected execution policy and Player");
                if([test[@"expected"] isEqual:@"return"])
                    Require(![d.operate.act isEqual:@"CLICK"],@"Content, value, disabled or unknown geometry must not obtain paywall exit injection permission");
                else
                {
                    PGElementNode *expected=[test[@"expected"] isEqual:@"alternative"] ? alternative : nav;
                    Require([d.operate.act isEqual:@"CLICK"] && d.operate.rect.left==expected.rect.left && d.operate.rect.top==expected.rect.top &&
                        [d.operate.text isEqual:expected.label],@"Explicit exit role must win before area, order or incidental keyword content");
                    Require(PGTestTapCount==1,@"Only the verified dedicated exit may reach the simulated tap transport");
                }
            }
            if([mode isEqual:@"no_exit_finite_recovery"])
                Require([observed[0][@"act"] isEqual:@"BACK"] && [observed[1][@"act"] isEqual:@"BACK"] && [observed[2][@"act"] isEqual:@"RESTART"] && PGTestLaunchCount==1,
                    @"No semantic exit retains the existing finite return/restart ladder without guessed coordinates");
            if([mode isEqual:@"fresh_next_page_no_extra_back"])
            {
                screen.nodes=@[Node(@"Button",@"ordinary.home",@"Read article",(PGElementRect){40,200,120,44})];screen.fingerprint+=1;
                for(NSUInteger j=0;j<2;j++) { screen.observationID=NSUUID.UUID.UUIDString;screen.captureStartedAt=[log currentUptime];
                    [policy beginStep];[gate beginStep];PGOverlayDecision *next=[gate decisionForScreen:screen application:app];[policy observeDecision:next scene:@"overlay"];
                    Require(j==0 ? (next.action==PGOverlayActionOperate && next.operate.act.length==0 && policy.protectedScene) : next.action==PGOverlayActionNone,@"Fresh ordinary observations confirm departure; do not send an extra BACK/restart after successful exit"); }
            }
            [log finish];
            NSString *lines=[NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
            NSMutableArray *events=[NSMutableArray new];for(NSString *line in [lines componentsSeparatedByString:@"\n"]) if(line.length) [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
            row[@"events"]=events;
            [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
            row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        [results addObject:row];
    }
    return results;
}
