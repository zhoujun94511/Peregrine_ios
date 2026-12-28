#import "PGObservationTrace.h"

// These fixtures are unmodified capture_end observations. Only the clock and
// XCTest transport are substituted; Gate, recovery, model and log are real.
static PGStepScreen *FRRecorded(NSDictionary *fixture, NSString *role)
{
    for(NSDictionary *c in fixture[@"cases"])
        if([c[@"reviewed_role"] isEqual:role])
        {
            NSError *error=nil;
            PGStepScreen *s=[PGObservationTrace screenFromFrame:c[@"frame"] error:&error];
            Check(s!=nil && error==nil,@"Recorded form-role input must pass the production codec");
            return s;
        }
    Check(NO,@"Missing recorded form-role fixture"); return nil;
}
static PGStepScreen *FRChoices(NSArray<NSString *> *labels, NSString *entryType)
{
    NSMutableArray *nodes=[NSMutableArray new];
    for(NSUInteger i=0;i<labels.count;i++)
    {
        PGElementNode *n=Node(labels[i],20+(i%3)*120);
        n.rect=(PGElementRect){20+(NSInteger)(i%3)*120,400+(NSInteger)(i/3)*60,80,40};
        [nodes addObject:n];
    }
    if(entryType)
    {
        PGElementNode *entry=Node(@"",40);entry.type=entryType;entry.identifier=@"entry";
        entry.rect=(PGElementRect){40,150,250,40};[nodes insertObject:entry atIndex:0];
    }
    PGStepScreen *s=CoreScreen(@"Generic.Scene",nodes);s.fingerprint=1;return s;
}
static PGOverlayDecision *FRDecide(PGOverlayGate *gate,PGStepScreen *screen)
{
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    [gate beginStep];return [gate decisionForScreen:screen application:app];
}
static PGStepScreen *FRValueMenu(NSArray<NSString *> *labels)
{
    PGStepScreen *s=FRChoices(labels,nil);
    for(NSUInteger i=0;i<s.nodes.count;i++) s.nodes[i].rect=(PGElementRect){250,200+(NSInteger)i*45,80,40};
    PGElementNode *current=Node(labels.firstObject,40);current.rect=(PGElementRect){40,100,80,40};
    s.nodes=[s.nodes arrayByAddingObject:current];return s;
}
static NSArray *PGFormRoleScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_FORM_ROLE_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *results=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(PGPreparationLog *))=^(NSString *name,void (^body)(PGPreparationLog *)) {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        @try {Check(fixture[@"cases"]!=nil,@"Real frame fixture must be configured");body(log);
            [results addObject:@{@"name":[@"form_role_" stringByAppendingString:name],@"passed":@YES,@"events":log.rows ?: @[]}];}
        @catch(NSException *e) {[results addObject:@{@"name":[@"form_role_" stringByAppendingString:name],@"passed":@NO,@"reason":e.reason ?: e.name}];}
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    for(NSString *role in @[@"numeric_choice_panel",@"speed_choice_panel"])
    {
        scenario([@"recorded_" stringByAppendingString:role],^(PGPreparationLog *log) {
            PGStepScreen *s=FRRecorded(fixture,role);PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            for(NSUInteger i=0;i<6;i++)
                Check(FRDecide(gate,s).action==PGOverlayActionNone,@"A recorded noneditable selection panel must not start form recovery");
            for(NSDictionary *r in log.rows) Check(![r[@"event_type"] isEqual:@"form_recovery"],@"Ordinary choices must not emit form attempts, exits or restart requests");
            PGModel *m=[PGModel new];m.skipRestart=YES;
            [m setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:^NSTimeInterval{return 100;}];
            Observe(feedback,s);m.selector.target=[role isEqual:@"numeric_choice_panel"]?@"3":@"0.5X";
            PGOperate *op=Choice(m,s);
            Check([op.act isEqual:@"CLICK"] && [op.text containsString:m.selector.target],@"Gate-admitted selection must reach the real ordinary planner using its existing substring target contract");
            Check(PGTestTapCount==0,@"Classification and planning must not themselves inject");
        });
    }
    scenario(@"recorded_editable_form_still_dedicated",^(PGPreparationLog *log) {
        PGStepScreen *s=FRRecorded(fixture,@"editable_form");PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
        PGOverlayDecision *d=FRDecide(gate,s);
        Check([d.outcomeScene isEqual:@"form"] && [d.operate.act isEqual:@"TYPE"],@"The real email/task form must retain its dedicated one-fill path");
        [gate noteDecision:d succeeded:YES];
        for(NSUInteger i=0;i<8;i++)
        {
            PGOverlayDecision *next=FRDecide(gate,s);
            Check(next.action==PGOverlayActionOperate && ![next.operate.act isEqual:@"TYPE"],@"Unchanged real task form cannot refill or leak into ordinary exploration");
        }
    });
    scenario(@"real_form_to_real_choice_releases_after_confirmation",^(PGPreparationLog *log) {
        PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
        PGStepScreen *form=FRRecorded(fixture,@"editable_form");
        PGOverlayDecision *d=FRDecide(gate,form);[gate noteDecision:d succeeded:YES];
        d=FRDecide(gate,form);[gate noteDecision:d succeeded:YES];
        PGStepScreen *panel=FRRecorded(fixture,@"numeric_choice_panel");
        d=FRDecide(gate,panel);
        Check(d.action==PGOverlayActionOperate && d.operate.act.length==0,@"First departure observation must retain the existing protected wait");
        // Same recorded nodes, independently acquired observation. Re-reading
        // the original observation ID cannot count as a second departure.
        panel.observationID=NSUUID.UUID.UUIDString;
        Check(FRDecide(gate,panel).action==PGOverlayActionNone,@"A real ordinary choice must release after two departure observations");
    });
    NSArray *scalars=@[@"1",@"2",@"3",@"4",@"5",@"6"];
    NSArray *words=@[@"café",@"東京",@"العربية",@"हिन्दी",@"한글",@"คำ"];
    NSDictionary *panels=@{@"localized_numbers":@[@"١",@"٢",@"٣",@"٤",@"٥",@"٦"],
        @"ranges":@[@"1–10",@"11–20",@"21–30",@"31–40",@"41–50",@"51–60"],
        @"measured_values":@[@"10 ms",@"20 ms",@"30 ms",@"40 ms",@"50 ms",@"60 ms"],
        @"decimal_scales":@[@"0,5×",@"0,75×",@"1,0×",@"1,25×",@"1,5×",@"2,0×"]};
    for(NSString *name in panels)
        scenario(name,^(PGPreparationLog *log) {
            PGOverlayGate *gate=[PGOverlayGate new];gate.eventLog=log;
            Check(FRDecide(gate,FRValueMenu(panels[name])).action==PGOverlayActionNone,@"A distinct current value and aligned quantitative option menu must not start form recovery");
        });
    scenario(@"editable_numeric_task_keeps_protection",^(PGPreparationLog *log) {
        PGOverlayDecision *d=FRDecide([PGOverlayGate new],FRChoices(scalars,@"TextField"));
        Check([d.outcomeScene isEqual:@"form"] && [d.operate.act isEqual:@"TYPE"],@"Numeric options with a real editable destination must not be globally exempted");
    });
    scenario(@"multilingual_entry_free_word_bank_keeps_protection",^(PGPreparationLog *log) {
        PGOverlayDecision *d=FRDecide([PGOverlayGate new],FRChoices(words,nil));
        Check([d.outcomeScene isEqual:@"form"] && ![d.operate.act isEqual:@"CLICK"],@"Linguistic word-bank evidence must work without Latin text or an exposed field");
    });
    scenario(@"search_suggestions_remain_ordinary",^(PGPreparationLog *log) {
        Check(FRDecide([PGOverlayGate new],FRChoices(words,@"SearchField")).action==PGOverlayActionNone,@"Search suggestions do not constitute a task form");
    });
    scenario(@"hidden_entry_does_not_convert_quantitative_choices",^(PGPreparationLog *log) {
        PGStepScreen *s=FRValueMenu(scalars);PGElementNode *entry=Node(@"",40);entry.type=@"TextField";entry.visible=NO;
        s.nodes=[s.nodes arrayByAddingObject:entry];
        Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionNone,@"An invisible input is not positive form evidence");
    });
    scenario(@"unrelated_six_numbers_remain_ambiguous_and_protected",^(PGPreparationLog *log) {
        Check(FRDecide([PGOverlayGate new],FRChoices(scalars,nil)).action==PGOverlayActionOperate,@"Numbers without a current-value or grouped-range relation must not be globally exempted");
    });
    scenario(@"quantitative_grid_without_ancestry_remains_protected",^(PGPreparationLog *log) {
        PGStepScreen *s=FRRecorded(fixture,@"numeric_choice_panel");for(PGElementNode *n in s.nodes) n.ownership=nil;
        Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionOperate,@"Range and grid need retained common-container ancestry, not overlap alone");
    });
    scenario(@"duplicate_values_inside_grid_are_not_current_value_evidence",^(PGPreparationLog *log) {
        PGStepScreen *s=FRChoices(@[@"1",@"2",@"3",@"4",@"5",@"1"],nil);
        Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionOperate,@"A duplicate answer option is not a separate current-value control");
    });
    scenario(@"real_form_without_background_buttons_still_recognized",^(PGPreparationLog *log) {
        PGStepScreen *s=FRRecorded(fixture,@"editable_form");NSMutableArray *nodes=[NSMutableArray new];
        for(PGElementNode *n in s.nodes) if([n.type isEqual:@"TextField"] || [n.label isEqual:@"提交"] || [n.label isEqual:@"icon.close"]) [nodes addObject:n];
        s.nodes=nodes;Check([FRDecide([PGOverlayGate new],s).operate.act isEqual:@"TYPE"],@"A real form must not depend on unrelated background reward buttons to reach a chip count");
    });
    scenario(@"disabled_entry_is_not_filled",^(PGPreparationLog *log) {
        PGStepScreen *s=FRChoices(@[@"1",@"2",@"3",@"4"],@"TextField");s.nodes.firstObject.enabled=@NO;
        PGOverlayDecision *d=FRDecide([PGOverlayGate new],s);
        Check(d.action==PGOverlayActionOperate && [d.outcomeScene isEqual:@"form"] && ![d.operate.act isEqual:@"TYPE"],@"A visible disabled task field is still form evidence but cannot be selected for typing");
    });
    scenario(@"wide_primary_action_prevents_numeric_task_exemption",^(PGPreparationLog *log) {
        PGStepScreen *s=FRValueMenu(scalars);PGElementNode *submit=Node(@"Submit",30);submit.rect=(PGElementRect){30,650,320,44};
        s.nodes=[s.nodes arrayByAddingObject:submit];Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionOperate,@"An exposed primary task action keeps a numeric task protected even with repeated current text");
    });
    scenario(@"small_submission_prevents_numeric_task_exemption",^(PGPreparationLog *log) {
        for(NSString *label in @[@"Submit",@"提交",@"Enviar",@"Envoyer",@"제출",@"送信",@"إرسال",@"जमा करें"])
        {
            PGStepScreen *s=FRValueMenu(scalars);PGElementNode *submit=Node(label,40);submit.rect=(PGElementRect){40,600,90,44};
            s.nodes=[s.nodes arrayByAddingObject:submit];
            Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionOperate,@"A task submission control must veto choice exemption independently of its width or language");
        }
    });
    scenario(@"numeric_answers_and_ranges_in_one_list_stay_protected",^(PGPreparationLog *log) {
        PGStepScreen *s=FRRecorded(fixture,@"numeric_choice_panel");PGElementNode *collection=nil;
        for(PGElementNode *n in s.nodes) if([n.type isEqual:@"CollectionView"]) collection=n;
        NSUInteger i=0;for(PGElementNode *n in s.nodes) if([n.type isEqual:@"Button"])
            n.ownership=[PGNodeOwnership ownershipWithGeneration:collection.ownership.fields[@"generation"]
                path:[collection.ownership.fields[@"path"] stringByAppendingFormat:@"/0/%lu",(unsigned long)i++] ownerPath:nil];
        Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionOperate,@"A common collection ancestor alone cannot distinguish answer values/ranges from range navigation");
    });
    scenario(@"task_prompt_prevents_numeric_selection_exemption",^(PGPreparationLog *log) {
        PGStepScreen *s=FRRecorded(fixture,@"numeric_choice_panel");PGElementNode *prompt=Node(@"Choose the correct answer",20);
        prompt.type=@"StaticText";prompt.clickable=NO;prompt.interactive=NO;s.nodes=[s.nodes arrayByAddingObject:prompt];
        Check(FRDecide([PGOverlayGate new],s).action==PGOverlayActionOperate,@"A task prompt retains answer-bank protection even with range navigation shape");
    });
    scenario(@"partial_numeric_task_never_becomes_an_ordinary_menu",^(PGPreparationLog *log) {
        PGOverlayGate *gate=[PGOverlayGate new];PGStepScreen *s=FRValueMenu(scalars);PGElementNode *entry=Node(@"",40);entry.type=@"TextField";
        s.nodes=[s.nodes arrayByAddingObject:entry];Check([FRDecide(gate,s).outcomeScene isEqual:@"form"],@"First establish the actual task");
        NSMutableArray *partial=[s.nodes mutableCopy];[partial removeObject:entry];s.nodes=partial;
        for(NSUInteger i=0;i<4;i++) Check(FRDecide(gate,s).action==PGOverlayActionOperate,@"Known bank continuity must survive a partial observation that omits its input");
    });
    scenario(@"unknown_enabled_entry_remains_form_evidence",^(PGPreparationLog *log) {
        PGStepScreen *s=FRChoices(@[@"A",@"B",@"C",@"D"],@"TextField");PGElementNode *entry=s.nodes.firstObject;
        entry.enabled=nil;entry.clickable=NO;entry.interactive=NO;
        Check([FRDecide([PGOverlayGate new],s).operate.act isEqual:@"TYPE"],@"Public unknown flags do not negate a visible editable destination");
    });
    scenario(@"paywall_precedes_quantitative_choices",^(PGPreparationLog *log) {
        PGStepScreen *s=FRChoices(scalars,nil);NSMutableArray *nodes=[s.nodes mutableCopy];
        PGElementNode *offer=Node(@"Subscribe $9.99",30);offer.rect=(PGElementRect){30,600,300,50};[nodes addObject:offer];s.nodes=nodes;
        Check([FRDecide([PGOverlayGate new],s).outcomeScene isEqual:@"paywall"],@"Quantity choices cannot override payment protection");
    });
    scenario(@"ad_precedes_quantitative_choices",^(PGPreparationLog *log) {
        PGStepScreen *s=FRChoices(scalars,nil);NSMutableArray *nodes=[s.nodes mutableCopy];
        [nodes addObject:Node(@"Advertisement",20)];[nodes addObject:Node(@"Close",220)];s.nodes=nodes;
        Check([FRDecide([PGOverlayGate new],s).outcomeScene isEqual:@"ad"],@"Quantity choices cannot override advertisement protection");
    });
    return results;
}
