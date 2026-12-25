// Host public snapshots -> actual trace codec -> selector -> readiness -> Player.
// Only XCTest transport and PGStepScreen's property carrier are substituted.
#import "PGOperatePlayer.h"
#import "PGExecutionReceipt.h"
#import "PGElementQuery.h"
@interface PGOperateSelector (PGOwnershipConsumerProbe)
- (NSArray<PGElementNode *> *)eligibleNodesIn:(NSArray<PGElementNode *> *)roots;
@end
static CGRect OwnershipConsumerFrame(void) { return CGRectMake(40,320,240,60); }
static PGHostPublicSnapshot *OwnershipConsumerRoot(NSString *kind)
{
    CGRect frame=OwnershipConsumerFrame();
    BOOL same=[@[@"same_geometry",@"same_geometry_sibling",@"anonymous_same_geometry",@"anonymous_same_geometry_sibling"] containsObject:kind];
    PGHostPublicSnapshot *glyph=Snapshot([kind isEqual:@"raw_icon"]?XCUIElementTypeIcon:XCUIElementTypeImage,
        @"glyph",@"",same?frame:CGRectMake(130,330,40,40),nil);
    BOOL anonymous=[@[@"anonymous",@"anonymous_same_geometry",@"anonymous_same_geometry_sibling"] containsObject:kind];
    PGHostPublicSnapshot *owner=Snapshot(XCUIElementTypeButton,anonymous?@"":@"owner",anonymous?@"":@"Browse",frame,@[glyph]);
    if([kind isEqual:@"nested_wrappers"]) owner.children=@[Snapshot(XCUIElementTypeOther,@"wrapper",@"",frame,@[glyph])];
    if([@[@"nested_owner",@"nested_other_owner",@"nested_inner_ready"] containsObject:kind])
        owner.children=@[Snapshot(XCUIElementTypeButton,@"inner",@"Inner",CGRectMake(110,325,80,50),@[glyph])];
    if([kind isEqual:@"owner_disabled"] || [kind isEqual:@"disabled_target"]) owner.enabled=NO;
    if([kind isEqual:@"owner_purchase"]) owner.label=@"Subscribe $9.99 per month";
    if([kind isEqual:@"sibling"] || [kind isEqual:@"same_geometry_sibling"] || [kind isEqual:@"anonymous_same_geometry_sibling"]) { owner.children=@[]; return Root(@[owner,glyph]); }
    if([kind isEqual:@"other_control"]) return Root(@[owner,Snapshot(XCUIElementTypeButton,@"independent",@"Other",glyph.frame,nil)]);
    return Root(@[owner]);
}
static PGStepScreen *OwnershipConsumerCapture(NSString *kind, NSMutableDictionary *audit)
{
    PGStepScreen *screen=NavigationScreen(OwnershipConsumerRoot(kind),NSUUID.UUID.UUIDString);
    NSMutableDictionary *wire=[NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:
        [PGObservationTrace fieldsForSnapshot:screen.fixtureSnapshot] options:0 error:NULL] options:NSJSONReadingMutableContainers error:NULL];
    NSMutableArray *nodes=wire[@"nodes"]; NSMutableDictionary *owner=nodes.firstObject,*glyph=nil;
    for(NSMutableDictionary *node in nodes) if([node[@"identifier"] isEqual:@"glyph"]) glyph=node;
    if([kind isEqual:@"icon_alias"]) glyph[@"type"]=@"Icon"; // Additional typed normalized-source codec input; raw Icon is exercised separately.
    if([kind isEqual:@"legacy"])
        for(NSMutableDictionary *node in nodes) { [node removeObjectForKey:@"ownership"]; node[@"nodeVersion"]=@5; }
    if([kind isEqual:@"cross_generation"]) glyph[@"ownership"][@"generation"]=@"different-capture";
    if([kind isEqual:@"duplicate_owner"]) [nodes addObject:[NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:owner options:0 error:NULL] options:NSJSONReadingMutableContainers error:NULL]];
    if([kind isEqual:@"missing_owner"] || [kind isEqual:@"orphan"])
        [nodes removeObject:owner];
    if([kind isEqual:@"nonsemantic_owner"]) owner[@"type"]=@"Image";
    NSError *error=nil;
    PGStepSnapshot *snapshot=[PGObservationTrace snapshotFromFields:wire error:&error];
    Require(snapshot && error==nil && [[PGObservationTrace fieldsForSnapshot:snapshot] isEqual:wire],@"consumer fixture must survive actual trace codec exactly before consumption");
    screen.fixtureSnapshot=snapshot; screen.nodes=snapshot.nodes;
    NSMutableArray *captures=audit[@"captures"]; if(!captures) audit[@"captures"]=captures=[NSMutableArray new];
    [captures addObject:@{@"kind":kind,@"snapshot":wire}];
    return screen;
}
static PGOperateSelector *OwnershipConsumerSelector(void)
{
    PGOperateSelector *selector=[[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
    selector.space=CGSizeMake(390,844); return selector;
}
static NSArray *OwnershipConsumerIDs(NSArray<PGElementNode *> *nodes)
{
    NSMutableArray *ids=[NSMutableArray new]; for(PGElementNode *node in nodes) [ids addObject:node.identifier?:@""]; return ids;
}
static PGOverlayDecision *OwnershipConsumerGate(PGStepScreen *screen,PGExecutionPolicy *policy,NSMutableDictionary *audit)
{
    NSMutableArray *calls=[NSMutableArray new]; NSString *scene=nil;
    PGOverlayDecision *decision=NavigationPipeline(screen,NavigationGate(^{return 100.0;}),&scene,calls);
    if(screen.outside) [policy holdForScene:@"outside"]; else [policy observeDecision:decision scene:scene];
    audit[@"gate_calls"]=calls; audit[@"gate_decision"]=[PGObservationTrace fieldsForDecision:decision]; audit[@"protected"]=@(policy.protectedScene);
    return decision;
}
static PGOperateResult OwnershipConsumerPlay(PGOperate *operate,PGStepScreen *screen,PGExecutionPolicy *policy,NSString *binding,NSMutableDictionary *audit)
{
    PGElementNode *target=[PGElementQuery nodeForOperate:operate inNodes:screen.nodes];
    XCUIElement *element=[XCUIElement new]; element.exists=YES; element.enabled=![binding isEqual:@"disabled"];
    element.elementType=XCUIElementTypeButton; element.identifier=target.identifier?:@""; element.label=target.label?:@"";
    element.frame=[binding isEqual:@"moved"]?CGRectMake(290,600,80,50):CGRectMake(target.rect.left+1,target.rect.top+1,target.rect.width,target.rect.height);
    PGTestElements=[binding isEqual:@"missing"]?@[]:([binding isEqual:@"duplicate"]?@[element,element]:@[element]);
    XCUIApplication *app=[XCUIApplication new]; app.state=XCUIApplicationStateRunningForeground;
    NSString *base=NSProcessInfo.processInfo.environment[@"PEREGRINE_OWNERSHIP_PLAYER_LOG_DIR"];
    if(!base) base=[NSTemporaryDirectory() stringByAppendingPathComponent:@"ownership-consumer"];
    NSString *directory=[base stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    PGEventLog *log=[[PGEventLog alloc] initWithDirectory:directory]; [log enableObservationTrace];
    [log.observationTrace recordScreen:screen stage:@"ownership_consumer_before_player" uptime:[log currentUptime]];
    PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:operate nodes:screen.nodes inApp:app cases:[PGCaseSchedule new] log:log timeoutMillis:1000 resolveElement:YES screen:screen.screenSize policy:policy receipt:&receipt];
    [log finish]; [log.observationTrace finishAt:[log currentUptime]];
    NSString *events=[NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *line in [events componentsSeparatedByString:@"\n"])
        if(line.length) [rows addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
    audit[@"player_events"]=rows; audit[@"player_result"]=@(result); audit[@"injection_attempted"]=@(receipt.injectionAttempted);
    audit[@"injections"]=@(PGTestTapCount); audit[@"binding_queries"]=@(PGTestQueryCount); audit[@"binding_snapshots"]=@(PGTestElementSnapshotCount); audit[@"hittable_reads"]=@(PGTestHittableReadCount);
    audit[@"points"]=PGTestInjectionPoints; audit[@"player_trace_path"]=log.observationTrace.filePath;
    return result;
}
static PGTargetReadinessStatus OwnershipConsumerPrepare(PGTargetReadiness *readiness,PGOperate *operate,NSArray *source,PGStepScreen *current,NSTimeInterval now,NSMutableDictionary *audit)
{
    PGTargetReadinessStatus status=[readiness prepareOperate:operate sourceNodes:source observedNodes:current.nodes activity:@"Ownership.Consumer" readable:YES now:now];
    NSMutableArray *statuses=audit[@"readiness_statuses"]; if(!statuses) audit[@"readiness_statuses"]=statuses=[NSMutableArray new];
    [statuses addObject:@(status)]; return status;
}
static NSUInteger OwnershipConsumerScenarios(NSMutableArray *results)
{
    NSUInteger start=results.count;
    void (^run)(NSString *,void (^)(NSMutableDictionary *))=^(NSString *name,void (^body)(NSMutableDictionary *)) {
        PGResetTestTransport(); NSMutableDictionary *row=[@{@"name":[@"ownership_consumer_" stringByAppendingString:name],@"passed":@NO} mutableCopy];
        @try { body(row); row[@"passed"]=@YES; } @catch(NSException *e) { row[@"reason"]=e.reason?:e.name; }
        [results addObject:row];
    };
    for(NSString *kind in @[@"descendant",@"icon_alias",@"sibling",@"legacy",@"cross_generation",@"duplicate_owner",@"nested_owner",@"owner_disabled",@"owner_filtered",@"owner_purchase",@"owner_target_filtered",@"missing_owner",@"nonsemantic_owner",@"owner_banned",@"owner_blocked"])
        run([@"candidate_" stringByAppendingString:kind],^(NSMutableDictionary *a){
            PGStepScreen *screen=OwnershipConsumerCapture(kind,a); PGOperateSelector *selector=OwnershipConsumerSelector();
            if([kind isEqual:@"owner_filtered"]) selector.nodeEligibility=^BOOL(PGElementNode *node){return ![node.identifier isEqual:@"owner"];};
            if([kind isEqual:@"owner_target_filtered"]) selector.target=@"glyph";
            PGElementNode *owner=PipelineNode(screen.nodes,@"owner"),*glyph=PipelineNode(screen.nodes,@"glyph");
            NSArray<PGElementNode *> *eligible=[selector eligibleNodesIn:screen.nodes]; a[@"candidate_ids"]=OwnershipConsumerIDs(eligible);
            NSSet *banned=nil;
            if([@[@"owner_banned",@"owner_blocked"] containsObject:kind])
            {
                selector.target=@"Button";
                PGOperate *prior=[selector operateForNodes:screen.nodes activity:@"Ownership.Consumer" reward:0];
                [selector rollbackLatestUninjectedChoice]; selector.target=nil;
                if([kind isEqual:@"owner_banned"]) banned=[NSSet setWithObject:prior.actionID];
                else [selector blacklistActionID:prior.actionID];
            }
            PGOperate *choice=[selector operateForNodes:screen.nodes activity:@"Ownership.Consumer" reward:0 avoiding:banned forceRandom:NO]; a[@"choice"]=[PGObservationTrace fieldsForOperate:choice];
            BOOL unproven=[@[@"sibling",@"legacy",@"cross_generation",@"duplicate_owner",@"missing_owner",@"nonsemantic_owner"] containsObject:kind];
            BOOL noCandidate=[@[@"owner_disabled",@"owner_filtered",@"owner_purchase",@"owner_target_filtered",@"owner_banned",@"owner_blocked"] containsObject:kind];
            if(unproven) Require([eligible containsObject:glyph],@"unproven ownership cannot merge an independent/legacy/cross-generation/ambiguous icon");
            else if([kind isEqual:@"nested_owner"])
                Require(eligible.count==2 && [eligible containsObject:owner] && [eligible containsObject:PipelineNode(screen.nodes,@"inner")] && ![eligible containsObject:glyph],@"nested image must consolidate only into its nearest control, retaining both controls");
            else if(noCandidate) Require([choice.act isEqual:@"BACK"],@"ineligible/filtered/disabled/banned owner must not be bypassed by selecting its internal image");
            else Require(eligible.count==1 && [eligible.firstObject.type isEqual:@"Button"] && [choice.name isEqual:@"Button"],@"proven internal Image/Icon must consolidate into an already eligible owner");
            Require(PGTestTapCount==0,@"candidate selection alone cannot inject");
        });
    run(@"raw_exclusion_removes_owner_and_icon",^(NSMutableDictionary *a){
        PGElementExclusion *exclusion=[[PGElementExclusion alloc] initWithNames:@[@"owner"]];
        PGStepScreen *screen=NavigationScreenExcluding(OwnershipConsumerRoot(@"descendant"),@"excluded",exclusion);
        PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:[PGObservationTrace fieldsForSnapshot:screen.fixtureSnapshot] error:NULL];
        Require(decoded && decoded.nodes.count==0,@"actual raw exclusion must not leave an owned image surrogate");
        Require([[OwnershipConsumerSelector() operateForNodes:decoded.nodes activity:@"Ownership.Consumer" reward:0].act isEqual:@"BACK"] && PGTestTapCount==0,@"excluded compound control must never inject");
    });
    for(NSString *kind in @[@"descendant",@"nested_wrappers",@"nested_inner_ready",@"icon_alias",@"same_geometry",@"anonymous",@"anonymous_same_geometry",@"anonymous_same_geometry_sibling",@"sibling",@"same_geometry_sibling",@"legacy",@"cross_generation",@"other_control",@"duplicate_owner",@"nested_other_owner",@"orphan",@"stale_cover_second",@"disabled_target",@"raw_icon"])
        run([@"readiness_player_" stringByAppendingString:kind],^(NSMutableDictionary *a){
            BOOL positive=[@[@"descendant",@"nested_wrappers",@"nested_inner_ready",@"icon_alias",@"same_geometry",@"anonymous",@"anonymous_same_geometry",@"raw_icon"] containsObject:kind];
            NSString *sourceKind=(positive || [@[@"same_geometry_sibling",@"anonymous_same_geometry_sibling"] containsObject:kind])?kind:@"descendant";
            PGStepScreen *source=OwnershipConsumerCapture(sourceKind,a);
            PGOperateSelector *selector=OwnershipConsumerSelector(); selector.target=[kind isEqual:@"nested_inner_ready"]?@"inner":@"Button"; // Deterministic real selector, separate candidate inventory cases above.
            PGOperate *operate=[selector operateForNodes:source.nodes activity:@"Ownership.Consumer" reward:0]; a[@"choice"]=[PGObservationTrace fieldsForOperate:operate];
            PGTargetReadiness *readiness=[PGTargetReadiness new]; NSMutableArray *events=[NSMutableArray new]; readiness.eventHandler=^(NSDictionary *e){[events addObject:e];}; a[@"readiness_events"]=events;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            PGTargetReadinessStatus status=PGTargetReadinessWait;
            for(NSUInteger i=0;i<2 && status==PGTargetReadinessWait;i++)
            {
                NSString *observed=([kind isEqual:@"stale_cover_second"]?@"descendant":kind);
                PGStepScreen *current=OwnershipConsumerCapture(observed,a);
                if([kind isEqual:@"orphan"])
                {
                    // Current unrelated target shares the old rectangle but does
                    // not have the image's declared owner identity.
                    PGElementNode *target=Convert(Root(@[Snapshot(XCUIElementTypeButton,@"owner",@"Browse",OwnershipConsumerFrame(),nil)])).firstObject;
                    current.nodes=[current.nodes arrayByAddingObject:target];
                }
                if([kind isEqual:@"stale_cover_second"] && i==1)
                {
                    PGElementNode *stale=PipelineNode(source.nodes,@"glyph");
                    current.nodes=@[PipelineNode(current.nodes,@"owner"),stale];
                }
                OwnershipConsumerGate(current,policy,a); Require(!policy.protectedScene,@"ordinary consumer fixture unexpectedly entered a protected scene");
                status=OwnershipConsumerPrepare(readiness,operate,source.nodes,current,100+i*0.1,a);
                if(i==0 && positive) Require(status==PGTargetReadinessWait && PGTestTapCount==0 && !operate.exactTarget,@"first observation, including anonymous Button, must wait without injection");
                if(status==PGTargetReadinessReady)
                {
                    Require(operate.exactTarget,@"ready plan must keep final exact target verification");
                    PGOperateResult result=OwnershipConsumerPlay(operate,current,policy,@"verified",a);
                    Require(result==PGOperateResultSuccess && PGTestTapCount==1 && [a[@"injection_attempted"] boolValue],@"ready owned target must reach the real Player exactly once");
                    if(![@[@"anonymous",@"anonymous_same_geometry"] containsObject:kind])
                        Require(PGTestQueryCount>0 && PGTestElementSnapshotCount>0 && PGTestHittableReadCount==0,@"named owner must retain final public-snapshot binding");
                    else Require(PGTestQueryCount==0,@"anonymous Button retains the existing exact command path after two observations");
                }
            }
            if(positive) Require(status==PGTargetReadinessReady && PGTestTapCount==1,@"owned decoration must allow stable second observation through Player; distinct new generations are current evidence, not stale identity");
            else Require(status!=PGTargetReadinessReady && PGTestTapCount==0,@"independent/control/legacy/ambiguous/stale/disabled covers must preserve conservative readiness and zero injection");
        });
    for(NSString *binding in @[@"verified",@"missing",@"duplicate",@"disabled",@"moved"])
        run([@"final_binding_" stringByAppendingString:binding],^(NSMutableDictionary *a){
            PGStepScreen *source=OwnershipConsumerCapture(@"descendant",a); PGOperateSelector *selector=OwnershipConsumerSelector(); selector.target=@"Button";
            PGOperate *operate=[selector operateForNodes:source.nodes activity:@"Ownership.Consumer" reward:0]; PGTargetReadiness *readiness=[PGTargetReadiness new];
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; PGStepScreen *current=nil; PGTargetReadinessStatus status=PGTargetReadinessWait;
            for(NSUInteger i=0;i<2;i++) { current=OwnershipConsumerCapture(@"descendant",a); OwnershipConsumerGate(current,policy,a); Require(!policy.protectedScene,@"binding fixture must remain ordinary"); status=OwnershipConsumerPrepare(readiness,operate,source.nodes,current,100+i*0.1,a); }
            Require(status==PGTargetReadinessReady && operate.exactTarget,@"binding fixture requires a ready owned target");
            PGOperateResult result=OwnershipConsumerPlay(operate,current,policy,binding,a); BOOL verified=[binding isEqual:@"verified"];
            Require(result==(verified?PGOperateResultSuccess:PGOperateResultTargetNotFound) && PGTestTapCount==(verified?1:0),@"ownership cannot bypass missing/duplicate/disabled/moved final live binding");
            Require(PGTestQueryCount>0 && !PGTestHittableReadCount,@"final binding must still read public snapshot evidence");
        });
    for(NSString *scene in @[@"paywall",@"ad",@"picker",@"sheet"])
        run([@"protected_" stringByAppendingString:scene],^(NSMutableDictionary *a){
            PGHostPublicSnapshot *root=OwnershipConsumerRoot(@"descendant");
            if([scene isEqual:@"paywall"]) root.children=[root.children arrayByAddingObject:Snapshot(XCUIElementTypeButton,@"subscribe",@"Subscribe $9.99 per month",CGRectMake(20,620,320,60),nil)];
            if([scene isEqual:@"ad"]) root.children=[root.children arrayByAddingObjectsFromArray:@[Snapshot(XCUIElementTypeStaticText,@"ad",@"Advertisement",CGRectMake(20,120,300,30),nil),Snapshot(XCUIElementTypeButton,@"install",@"Install",CGRectMake(20,620,320,60),nil),Snapshot(XCUIElementTypeButton,@"skip",@"Skip ad",CGRectMake(300,60,70,40),nil)]];
            if([scene isEqual:@"picker"]) root.children=[root.children arrayByAddingObject:PlatformMarker(@"")];
            if([scene isEqual:@"sheet"]) root=Root(@[Snapshot(XCUIElementTypeSheet,@"sheet",@"",CGRectMake(0,100,390,744),root.children)]);
            PGStepScreen *screen=NavigationScreen(root,NSUUID.UUID.UUIDString);
            screen.fixtureSnapshot=[PGObservationTrace snapshotFromFields:[PGObservationTrace fieldsForSnapshot:screen.fixtureSnapshot] error:NULL]; screen.nodes=screen.fixtureSnapshot.nodes;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]; OwnershipConsumerGate(screen,policy,a);
            Require(policy.protectedScene,@"actual protected-scene gate must retain ownership of the page");
            PGOperateSelector *selector=OwnershipConsumerSelector(); selector.target=@"Browse";
            PGOperate *ordinary=[selector operateForNodes:screen.nodes activity:@"Ownership.Consumer" reward:0];
            Require([ordinary.act isEqual:@"CLICK"],@"protected denial fixture requires an ordinary compound target");
            PGOperateResult result=OwnershipConsumerPlay(ordinary,screen,policy,@"verified",a);
            Require(result==PGOperateResultSkipped && PGTestTapCount==0 && ![a[@"injection_attempted"] boolValue] && PGTestQueryCount==0,@"owned decorations cannot authorize ordinary binding/injection on a protected page");
        });
    return results.count-start;
}
