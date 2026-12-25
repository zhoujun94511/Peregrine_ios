// Original capture pairs and adversarial ownership changes. Production
// planning, preparation, permits, Player and receipts; device transport is fake.
#import "PGPreparationBudget.h"
#import "PGImageGate.h"
static PGStepScreen *DPDecode(NSDictionary *frame)
{
    NSError *error=nil;PGStepScreen *s=[PGObservationTrace screenFromFrame:frame error:&error];
    Check(s!=nil && error==nil,@"The unchanged recorded frame must pass the production codec");return s;
}
static BOOL DPSameNode(PGElementNode *a, PGElementNode *b)
{
    return [a.type isEqual:b.type] && [a.identifier isEqual:b.identifier] && [a.label isEqual:b.label] &&
        a.rect.left==b.rect.left && a.rect.top==b.rect.top && a.rect.width==b.rect.width && a.rect.height==b.rect.height;
}
static NSArray *DPControls(NSString *label,NSString *mode,BOOL child)
{
    PGElementNode *owner=CoreNode(@"",label,30);owner.rect=(PGElementRect){30,60,260,60};
    owner.ownership=[PGNodeOwnership ownershipWithGeneration:@"frame" path:@"0/1" ownerPath:nil];
    PGElementNode *other=CoreNode(@"other",@"Other section",30);other.rect=(PGElementRect){30,180,200,44};
    if([mode isEqual:@"container_owner"]) owner.type=@"Cell";
    if([mode isEqual:@"hidden_owner"]) owner.visible=NO;
    if([mode isEqual:@"enabled_conflict"]) owner.enabled=@NO;
    NSMutableArray *nodes=[@[owner,other] mutableCopy];
    if([mode isEqual:@"duplicate_owner_same_object"]) [nodes addObject:owner];
    if([mode isEqual:@"duplicate_owner"] || [mode isEqual:@"hidden_duplicate_owner"])
    {
        PGElementNode *duplicate=CoreNode(@"",label,30);duplicate.rect=owner.rect;duplicate.ownership=owner.ownership;
        if([mode isEqual:@"hidden_duplicate_owner"]) duplicate.visible=NO;[nodes addObject:duplicate];
    }
    if(!child) return nodes;
    PGElementNode *image=CoreNode(@"",label,35);image.type=@"Image";image.rect=(PGElementRect){35,65,40,40};
    image.ownership=[PGNodeOwnership ownershipWithGeneration:@"frame" path:@"0/1/0" ownerPath:@"0/1"];
    if([mode isEqual:@"missing_ownership"]) image.ownership=nil;
    if([mode isEqual:@"different_generation"]) image.ownership=[PGNodeOwnership ownershipWithGeneration:@"other" path:@"0/1/0" ownerPath:@"0/1"];
    if([mode isEqual:@"wrong_owner"]) image.ownership=[PGNodeOwnership ownershipWithGeneration:@"frame" path:@"0/2/0" ownerPath:@"0/2"];
    if([mode isEqual:@"distinct_label"]) image.label=@"Different content";
    if([mode isEqual:@"independent_id"]) image.identifier=@"independent.action";
    if([mode isEqual:@"distinct_value"]) image.value=@"Independent value";
    if([mode isEqual:@"outside_owner"]) image.rect=(PGElementRect){300,65,40,40};
    if([mode isEqual:@"nested_control"]) image.type=@"Button";
    if([mode isEqual:@"controller_changed"]) image.controller=@"Independent.Controller";
    if([mode isEqual:@"scrollable"]) image.scrollable=YES;
    if([mode isEqual:@"blank_label"]) {owner.label=@"";image.label=@"";}
    if([mode isEqual:@"static_caption"] || [mode isEqual:@"interactive_caption"])
    {image.type=@"StaticText";image.clickable=NO;image.interactive=[mode isEqual:@"interactive_caption"];}
    [nodes addObject:image];
    if([mode isEqual:@"duplicate_child"])
    {
        PGElementNode *duplicate=CoreNode(@"",label,35);duplicate.type=@"Image";duplicate.rect=image.rect;duplicate.ownership=image.ownership;[nodes addObject:duplicate];
    }
    return nodes;
}
static NSArray *PGDynamicPreparationScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_DYNAMIC_PREPARATION_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *rows=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(PGPreparationLog *))=^(NSString *name,void (^body)(PGPreparationLog *)) {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        NSMutableDictionary *row=[@{@"name":[@"dynamic_preparation_" stringByAppendingString:name]} mutableCopy];
        @try {Check([fixture[@"cases"] count]==21,@"All 21 original cancellation pairs must be configured");body(log);row[@"passed"]=@YES;}
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=log.rows ?: @[];[rows addObject:row];[log finish];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    for(NSDictionary *c in fixture[@"cases"])
        for(NSString *chain in @[@"scope",@"page_action",@"preparation"])
            scenario([NSString stringWithFormat:@"recorded_%@_%@",c[@"event_sequence"],chain],^(PGPreparationLog *log) {
                PGStepScreen *a=DPDecode(c[@"before_frame"]),*b=DPDecode(c[@"after_frame"]);
                if([chain isEqual:@"scope"])
                {
                    PGPreparationBudget *budget=[[PGPreparationBudget alloc] initWithClock:^NSTimeInterval{return 100;}];
                    [budget observeNodes:a.nodes activity:a.activity source:a.source readable:YES];
                    Check(![budget observeNodes:b.nodes activity:b.activity source:b.source readable:YES],@"Owned redundant image churn must not invalidate the ordinary candidate scope");
                }
                else if([chain isEqual:@"page_action"])
                {
                    PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
                    PGExplorationState *before=[memory observeNodes:a.nodes activity:a.activity],*after=[memory observeNodes:b.nodes activity:b.activity];
                    Check(before && after && [before.pageKey isEqual:after.pageKey],@"Owned images appearing/disappearing must not create a new ordinary page");
                    NSUInteger checked=0;
                    for(PGElementNode *n in a.nodes) if([n.type isEqual:@"Button"])
                        for(PGElementNode *m in b.nodes) if(DPSameNode(n,m))
                        {
                            NSString *left=[before actionKeyForNode:n],*right=[after actionKeyForNode:m];
                            Check(left.length && [left isEqual:right],@"The unchanged original button must retain its attempted action identity");checked++;
                        }
                    Check(checked>0,@"Recorded identity comparison must cover real controls");
                }
                else
                {
                    __block NSTimeInterval now=100;log.clock=^NSTimeInterval{return now;};
                    PGModel *model=[PGModel new];model.skipRestart=YES;
                    [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
                    PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return now;}];
                    NSArray *rect=c[@"original_cancellation"][@"target"];PGElementNode *target=nil;NSUInteger targetCount=0;
                    for(PGElementNode *n in a.nodes)
                        if([n.type isEqual:@"Button"] && n.rect.left==[rect[0] integerValue] && n.rect.top==[rect[1] integerValue] &&
                           n.rect.width==[rect[2] integerValue] && n.rect.height==[rect[3] integerValue]) {target=n;targetCount++;}
                    Check(target!=nil && targetCount==1,@"Use the unique actual originally cancelled Button contract");
                    PGElementRect expectedRect=target.rect;
                    NSString *expectedLabel=[target.label copy],*expectedType=[target.type copy],*expectedID=[target.identifier copy];
                    CGPoint expectedCenter=CGPointMake(expectedRect.left+expectedRect.width/2.0,expectedRect.top+expectedRect.height/2.0);
                    Observe(feedback,a);model.selector.target=target.label;
                    // Seed history to make the original choice deterministic;
                    // substring target filters alone confuse "4" and "21~40".
                    // All actual eligibility/scoring/planning decisions still run.
                    NSString *selectedKey=[model.selector keyForNode:target];
                    Check(selectedKey.length>0,@"The actual original target needs an existing planning identity");
                    NSMutableDictionary *history=[model.selector valueForKey:@"memory"];
                    for(PGElementNode *n in [PGElementNode flattenedNodes:a.nodes])
                    {
                        NSString *key=[model.selector keyForNode:n];if(key.length==0) continue;
                        id entry=[NSClassFromString(@"PGActionMemory") new];[entry setValue:@1 forKey:@"visits"];
                        [entry setValue:([key isEqual:selectedKey]?@1e8:@0) forKey:@"value"];history[key]=entry;
                    }
                    PGOperate *op=Choice(model,a);
                    Check([op.act isEqual:@"CLICK"] && [op.name isEqual:expectedType] && [op.text isEqual:expectedLabel] && [op.actionID isEqual:selectedKey] &&
                          op.rect.left==expectedRect.left && op.rect.top==expectedRect.top && op.rect.width==expectedRect.width && op.rect.height==expectedRect.height,
                          @"Real planner must choose the exact originally cancelled contract, not a substring match");
                    Check([feedback prepareOperate:op screen:a]==PGTargetReadinessWait,@"Keep the initial safety observation");
                    [feedback finishStep];now+=.2;Observe(feedback,b);
                    Check(feedback.pendingOperate==op,@"Unchanged target intent must survive owned image churn");
                    Check([feedback prepareOperate:op screen:b]==PGTargetReadinessReady,@"The second current observation must still pass real target readiness");
                    Check([op.act isEqual:@"CLICK"] && [op.name isEqual:expectedType] && [op.queryText isEqual:expectedLabel] &&
                          [(op.queryIdentifier ?: @"") isEqual:expectedID] && op.exactTarget && [op.actionID isEqual:selectedKey] &&
                          op.rect.left==expectedRect.left && op.rect.top==expectedRect.top && op.rect.width==expectedRect.width && op.rect.height==expectedRect.height,
                          @"Readiness must preserve the original complete contract and action identity before Player");
                    PGDSApplication *app=[PGDSApplication new];app.state=XCUIApplicationStateRunningForeground;
                    PGExecutionReceipt *receipt=DSPlay(feedback,model,op,b,app,log,NO,NO);
                    Check(receipt.injectionAttempted && PGTestTapCount==1,@"The stable target must reach the real final Player once");
                    NSArray *point=PGTestInjectionPoints.lastObject;
                    Check(DSEvents(log,@"target_binding",@"result",@"verified")==1 && PGTestInjectionPoints.count==1 &&
                          fabs([point[0] doubleValue]-expectedCenter.x)<.001 && fabs([point[1] doubleValue]-expectedCenter.y)<.001,
                          @"The simulated XCTest transport must receive the independently saved original target center after final binding");
                    Check(DSEvents(log,@"preparation_budget",@"reason",@"candidate_scope_changed")==0,@"This pair must not consume a preparation failure");
                }
                Check(PGTestTerminateCount==0 && PGTestLaunchCount==0,@"Ownership normalization must not restart an application");
            });
    NSArray *counter=@[@"missing_ownership",@"different_generation",@"wrong_owner",@"distinct_label",@"independent_id",@"distinct_value",@"outside_owner",@"hidden_owner",@"duplicate_owner",@"duplicate_child",@"nested_control",@"container_owner",@"controller_changed",@"enabled_conflict",@"hidden_duplicate_owner",@"scrollable",@"blank_label",@"interactive_caption",@"duplicate_owner_same_object"];
    for(NSString *mode in counter)
        scenario([@"independent_" stringByAppendingString:mode],^(PGPreparationLog *log) {
            PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
            PGStepScreen *a=CoreScreen(@"Generic.Scope",DPControls(@"Open",mode,NO)),*b=CoreScreen(@"Generic.Scope",DPControls(@"Open",mode,YES));
            if([mode isEqual:@"blank_label"]) ((PGElementNode *)a.nodes.firstObject).label=@"";
            PGExplorationState *before=[memory observeNodes:a.nodes activity:a.activity],*after=[memory observeNodes:b.nodes activity:b.activity];
            if([@[@"distinct_label",@"outside_owner",@"blank_label"] containsObject:mode])
            {
                Check(before && after && [before.pageKey isEqual:after.pageKey],@"A uniquely owned drawing may preserve only weak page topology");
                Check([after actionKeyForNode:b.nodes.lastObject] &&
                    ![[after actionKeyForNode:b.nodes.lastObject] isEqual:[after actionKeyForNode:b.nodes.firstObject]],@"Different-label, overflow and anonymous pictures retain independent action identities");
                PGPreparationBudget *budget=[[PGPreparationBudget alloc] initWithClock:^NSTimeInterval{return 100;}];
                [budget observeNodes:a.nodes activity:a.activity source:a.source readable:YES];
                Check([budget observeNodes:b.nodes activity:b.activity source:b.source readable:YES],@"A previously unseen nonredundant drawing still invalidates a queued preparation scope");
            }
            else Check(before && after && ![before.pageKey isEqual:after.pageKey],@"Independent, ambiguous or stale ancestry cannot establish the owner's topology");
            Check(PGTestTapCount==0,@"Identity normalization never grants permission or injects");
        });
    scenario(@"row_caption_churn",^(PGPreparationLog *log) {
        NSMutableArray *a=[DPControls(@"Open",@"static_caption",NO) mutableCopy],*b=[DPControls(@"Open",@"static_caption",YES) mutableCopy];
        PGElementNode *cell=CoreNode(@"row.1",@"",20);cell.type=@"Cell";cell.rect=(PGElementRect){20,50,280,80};
        [a addObject:cell];[b addObject:cell];PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
        PGExplorationState *before=[memory observeNodes:a activity:@"Generic.Row"],*after=[memory observeNodes:b activity:@"Generic.Row"];
        Check([[before actionKeyForNode:a.firstObject] isEqual:[after actionKeyForNode:b.firstObject]],@"An owned noninteractive caption cannot create a new row action");
        PGTargetReadiness *ready=[PGTargetReadiness new];PGOperate *op=[PGOperate clickOnNode:a.firstObject];
        Check([ready prepareOperate:op sourceNodes:a observedNodes:a activity:@"Generic.Row" readable:YES now:1]==PGTargetReadinessWait,@"First observation remains required");
        Check([ready prepareOperate:op sourceNodes:a observedNodes:b activity:@"Generic.Row" readable:YES now:1.2]==PGTargetReadinessReady,@"Only a redundant owned caption changed; row identity must survive");
    });
    for(NSNumber *independent in @[@NO,@YES]) scenario([@"raw_image_gate_" stringByAppendingString:independent.stringValue],^(PGPreparationLog *log) {
        NSArray *controls=DPControls(@"Close",@"owned",YES);
        PGElementNode *owner=controls.firstObject,*child=controls.lastObject;
        owner.rect=(PGElementRect){0,0,361,62};child.rect=(PGElementRect){10,10,32,32};
        PGElementNode *image=CoreNode(@"",@"gallery",0);image.type=@"Image";image.rect=(PGElementRect){0,80,390,670};
        NSMutableArray *nodes=[@[image,owner,child] mutableCopy];
        if(independent.boolValue) {PGElementNode *close=CoreNode(@"",@"Close",10);close.rect=(PGElementRect){10,10,32,32};[nodes addObject:close];}
        PGStepScreen *s=CoreScreen(@"Generic.Gallery",nodes);s.screenSize=CGSizeMake(390,844);s.fingerprint=1;
        PGElementRect original=owner.rect;[[PGExplorationStateMemory new] observeNodes:nodes activity:s.activity];
        PGOverlayDecision *decision=[[PGImageGate new] decisionForScreen:s application:[PGDSApplication new]];
        Check(decision.action==PGOverlayActionOperate && [decision.operate.act isEqual:independent.boolValue?@"CLICK":@"BACK"],@"Raw gallery gate rejects oversized parent and owned Image; independent small Close remains valid");
        Check(owner.rect.width==original.width && child.rect.width==32 && s.nodes.count==nodes.count,@"Identity normalization cannot shrink parents or remove raw exit layers");
    });
    for(NSString *label in @[@"Open",@"打开",@"開く",@"열기",@"افتح",@"खोलें"])
        scenario([@"generic_owned_" stringByAppendingString:label],^(PGPreparationLog *log) {
            PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
            PGStepScreen *a=CoreScreen(@"Generic.Scope",DPControls(label,@"owned",NO)),*b=CoreScreen(@"Generic.Scope",DPControls(label,@"owned",YES));
            PGExplorationState *before=[memory observeNodes:a.nodes activity:a.activity],*after=[memory observeNodes:b.nodes activity:b.activity];
            Check([before.pageKey isEqual:after.pageKey],@"Generic ownership evidence must not depend on application vocabulary or language");
            Check([[after actionKeyForNode:b.nodes.firstObject] isEqual:[after actionKeyForNode:b.nodes.lastObject]],@"The redundant layer shares exploration history while keeping its original node and geometry");
        });
    return rows;
}
