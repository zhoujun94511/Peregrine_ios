// Included only by test_dynamic_identity.py's temporary driver, after the
// existing preparation and recovery-value helpers. No alternate identity code.
#import "PGExplorationState.h"
#import "PGElementGeometry.h"

static PGElementNode *DIText(NSString *identifier, NSString *label, NSInteger y)
{
    PGElementNode *n=Node(label,20);n.type=@"StaticText";n.identifier=identifier;
    n.clickable=NO;n.interactive=NO;n.rect=(PGElementRect){20,y,300,25};return n;
}
static PGRecoveryValueScreen *DIScreen(BOOL covered)
{
    PGRecoveryValueScreen *s=RVScreen(@"Button",covered);
    s.nodes[0].label=@"Refresh (1)";s.nodes[0].value=@"1";
    s.nodes=[s.nodes arrayByAddingObjectsFromArray:@[DIText(@"page.title",@"Collection",60),DIText(@"page.section",@"Overview",100)]];
    [PGElementNode assignPaths:s.nodes parentPath:@""];return s;
}
static void DIBadge(PGStepScreen *s, NSUInteger value)
{
    s.nodes[0].value=[NSString stringWithFormat:@"%lu",(unsigned long)value];
    s.nodes[0].label=[NSString stringWithFormat:@"Refresh (%lu)",(unsigned long)value];
}
static NSString *DIRecoveryKey(PGStepScreen *s)
{return [PGRecoveryIdentity evidenceForScreen:s salt:@"one-run"][@"key"];}
static NSArray<NSDictionary *> *PGDynamicIdentityScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    void (^run)(NSString *,void (^)(PGPreparationLog *,PGRecoveryProbe *,NSTimeInterval *))=
    ^(NSString *name,void (^body)(PGPreparationLog *,PGRecoveryProbe *,NSTimeInterval *)) {
        PGResetTestTransport();__block NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];log.clock=^NSTimeInterval{return now;};
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        NSMutableDictionary *row=[@{@"name":[@"dynamic_identity_" stringByAppendingString:name]} mutableCopy];
        @try {body(log,probe,&now);row[@"passed"]=@YES;}
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];row[@"metrics"]=[log.anomalies fields][@"anomalies"] ?: @{};
        [rows addObject:row];[log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    for(NSString *type in @[@"Button",@"UIButton"])
        run([@"badge_churn_" stringByAppendingString:type],^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=DIScreen(NO);s.nodes[0].type=type;
            PGExplorationStateMemory *m=[PGExplorationStateMemory new];
            PGExplorationState *first=[m observeNodes:s.nodes activity:s.activity];NSString *key=DIRecoveryKey(s);
            for(NSUInteger i=2;i<30;i++)
            {
                DIBadge(s,i);PGExplorationState *next=[m observeNodes:s.nodes activity:s.activity];
                Check([first.pageKey isEqual:next.pageKey] && [[first actionKeyForNode:s.nodes[0]] isEqual:[next actionKeyForNode:s.nodes[0]]],
                    @"Value-backed badge churn must preserve page and attempted target identity");
                Check(![first.contentKey isEqual:next.contentKey] && [first.valueKey isEqual:next.valueKey],@"Raw content remains observable without a new form state");
                Check([key isEqual:DIRecoveryKey(s)],@"The same badge cannot fake a changed recovery destination");
            }
        });
    for(NSString *mode in @[@"missing_id",@"missing_value",@"mismatched_value",@"no_context",@"one_anchor",@"duplicate_id",@"state_control",@"numbered_target",@"bare_number",@"arbitrary_label",
        @"anonymous_anchors",@"duplicate_anchor_ids",@"duplicate_anchor_labels",@"hidden_second_anchor",@"negative_second_anchor",@"oversize_value",@"non_ascii_value"])
        run([@"literal_boundary_" stringByAppendingString:mode],^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=DIScreen(NO);
            if([mode isEqual:@"missing_id"]) s.nodes[0].identifier=@"";
            if([mode isEqual:@"no_context"]) s.nodes=@[s.nodes[0]];
            if([mode isEqual:@"one_anchor"]) s.nodes=@[s.nodes[0],s.nodes[s.nodes.count-2]];
            if([mode isEqual:@"duplicate_id"]) {PGElementNode *duplicate=Node(@"Other",220);duplicate.identifier=s.nodes[0].identifier;s.nodes=[s.nodes arrayByAddingObject:duplicate];}
            if([mode isEqual:@"state_control"]) s.nodes[0].type=@"Switch";
            if([mode isEqual:@"anonymous_anchors"]) {s.nodes[s.nodes.count-2].identifier=@"";s.nodes.lastObject.identifier=@"";}
            if([mode isEqual:@"duplicate_anchor_ids"]) s.nodes.lastObject.identifier=s.nodes[s.nodes.count-2].identifier;
            if([mode isEqual:@"duplicate_anchor_labels"]) s.nodes.lastObject.label=s.nodes[s.nodes.count-2].label;
            if([mode isEqual:@"hidden_second_anchor"]) s.nodes.lastObject.visible=NO;
            if([mode isEqual:@"negative_second_anchor"]) s.nodes.lastObject.geometry=[PGElementGeometry geometryFromFields:@{@"frame":@[@20,@100,@300,@25],@"clip":@[@0,@0,@1,@1]}];
            if([mode isEqual:@"numbered_target"]) s.nodes[0].label=@"Chapter 1";
            if([mode isEqual:@"bare_number"]) s.nodes[0].label=@"1";
            if([mode isEqual:@"arbitrary_label"]) s.nodes[0].label=@"First item";
            if([mode isEqual:@"missing_value"]) s.nodes[0].value=@"";
            if([mode isEqual:@"mismatched_value"]) s.nodes[0].value=@"90";
            if([mode isEqual:@"oversize_value"]) {s.nodes[0].value=@"1234567890";s.nodes[0].label=@"Refresh (1234567890)";}
            if([mode isEqual:@"non_ascii_value"]) {s.nodes[0].value=@"１";s.nodes[0].label=@"Refresh (１)";}
            PGExplorationStateMemory *m=[PGExplorationStateMemory new];PGExplorationState *before=[m observeNodes:s.nodes activity:nil];
            NSString *key=DIRecoveryKey(s);
            DIBadge(s,2);
            if([mode isEqual:@"numbered_target"]) s.nodes[0].label=@"Chapter 2";
            if([mode isEqual:@"bare_number"]) s.nodes[0].label=@"2";
            if([mode isEqual:@"arbitrary_label"]) s.nodes[0].label=@"Second item";
            if([mode isEqual:@"missing_value"]) s.nodes[0].value=@"";
            if([mode isEqual:@"mismatched_value"]) s.nodes[0].value=@"91";
            if([mode isEqual:@"oversize_value"]) {s.nodes[0].value=@"1234567891";s.nodes[0].label=@"Refresh (1234567891)";}
            if([mode isEqual:@"non_ascii_value"]) {s.nodes[0].value=@"２";s.nodes[0].label=@"Refresh (２)";}
            PGExplorationState *after=[m observeNodes:s.nodes activity:nil];
            Check(![before.pageKey isEqual:after.pageKey] && ![key isEqual:DIRecoveryKey(s)],@"Unproven badge/number changes remain literal semantic distinctions");
        });
    for(NSNumber *nested in @[@NO,@YES])
        run(nested.boolValue?@"row_nested_targets":@"row_flat_targets",^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
            NSArray *a=PGCommonStateRow(@"row",@"First item",nested.boolValue,200);
            NSArray *b=PGCommonStateRow(@"row",@"Second item",nested.boolValue,200);
            NSArray *context=@[DIText(@"page.title",@"Collection",60),DIText(@"page.section",@"Overview",100)];
            PGElementNode *x=PGCommonStateButton(a),*y=PGCommonStateButton(b);
            x.label=@"Open (1)";x.value=@"1";y.label=@"Open (2)";y.value=@"2";
            PGExplorationStateMemory *m=[PGExplorationStateMemory new];
            PGExplorationState *before=[m observeNodes:[a arrayByAddingObjectsFromArray:context] activity:nil];
            PGExplorationState *after=[m observeNodes:[b arrayByAddingObjectsFromArray:context] activity:nil];
            Check([before.pageKey isEqual:after.pageKey] && ![[before actionKeyForNode:x] isEqual:[after actionKeyForNode:y]],@"Changed row items are new targets on the same list page");
            PGRecoveryValueScreen *s=DIScreen(NO);s.nodes=[a arrayByAddingObjectsFromArray:context];NSString *key=DIRecoveryKey(s);
            s.nodes=[b arrayByAddingObjectsFromArray:context];Check(![key isEqual:DIRecoveryKey(s)],@"Row labels must never be treated as decorative badges");
        });
    for(NSString *change in @[@"title",@"section",@"controller",@"identifier",@"label_prefix",@"activity"])
        run([@"real_semantic_change_" stringByAppendingString:change],^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
            PGRecoveryValueScreen *s=DIScreen(NO);PGExplorationStateMemory *m=[PGExplorationStateMemory new];
            PGExplorationState *a=[m observeNodes:s.nodes activity:s.activity];NSString *key=DIRecoveryKey(s);
            if([change isEqual:@"title"]) s.nodes[s.nodes.count-2].label=@"Archive";
            if([change isEqual:@"section"]) s.nodes.lastObject.label=@"Details";
            if([change isEqual:@"controller"]) s.nodes[0].controller=@"DetailController";
            if([change isEqual:@"identifier"]) s.nodes[0].identifier=@"another.control";
            if([change isEqual:@"label_prefix"]) s.nodes[0].label=@"Explore (1)";
            if([change isEqual:@"activity"]) s.activity=@"Other.Host";
            PGExplorationState *b=[m observeNodes:s.nodes activity:s.activity];
            BOOL passive=[@[@"title",@"section"] containsObject:change];
            if(passive)
                Check([a.pageKey isEqual:b.pageKey] && ![a.contentKey isEqual:b.contentKey] && [key isEqual:DIRecoveryKey(s)],
                    @"Passive text alone cannot prove a structural page or a recovered destination");
            else {
                Check(![a.pageKey isEqual:b.pageKey] && ![[a actionKeyForNode:s.nodes[0]] isEqual:[b actionKeyForNode:s.nodes[0]]],@"Real control and controller changes remain explorable");
                Check(![key isEqual:DIRecoveryKey(s)],@"Recovery must distinguish actual structural destination changes");
            }
        });
    run(@"anchored_caption_is_content_not_page",^(PGPreparationLog *log,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGRecoveryValueScreen *s=DIScreen(NO);PGElementNode *caption=DIText(@"status.caption",@"Count 1",150);
        s.nodes=[s.nodes arrayByAddingObject:caption];
        PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
        PGExplorationState *before=[memory observeNodes:s.nodes activity:s.activity];NSString *key=DIRecoveryKey(s);
        caption.label=@"Count 2";PGExplorationState *after=[memory observeNodes:s.nodes activity:s.activity];
        Check([before.pageKey isEqual:after.pageKey] && [[before actionKeyForNode:s.nodes[0]] isEqual:[after actionKeyForNode:s.nodes[0]]] &&
            ![before.contentKey isEqual:after.contentKey] && [key isEqual:DIRecoveryKey(s)],
            @"Two fixed anchors cannot promote a changing passive caption into page, target or recovery identity");
    });
    run(@"anchored_caption_model_never_confirms_navigation",^(PGPreparationLog *log,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGRecoveryValueScreen *s=DIScreen(NO);PGElementNode *caption=DIText(@"status.caption",@"Count 1",150);
        s.nodes=[s.nodes arrayByAddingObject:caption];
        PGModel *m=[PGModel new];m.skipRestart=YES;
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log];
        Observe(f,s);CoreExecute(f,Choice(m,s),s,log);
        caption.label=@"Count 2";Observe(f,s);[f finishStep];Observe(f,s);
        Check(![m.planningOutcome[@"result"] isEqual:@"navigation"] && m.graph.states.count==1 && m.graph.transitions.count==0,
            @"Actual Player receipt plus two caption plateaus cannot create a confirmed edge or novel page");
    });
    run(@"anchored_caption_recovery_preserves_failed_budget",^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
        PGModel *m=[PGModel new];m.skipRestart=YES;
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:log.clock];
        PGRecoveryValueScreen *s=DIScreen(YES);PGElementNode *caption=DIText(@"status.caption",@"Count 1",150);
        s.nodes=[s.nodes arrayByAddingObject:caption];PGBlockRecovery *guard=[PGBlockRecovery new];
        RVBack(f,probe,log,s,RVExhaust(f,m,s,guard,now),NO,now);
        caption.label=@"Count 2";for(NSUInteger i=0;i<4;i++) RVFeedbackObservation(f,probe,log,s,now);
        Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"not_recovered"] && RVCount(log,@"preparation_budget",@"progress")==0,
            @"A caption plateau after ineffective Back cannot confirm recovery or clear real preparation failures");
    });
    run(@"model_churn_has_no_new_pages_edges_or_targets",^(PGPreparationLog *log,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGModel *m=[PGModel new];m.skipRestart=YES;NSMutableArray *events=[NSMutableArray new];
        m.planningEventHandler=^(NSDictionary *e){[events addObject:e];[log recordEventType:@"exploration_planning" fields:e];};PGRecoveryValueScreen *s=DIScreen(NO);
        s.nodes=@[s.nodes[0],s.nodes[s.nodes.count-2],s.nodes.lastObject];
        for(NSUInteger i=0;i<40 && !m.explorationExhausted;i++)
        {
            DIBadge(s,i+1);[m observePlanningNodes:s.nodes activity:s.activity];
            PGOperate *op=[m operateForNodes:s.nodes activity:s.activity];
            [m notePlanningExecution:op succeeded:YES attempted:YES executionID:NSUUID.UUID.UUIDString];
            [m observePlanningNodes:s.nodes activity:s.activity];[m observePlanningNodes:s.nodes activity:s.activity];
        }
        NSUInteger page=0,target=0,edge=0;for(NSDictionary *e in events) if([e[@"stage"] isEqual:@"novelty"])
        {page += [e[@"kind"] isEqual:@"page"];target += [e[@"kind"] isEqual:@"target"];edge += [e[@"kind"] isEqual:@"edge"];}
        Check(m.graph.states.count==1 && m.graph.transitions.count==0 && page==0 && edge==0 && target==1,
            @"Production Model/Graph may credit the original target once, never badge-generated pages/edges/targets");
        Check(m.explorationExhausted,@"Finite ordinary exploration budget must still terminate through its existing escapes");
    });
    run(@"same_layout_controller_pages_and_revisit",^(PGPreparationLog *log,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGModel *m=[PGModel new];m.skipRestart=YES;PGRecoveryValueScreen *a=DIScreen(NO),*b=DIScreen(NO);
        m.planningEventHandler=^(NSDictionary *e){[log recordEventType:@"exploration_planning" fields:e];};
        a.nodes=@[a.nodes[0],a.nodes[a.nodes.count-2],a.nodes.lastObject];
        b.nodes=@[b.nodes[0],b.nodes[b.nodes.count-2],b.nodes.lastObject];b.nodes[0].controller=@"DetailController";
        [m observePlanningNodes:a.nodes activity:a.activity];NSString *home=m.planningState.pageKey;
        PGOperate *op=[m operateForNodes:a.nodes activity:a.activity];[m notePlanningExecution:op succeeded:YES attempted:YES executionID:@"go"];
        [m observePlanningNodes:b.nodes activity:b.activity];[m observePlanningNodes:b.nodes activity:b.activity];
        Check([m.planningOutcome[@"result"] isEqual:@"navigation"] && [m.planningOutcome[@"new_page"] boolValue],@"Identical controls in a different controller retain a distinct page family");
        PGOperate *fresh=[m operateForNodes:b.nodes activity:b.activity];Check(![fresh.actionID isEqual:op.actionID],@"New business page owns its own safe frontier");
        [m notePlanningExecution:fresh succeeded:YES attempted:YES executionID:@"return"];
        [m observePlanningNodes:a.nodes activity:a.activity];[m observePlanningNodes:a.nodes activity:a.activity];
        Check([home isEqual:m.planningState.pageKey] && ![m.planningOutcome[@"new_page"] boolValue] && m.graph.states.count==2,@"Revisiting a known business page restores its identity and attempts");
    });
    for(NSNumber *modelBack in @[@NO,@YES])
        for(NSString *source in @[@"snapshot",@"stub"])
            run([NSString stringWithFormat:@"recovery_badge_%@_%@",source,modelBack.boolValue?@"model":@"explicit"],^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
                PGModel *m=[PGModel new];m.skipRestart=YES;PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:log.clock];
                PGRecoveryValueScreen *s=DIScreen(YES);s.source=source;PGBlockRecovery *guard=[PGBlockRecovery new];
                RVBack(f,probe,log,s,RVExhaust(f,m,s,guard,now),modelBack.boolValue,now);
                for(NSUInteger i=0;i<4;i++) {DIBadge(s,i<2?2:3);RVFeedbackObservation(f,probe,log,s,now);}
                Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"not_recovered"] && RVCount(log,@"preparation_budget",@"progress")==0,
                    @"Two-frame badge plateaus must not confirm recovery or reset real Feedback failures");
                PGOperate *next=nil;for(NSUInteger i=0;i<20 && !next;i++)
                {DIBadge(s,i+4);*now+=.6;Observe(f,s);next=[f recoveryForSignature:@"badge-churn" guard:guard allowsRestart:NO];
                    if(!next){[f prepareOperate:Choice(m,s) screen:s];[f finishStep];}}
                Check(next.act.length && ![next.act isEqual:@"BACK"] && RVCount(log,@"preparation_budget",@"exhausted")==1,@"Continuous failure gets one preparation BACK and then bounded escalation");
            });
    run(@"real_controller_exit_resets_feedback_once",^(PGPreparationLog *log,PGRecoveryProbe *probe,NSTimeInterval *now) {
        PGModel *m=[PGModel new];m.skipRestart=YES;PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:log clock:log.clock];
        PGRecoveryValueScreen *s=DIScreen(YES);PGBlockRecovery *guard=[PGBlockRecovery new];
        RVBack(f,probe,log,s,RVExhaust(f,m,s,guard,now),NO,now);
        PGRecoveryValueScreen *destination=DIScreen(YES);destination.nodes[0].controller=@"DetailController";
        for(NSUInteger i=0;i<2;i++){DIBadge(destination,i+2);RVFeedbackObservation(f,probe,log,destination,now);}
        Check([log.recovery.lastFinishedEpisode[@"result"] isEqual:@"recovered"] && RVCount(log,@"preparation_budget",@"progress")==1,
            @"A changed controller must confirm real exit and reset once despite changing badge");
        Observe(f,destination);[f finishStep];Check(RVCount(log,@"preparation_budget",@"progress")==1,@"Confirmed recovery cannot reset twice");
    });
    run(@"label_tokens_do_not_alias_literal_marker",^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGRecoveryValueScreen *s=DIScreen(NO);PGExplorationStateMemory *m=[PGExplorationStateMemory new];
        PGExplorationState *a=[m observeNodes:s.nodes activity:nil];NSString *key=DIRecoveryKey(s);
        s.nodes[0].label=@"Refresh (#)";s.nodes[0].value=@"";
        Check(![a.pageKey isEqual:[m observeNodes:s.nodes activity:nil].pageKey] && ![key isEqual:DIRecoveryKey(s)],@"Canonical badge tuples must not collide with literal labels");
    });
    run(@"lone_caption_remains_content",^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGRecoveryValueScreen *s=DIScreen(NO);s.nodes=@[s.nodes[0],s.nodes.lastObject];
        PGExplorationStateMemory *m=[PGExplorationStateMemory new];PGExplorationState *a=[m observeNodes:s.nodes activity:nil];NSString *key=DIRecoveryKey(s);
        s.nodes.lastObject.label=@"Changed caption";PGExplorationState *b=[m observeNodes:s.nodes activity:nil];
        Check([a.pageKey isEqual:b.pageKey] && ![a.contentKey isEqual:b.contentKey] && [key isEqual:DIRecoveryKey(s)],@"One caption is insufficient business-page evidence; its exact text remains content");
    });
    run(@"reorder_and_passive_values_keep_identity",^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGRecoveryValueScreen *s=DIScreen(NO);PGExplorationStateMemory *m=[PGExplorationStateMemory new];
        PGExplorationState *a=[m observeNodes:s.nodes activity:nil];NSString *key=DIRecoveryKey(s);
        PGElementNode *button=s.nodes[0];s.nodes.lastObject.value=@"changing body payload";
        s.nodes=s.nodes.reverseObjectEnumerator.allObjects;PGExplorationState *b=[m observeNodes:s.nodes activity:nil];
        Check([a.pageKey isEqual:b.pageKey] && [[a actionKeyForNode:button] isEqual:[b actionKeyForNode:button]] && [key isEqual:DIRecoveryKey(s)],@"Order and passive values cannot manufacture page or action identity");
    });
    run(@"identity_never_rewrites_execution_label_or_evidence",^(PGPreparationLog *l,PGRecoveryProbe *p,NSTimeInterval *now) {
        PGRecoveryValueScreen *s=DIScreen(NO);PGElementNode *n=s.nodes[0];n.enabled=@NO;
        NSString *path=n.path;PGElementRect rect=n.rect;
        [[PGExplorationStateMemory new] observeNodes:s.nodes activity:nil];NSDictionary *e=[PGRecoveryIdentity evidenceForScreen:s salt:@"run"];
        Check([n.label isEqual:@"Refresh (1)"] && [n.value isEqual:@"1"] && !n.enabled.boolValue && [n.path isEqual:path] && n.rect.left==rect.left && n.geometry==nil && n.hitTest==nil,
            @"Semantic comparison cannot mutate labels, values, geometry, enabled state or execution provenance");
        Check(![[e description] containsString:@"Refresh"] && ![[e description] containsString:@"Collection"],@"Recovery emits only salted identity evidence, never raw source text");
    });
    return rows;
}
