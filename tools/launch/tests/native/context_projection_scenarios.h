#import "PGOperateChoice.h"

@interface PGStepScreen (PGProjectionScenario)
@property (nonatomic, readonly) NSArray<PGElementNode *> *explorationNodes;
- (BOOL)adoptOperableSnapshot:(NSArray *)nodes pageName:(NSString *)pageName fingerprint:(uint64_t)fingerprint;
@end
@interface PCModel : PGModel
@property (nonatomic, copy) NSArray *observed, *chosen;
@end
@implementation PCModel
- (void)observePlanningNodes:(NSArray *)nodes activity:(NSString *)activity
{self.observed=nodes;[super observePlanningNodes:nodes activity:activity];}
- (PGOperate *)operateForNodes:(NSArray *)nodes activity:(NSString *)activity
{self.chosen=nodes;return [super operateForNodes:nodes activity:activity];}
@end
@interface PCQueue : NSObject
@property(nonatomic) NSUInteger actionSource;
@end
@implementation PCQueue
@end

static PGStepScreen *PCScreen(NSArray *nodes)
{
    PGStepScreen *s=[PGStepScreen new];s.observationID=NSUUID.UUID.UUIDString;s.captureStartedAt=100;
    s.screenSize=CGSizeMake(393,852);s.pixelSize=CGSizeMake(1179,2556);s.fingerprint=1;
    Require([s adoptOperableSnapshot:nodes pageName:@"Generic.Page" fingerprint:1],@"Producer must adopt an interactive snapshot");
    return s;
}
static PGOperate *PCChoose(PGStepScreen *screens,PGModel *model,PGExplorationFeedback *feedback)
{
    PGOperate *remote=nil,*scheduled=nil,*sceneOperate=nil,*recovery=nil;
    PGPreference *preference=[PGPreference new];PGSession *session=[PGSession new];
    PGActionCycle *cycle=[PGActionCycle new];PCQueue *sceneQueue=nil;
    NSString *treeText=@"{\"source\":\"xcui-snapshot-tree\"}";
    #include "runner-choice.inc"
    return operate;
}
static PGOperate *PCReady(PGElementNode *target,PGStepScreen *s)
{
    PGOperate *op=[PGOperate clickOnNode:target];PGTargetReadiness *r=[PGTargetReadiness new];
    PGTargetReadinessStatus first=[r prepareOperate:op sourceNodes:s.nodes observedNodes:s.nodes activity:s.activity readable:YES now:1];
    PGTargetReadinessStatus second=first==PGTargetReadinessReady?first:
        [r prepareOperate:op sourceNodes:s.nodes observedNodes:s.nodes activity:s.activity readable:YES now:1.1];
    Require(second==PGTargetReadinessReady && op.preparedTapOffset!=nil,@"Real full producer tree must prepare a stable internal point");
    return op;
}
static NSDictionary *PCPlay(PGStepScreen *s,PGElementNode *target,NSArray *fresh)
{
    PGOperate *op=PCReady(target,s);PGTestSnapshotNodes=fresh;
    PGTestElements=@[BindingElement(XCUIElementTypeButton,target.identifier,target.label,
        CGRectMake(target.rect.left,target.rect.top,target.rect.width,target.rect.height))];
    return IPTrace(op,s.nodes,s.screenSize,[[PGExecutionPolicy alloc] initWithAllowsRestart:NO],nil);
}
#include "context_projection_recovery_scenarios.h"
static NSArray *PGContextProjectionScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
    void (^scenario)(NSString *,void(^)(void))=^(NSString *name,void(^body)(void)) {
        PGResetTestTransport();PGHostStepSnapshotNodes=nil;
        NSMutableDictionary *r=[@{@"name":name} mutableCopy];
        @try {body();r[@"passed"]=@YES;} @catch(NSException *e) {r[@"passed"]=@NO;r[@"reason"]=e.reason ?: e.name;}[rows addObject:r];
    };
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_CONTEXT_FIXTURE"];
    NSDictionary *fixture=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL];
    NSArray *pairs=fixture[@"pairs"];
    for(NSUInteger index=0;index<pairs.count;index++)
    {
        NSDictionary *pair=pairs[index];
        scenario([NSString stringWithFormat:@"recorded_producer_binding_once_%lu",(unsigned long)index],^{
            NSError *error=nil;PGStepSnapshot *snapshot=[PGObservationTrace snapshotFromFields:pair[@"snapshot"] error:&error];
            Require(snapshot && !error && !snapshot.failure && !snapshot.outside,@"Complete original snapshot must decode without reconstruction");
            PGStepScreen *s=PCScreen(snapshot.nodes);
            Require(s.nodes.count==20 && s.explorationNodes.count==14,@"Producer must retain 20 evidence nodes and the original 14 candidates separately");
            PGElementNode *target=nil;NSString *label=pair[@"execution_input"][@"operate"][@"queryText"];
            for(PGElementNode *n in s.nodes) if([n.label isEqual:label]) {Require(target==nil,@"Target identity must be unique");target=n;}
            Require(target!=nil,@"Real recorded target remains present");
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGOverlayDecision *d=[[PGOverlayGate new] decisionForScreen:s application:app];
            Require(d.action==PGOverlayActionNone,@"Original ordinary full snapshot must still pass protection classification");
            NSDictionary *result=PCPlay(s,target,snapshot.nodes);
            Require([result[@"result"] integerValue]==PGOperateResultSuccess && [result[@"attempted"] boolValue] && PGTestTapCount==1,
                @"Unchanged full producer/read-back must inject exactly once, not cancel on the operable projection");
        });
    }
    scenario(@"runner_choice_and_feedback_share_candidate_projection",^{
        NSArray *full=[IPNodes() arrayByAddingObject:Node(@"Button",@"thin",@"Small action",(PGElementRect){10,100,40,18})];
        PGStepScreen *s=PCScreen(full);PCModel *m=[PCModel new];
        PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:m log:nil clock:^NSTimeInterval{return 100;}];
        [f beginStep];[f observeScreen:s];PCChoose(s,m,f);
        Require(s.nodes.count==3 && s.explorationNodes.count==2 && m.observed.count==2 && m.chosen.count==2,
            @"Actual Runner dispatch and receipt-based planning must use the same original candidate projection");
    });
    scenario(@"replacing_nodes_invalidates_projection",^{
        PGStepScreen *s=PCScreen(IPNodes());NSArray *replacement=@[Node(@"Button",@"new",@"New",(PGElementRect){10,100,50,50})];
        s.nodes=replacement;Require(s.explorationNodes==s.nodes && s.explorationNodes.count==1,@"A new source cannot retain candidates from an old snapshot");
        s.nodes=@[];Require(s.explorationNodes.count==0,@"Empty/outside source must not expose an old candidate");
    });
    scenario(@"snapshot_cache_retains_full_evidence",^{
        NSArray *full=[IPNodes() arrayByAddingObject:Node(@"StaticText",@"caption",@"Small",(PGElementRect){10,100,80,18})];
        PGStepScreen *s=PCScreen(full);
        Require([[s valueForKey:@"cachedNodes"] count]==3 && s.nodes.count==3 && s.explorationNodes.count==2,
            @"The semantic cache must retain the full snapshot, not overwrite it with candidate projection");
    });
    scenario(@"legacy_source_falls_back_to_its_nodes",^{
        PGStepScreen *s=[PGStepScreen new];s.nodes=IPNodes();Require(s.explorationNodes==s.nodes,@"Unprojected stub/pixel/legacy sources retain their existing nodes");
    });
    for(NSString *mode in @[@"new_small_text",@"new_small_button",@"removed_small_text",@"small_text_changed",@"new_paywall",@"new_cover"])
        scenario([@"full_context_rejects_" stringByAppendingString:mode],^{
            PGElementNode *small=Node(@"StaticText",@"caption",@"Original caption",(PGElementRect){20,100,180,18});
            NSArray *nodes=[IPNodes() arrayByAddingObject:small];PGStepScreen *s=PCScreen(nodes);
            NSArray *fresh=nodes;
            if([mode isEqual:@"removed_small_text"]) fresh=IPNodes();
            if([mode isEqual:@"small_text_changed"]) fresh=[IPNodes() arrayByAddingObject:Node(@"StaticText",@"caption",@"Changed caption",small.rect)];
            if([mode isEqual:@"new_small_text"]) fresh=[nodes arrayByAddingObject:Node(@"StaticText",@"added",@"New",(PGElementRect){20,140,100,18})];
            if([mode isEqual:@"new_small_button"]) fresh=[nodes arrayByAddingObject:Node(@"Button",@"added",@"New",(PGElementRect){20,140,100,18})];
            if([mode isEqual:@"new_paywall"]) fresh=[nodes arrayByAddingObject:Node(@"StaticText",@"pay",@"Subscribe $9.99 per month",(PGElementRect){20,140,300,18})];
            if([mode isEqual:@"new_cover"]) fresh=[nodes arrayByAddingObject:Node(@"Other",@"cover",@"Panel",(PGElementRect){10,560,360,200})];
            NSDictionary *result=PCPlay(s,s.nodes[0],fresh);
            Require(![result[@"attempted"] boolValue] && PGTestTapCount==0,@"Fresh context differences, including sub-20pt evidence, must still cancel before injection");
        });
    scenario(@"small_paywall_evidence_reaches_gate",^{
        NSArray *nodes=[IPNodes() arrayByAddingObjectsFromArray:@[
            Node(@"StaticText",@"premium",@"Premium subscription",(PGElementRect){20,130,300,18}),
            Node(@"StaticText",@"price",@"$9.99 per month",(PGElementRect){20,160,300,18})]];
        PGStepScreen *s=PCScreen(nodes);XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
        PGOverlayDecision *d=[[PGOverlayGate new] decisionForScreen:s application:app];
        Require(s.nodes.count==4 && s.explorationNodes.count==2 && [d.outcomeScene isEqual:@"paywall"],
            @"Candidate geometry filtering cannot hide small purchase semantics from protected scene classification");
    });
    [rows addObjectsFromArray:PGContextProjectionRecoveryScenarios()];
    return rows;
}
