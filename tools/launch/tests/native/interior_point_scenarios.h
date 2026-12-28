// Production Readiness -> binding -> final preflight -> receipt; only the
// XCTest transport and synchronous diagnostics are substituted.
#import "PGObservationTrace.h"
#import <math.h>

@interface PGIPLog : PGEventLog
@property (nonatomic, copy) void (^hook)(NSString *, NSDictionary *);
@end
@implementation PGIPLog
- (void)recordEventType:(NSString *)kind fields:(NSDictionary *)fields
{
    if(self.hook) self.hook(kind,fields);
    [super recordEventType:kind fields:fields];
}
@end

static NSArray *IPNodes(void)
{
    return @[Node(@"Button",@"next",@"Next",(PGElementRect){10,600,360,48}),
             Node(@"Button",@"peer",@"Camera",(PGElementRect){155,570,70,70})];
}
static PGOperate *IPPrepared(NSArray *nodes)
{
    PGOperate *op=[PGOperate clickOnNode:nodes[0]];op.actionID=@"stable-action";
    PGTargetReadiness *ready=[PGTargetReadiness new];
    Require([ready prepareOperate:op sourceNodes:nodes observedNodes:nodes activity:@"Generic.Page" readable:YES now:1]==PGTargetReadinessWait,
        @"A free side cannot skip the first observation");
    Require([ready prepareOperate:op sourceNodes:nodes observedNodes:nodes activity:@"Generic.Page" readable:YES now:1.1]==PGTargetReadinessReady,
        @"Stable partially intersecting ordinary peers may prepare a bounded interior point");
    Require(op.exactTarget && op.preparedTapOffset!=nil,@"Readiness must retain exact identity and normalized point provenance");
    return op;
}
static NSDictionary *IPTrace(PGOperate *op,NSArray *nodes,CGSize size,PGExecutionPolicy *policy,
    void (^hook)(NSString *,NSDictionary *))
{
    XCUIApplication *app=[XCUIApplication new];app.frame=CGRectMake(0,0,size.width,size.height);
    app.state=XCUIApplicationStateRunningForeground;
    NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGIPLog *log=[[PGIPLog alloc] initWithDirectory:dir];log.hook=hook;
    PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGClockOperatePlayer traceOperate:op nodes:nodes inApp:app
        cases:[[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]] log:log timeoutMillis:8000
        resolveElement:YES screen:size policy:policy receipt:&receipt];
    [log finish];
    NSMutableArray *events=[NSMutableArray array];
    NSString *text=[NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:NULL];
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
        if(line.length) [events addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    return @{@"result":@(result),@"attempted":@(receipt.injectionAttempted),@"events":events};
}
static void IPBind(PGElementNode *target)
{
    PGTestElements=@[BindingElement(XCUIElementTypeButton,target.identifier,target.label,
        CGRectMake(target.rect.left,target.rect.top,target.rect.width,target.rect.height))];
}
static NSArray *PGInteriorPointScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    void (^scenario)(NSString *,void (^)(void))=^(NSString *name,void (^body)(void)) {
        @try {PGResetTestTransport();body();[results addObject:@{@"name":name,@"passed":@YES}];}
        @catch(NSException *e) {[results addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason?:e.name}];}
    };
    for(NSUInteger index=0;index<7;index++) scenario([NSString stringWithFormat:@"interior_original_frame_%lu",(unsigned long)index],^{
        NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_INTERIOR_POINT_FIXTURE"];
        NSDictionary *fixture=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL];
        Require([fixture[@"observations"] count]==7,@"All seven recorded full observations are required");
        NSError *error=nil;
        PGStepScreen *screen=[PGObservationTrace screenFromFrame:fixture[@"observations"][index][@"frame"] error:&error];
        Require(screen!=nil && error==nil,@"Decode the original frame without rewriting its geometry");
        PGElementNode *target=nil;for(PGElementNode *node in screen.nodes) if([node.label isEqual:@"Continue"]) target=node;
        Require(target!=nil,@"Locate the historical chosen target for this test only");
        PGTargetReadiness *ready=[PGTargetReadiness new];PGOperate *op=[PGOperate clickOnNode:target];
        [ready prepareOperate:op sourceNodes:screen.nodes observedNodes:screen.nodes activity:screen.activity readable:YES now:1];
        Require([ready prepareOperate:op sourceNodes:screen.nodes observedNodes:screen.nodes activity:screen.activity readable:YES now:1.1]==PGTargetReadinessReady,
            @"The original center conflict must not discard the whole partially accessible button");
        Require([op.preparedTapOffset isEqual:@[@.75,@.5]],@"The left-quarter point is blocked; select the finite right-quarter point");
        PGTestSnapshotNodes=screen.nodes;IPBind(target);
        NSDictionary *trace=IPTrace(op,screen.nodes,screen.screenSize,[[PGExecutionPolicy alloc] initWithAllowsRestart:YES],nil);
        Require([trace[@"result"] integerValue]==PGOperateResultSuccess && PGTestTapCount==1 && [trace[@"attempted"] boolValue],
            @"A current unique binding and unchanged current context earn exactly one transport call");
        NSArray *point=PGTestInjectionPoints.lastObject;
        Require(fabs([point[0] doubleValue]-294.75)<.001 && fabs([point[1] doubleValue]-761)<.001,
            @"Fractional relative coordinates must survive through the actual production Player");
    });
    for(NSString *mode in @[@"full_cover",@"nested_control",@"panel",@"disabled_peer",@"purchase_peer",@"destructive_peer",
        @"anonymous_target",@"hidden_duplicate",@"disabled_duplicate",@"all_points_blocked",@"source_geometry",@"source_hit_test"])
        scenario([@"interior_refusal_" stringByAppendingString:mode],^{
            NSMutableArray *nodes=[IPNodes() mutableCopy];PGElementNode *target=nodes[0],*peer=nodes[1];
            if([mode isEqual:@"full_cover"]) peer.rect=target.rect;
            if([mode isEqual:@"nested_control"]) peer.rect=(PGElementRect){170,610,20,25};
            if([mode isEqual:@"panel"]) peer.type=@"Image";
            if([mode isEqual:@"disabled_peer"]) peer.enabled=@NO;
            if([mode isEqual:@"purchase_peer"]) peer.label=@"Subscribe $9.99";
            if([mode isEqual:@"destructive_peer"]) peer.label=@"Delete account";
            if([mode isEqual:@"anonymous_target"]) {target.identifier=@"";target.label=@"";}
            if([mode hasSuffix:@"duplicate"])
            {
                PGElementNode *copy=Node(@"Button",target.identifier,target.label,target.rect);
                if([mode isEqual:@"hidden_duplicate"]) copy.visible=NO;else copy.enabled=@NO;
                [nodes addObject:copy];
            }
            if([mode isEqual:@"all_points_blocked"])
            {
                [nodes addObject:Node(@"Button",@"left",@"Other left",(PGElementRect){0,580,160,70})];
                [nodes addObject:Node(@"Button",@"right",@"Other right",(PGElementRect){220,580,160,70})];
            }
            if([mode isEqual:@"source_geometry"]) target.geometry=(id)@{};
            if([mode isEqual:@"source_hit_test"]) target.hitTest=(id)@{};
            Require([PGTargetReadiness interiorOffsetForTarget:target frame:CGRectMake(10,600,360,48) nodes:nodes]==nil,
                @"Geometry fallback must retain exclusion, layering, uniqueness and point-evidence boundaries");
        });
    for(NSString *mode in @[@"stable",@"fresh_target_removed",@"fresh_target_disabled",@"fresh_peer_moved",@"new_paywall",
        @"outside",@"unreadable",@"window_changed",@"binding_missing",@"binding_ambiguous",@"binding_move",
        @"transport_failure",@"invalid_offset",@"unprepared",@"wrong_act",@"foreground_lost",@"budget_expired"])
        scenario([@"interior_execution_" stringByAppendingString:mode],^{
            NSArray *nodes=IPNodes();PGElementNode *target=nodes[0];PGOperate *op=IPPrepared(nodes);
            IPBind(target);PGTestSnapshotNodes=nodes;
            if([mode isEqual:@"fresh_target_removed"]) PGTestSnapshotNodes=@[nodes[1]];
            if([mode isEqual:@"fresh_target_disabled"])
            {
                NSArray *fresh=IPNodes();((PGElementNode *)fresh[0]).enabled=@NO;PGTestSnapshotNodes=fresh;
            }
            if([mode isEqual:@"fresh_peer_moved"])
            {
                NSArray *fresh=IPNodes();((PGElementNode *)fresh[1]).rect=(PGElementRect){65,570,70,70};PGTestSnapshotNodes=fresh;
            }
            if([mode isEqual:@"new_paywall"]) PGTestSnapshotNodes=[nodes arrayByAddingObject:Node(@"Button",@"pay",@"Subscribe $9.99",(PGElementRect){20,400,320,80})];
            if([mode isEqual:@"outside"]) PGTestSnapshotOutside=YES;
            if([mode isEqual:@"unreadable"]) PGTestSnapshotFailure=@"Snapshot unavailable";
            if([mode isEqual:@"binding_missing"]) PGTestElements=@[];
            if([mode isEqual:@"binding_ambiguous"]) PGTestElements=@[PGTestElements[0],BindingElement(XCUIElementTypeButton,target.identifier,target.label,CGRectMake(10,600,360,48))];
            if([mode isEqual:@"binding_move"]) ((XCUIElement *)PGTestElements[0]).frame=CGRectMake(10,620,360,48);
            if([mode isEqual:@"transport_failure"]) PGTestInjectionFailures=1;
            if([mode isEqual:@"invalid_offset"]) op.preparedTapOffset=@[@(NAN),@.5];
            if([mode isEqual:@"unprepared"]) op.exactTarget=NO;
            if([mode isEqual:@"wrong_act"]) op.act=@"DOUBLE_TAP";
            NSDictionary *trace=IPTrace(op,nodes,[mode isEqual:@"window_changed"]?CGSizeMake(200,400):CGSizeMake(390,844),
                [[PGExecutionPolicy alloc] initWithAllowsRestart:YES],^(NSString *kind,NSDictionary *fields) {
                    if([mode isEqual:@"budget_expired"] && [kind isEqual:@"interior_point"] && [fields[@"phase"] isEqual:@"revalidate"])
                        PGTestUptime+=9;
                    if([mode isEqual:@"foreground_lost"] && [kind isEqual:@"interior_point"] && [fields[@"phase"] isEqual:@"revalidate"])
                        PGTestBackgroundOnStateRead=PGTestStateReadCount+1;
                });
            BOOL entered=[mode isEqual:@"stable"] || [mode isEqual:@"transport_failure"];
            Require(PGTestTapCount==(entered?1:0) && [trace[@"attempted"] boolValue]==entered,
                @"Changes and invalid evidence must stop before input; transport failure must never resample a second point");
            Require([op.actionID isEqual:@"stable-action"] && op.rect.left==10 && op.rect.top==600 && op.rect.width==360,
                @"Point selection must preserve semantic bounds and action identity");
        });
    for(NSString *site in @[@"target_binding",@"coordinate_setup",@"inject_gesture",@"revalidate"])
        for(NSString *fault in @[@"new_cover",@"changed_intent",@"policy_changed"])
        scenario([NSString stringWithFormat:@"interior_callback_%@_%@",site,fault],^{
            NSArray *nodes=IPNodes();PGOperate *op=IPPrepared(nodes);IPBind(nodes[0]);PGTestSnapshotNodes=nodes;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            NSDictionary *trace=IPTrace(op,nodes,CGSizeMake(390,844),policy,^(NSString *kind,NSDictionary *fields) {
                BOOL match=[site isEqual:kind] || ([kind isEqual:@"action_phase"] && [fields[@"phase"] isEqual:site]) ||
                    ([kind isEqual:@"interior_point"] && [fields[@"phase"] isEqual:site]);
                if(!match) return;
                if([fault isEqual:@"new_cover"])
                    PGTestSnapshotNodes=[nodes arrayByAddingObject:Node(@"Button",@"new",@"Other",(PGElementRect){60,590,100,50})];
                if([fault isEqual:@"changed_intent"]) op.preparedTapOffset=@[@.75,@.75];
                if([fault isEqual:@"policy_changed"]) [policy holdForScene:@"ad"];
            });
            Require(PGTestTapCount==0 && ![trace[@"attempted"] boolValue],@"Callbacks cannot grant late point permission or bypass final ownership/policy");
        });
    for(NSString *scene in @[@"ad",@"paywall",@"alert",@"outside",@"image",@"form",@"unreadable"])
        scenario([@"interior_protected_" stringByAppendingString:scene],^{
            NSArray *nodes=IPNodes();PGOperate *op=IPPrepared(nodes);IPBind(nodes[0]);PGTestSnapshotNodes=nodes;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];[policy holdForScene:scene];
            NSDictionary *trace=IPTrace(op,nodes,CGSizeMake(390,844),policy,nil);
            Require(PGTestTapCount==0 && ![trace[@"attempted"] boolValue],@"An interior hint never grants protected-scene permission");
        });
    for(NSString *mode in @[@"small_binding_jitter",@"accepted_iou_width_change"])
        scenario([@"interior_fresh_frame_" stringByAppendingString:mode],^{
            BOOL jitter=[mode isEqual:@"small_binding_jitter"];
            NSArray *nodes=jitter ? IPNodes() : @[
                Node(@"Button",@"next",@"Next",(PGElementRect){10,600,360,48}),
                Node(@"Button",@"peer",@"Peer",(PGElementRect){175,570,90,70}),
                Node(@"Button",@"left",@"Left",(PGElementRect){0,570,150,70})];
            PGOperate *op=IPPrepared(nodes);IPBind(nodes[0]);PGTestSnapshotNodes=nodes;
            ((XCUIElement *)PGTestElements[0]).frame=jitter ? CGRectMake(12,600,360,48) : CGRectMake(10,600,500,48);
            NSDictionary *trace=IPTrace(op,nodes,CGSizeMake(600,844),[[PGExecutionPolicy alloc] initWithAllowsRestart:YES],nil);
            Require(PGTestTapCount==(jitter?1:0) && [trace[@"attempted"] boolValue]==jitter,
                @"Passing full-frame IoU is insufficient: binding and whole-tree target must agree on the actual interior point");
            if(jitter) Require(fabs([PGTestInjectionPoints.lastObject[0] doubleValue]-102)<.001,
                @"Accepted subpixel/rounding jitter still maps through the latest binding instead of replaying the old point");
        });
    scenario(@"interior_command_json_cannot_supply_permission",^{
        PGOperate *op=[PGOperate operateFromDictionary:@{@"act":@"CLICK",@"preparedTapOffset":@[@.25,@.5],@"exactTarget":@YES}];
        Require(!op.exactTarget && op.preparedTapOffset==nil,@"Remote command decoding must discard internal point provenance");
    });
    scenario(@"interior_trace_preserves_optional_offset",^{
        PGOperate *op=IPPrepared(IPNodes());NSDictionary *fields=[PGObservationTrace fieldsForOperate:op];
        Require([fields[@"preparedTapOffset"] isEqual:op.preparedTapOffset],@"Execution facts must retain normalized point precision");
        op.preparedTapOffset=nil;
        Require([fields[@"preparedTapOffset"] count]==2 && [PGObservationTrace fieldsForOperate:op][@"preparedTapOffset"]==nil,
            @"Frozen old fields and absent hints must preserve historical trace compatibility");
    });
    return results;
}
