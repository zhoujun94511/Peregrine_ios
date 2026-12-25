#import "source_integrity_scenarios.h"
#import "PGElementTree.h"
#import "PGStepScreen.h"
#import "PGExecutionPolicy.h"
#import "PGOverlayGate.h"
#import "PGOutsideGate.h"
#import "PGOperatePlayer.h"
#import "PGAppRestart.h"
#import "PGOperateChoice.h"
#import <objc/message.h>

// Only acquisition/scale boundaries. The synchronous transport adapter below
// is the linked production PGOperateChoice, including its actual timeout.
@interface IScriptedClient : NSObject
@property id result;
@property NSError *error;
@property BOOL neverCompletes;
@property (copy) void (^lateCompletion)(NSArray *,NSError *);
@end
@implementation IScriptedClient
- (void)fetchTreeOnPort:(NSInteger)port completion:(void (^)(NSArray *,NSError *))completion
{ if(self.neverCompletes) self.lateCompletion=completion; else completion(self.result,self.error); }
@end

static void ICheck(BOOL condition,NSString *message)
{ if(!condition) @throw [NSException exceptionWithName:@"SourceIntegrityScenario" reason:message userInfo:nil]; }
static NSDictionary *IItem(NSString *label)
{
    return @{@"elem_info":@{@"type":@"Button",@"identifier":@"details",@"label":label,@"visible":@YES,
        @"enabled":@YES,@"clickable":@YES,@"interactive":@YES,
        @"rect":@{@"left":@40,@"top":@100,@"width":@100,@"height":@44}},@"children":@[]};
}
static PGStepScreen *IScreen(NSArray *tree)
{
    id integrity=nil;
    SEL selector=NSSelectorFromString(@"nodesFromResult:integrity:");
    // Same fixture builds on frozen production. The old parser really drops
    // the subtree and the actual Player runs with its then-current policy.
    NSArray *nodes=[PGElementNode respondsToSelector:selector] ?
        ((id(*)(id,SEL,id,id*))objc_msgSend)(PGElementNode.class,selector,tree,&integrity) : [PGElementNode nodesFromResult:tree];
    PGStepScreen *s=[PGStepScreen new];s.nodes=nodes;s.source=@"stub";s.screenSize=CGSizeMake(390,844);
    s.usePoints=YES;s.observationID=NSUUID.UUID.UUIDString;s.fingerprint=[PGElementNode fingerprintOfNodes:nodes];
    if([s respondsToSelector:NSSelectorFromString(@"setTreeIntegrity:")]) [s setValue:integrity forKey:@"treeIntegrity"];
    return s;
}
static BOOL IAdmit(PGStepScreen *s,PGExecutionPolicy *p)
{
    Class admission=NSClassFromString(@"PGObservationAdmission");
    return admission ? ((BOOL(*)(id,SEL,id,id))objc_msgSend)(admission,NSSelectorFromString(@"admitScreen:policy:"),s,p) : YES;
}
static NSArray *IBadTree(void)
{
    NSMutableDictionary *parent=[IItem(@"container") mutableCopy],*info=[parent[@"elem_info"] mutableCopy];
    info[@"visibility"]=@{};parent[@"elem_info"]=info;
    parent[@"children"]=@[IItem(@"Subscribe premium $9.99 per month")];
    return @[parent,IItem(@"Open details")];
}
static PGOperateResult IPlay(PGOperate *op,PGStepScreen *s,PGExecutionPolicy *p,BOOL resolve)
{
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;app.frame=CGRectMake(0,0,390,844);
    PGTestSnapshotNodes=s.nodes;
    return [PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app
        cases:[[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]] log:nil timeoutMillis:8000
        resolveElement:resolve screen:CGSizeMake(390,844) policy:p];
}
NSArray<NSDictionary *> *PGSourceIntegrityScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    void(^scenario)(NSString*,void(^)(void))=^(NSString *name,void(^body)(void)){
        NSMutableDictionary *row=[@{@"name":[@"source_integrity_" stringByAppendingString:name],@"passed":@NO} mutableCopy];
        @try { PGResetTestTransport();body();row[@"passed"]=@YES; }
        @catch(NSException *e) { row[@"reason"]=e.reason?:e.name; }
        [results addObject:row];
    };
    scenario(@"partial_paywall_tree_cannot_enter_ordinary_pipeline",^{
        NSArray *raw=IBadTree();NSMutableDictionary *validParent=[raw[0] mutableCopy],*info=[validParent[@"elem_info"] mutableCopy];
        [info removeObjectForKey:@"visibility"];validParent[@"elem_info"]=info;
        PGStepScreen *control=IScreen(@[validParent,raw[1]]);
        PGOverlayDecision *protected=[[PGOverlayGate new] decisionForScreen:control application:[XCUIApplication new]];
        ICheck(protected.action!=PGOverlayActionNone,@"complete paywall control must be protected by actual production gate");
        PGStepScreen *bad=IScreen(raw);PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
        ICheck(bad.nodes.count==1,@"same bad parent is discarded, normal sibling remains as diagnostic data");
        ICheck(!IAdmit(bad,policy),@"partial semantic tree must stop before gate/model, not merely filter parent actions");
    });
    for(NSString *act in @[@"CLICK",@"CLICK_ID",@"CLICK_TEXT",@"TYPE",@"LONG_PRESS",@"SWIPE_UP",@"PATH",@"SCHEMA",@"RESTART"])
        scenario([@"real_player_blocks_" stringByAppendingString:act],^{
            PGStepScreen *bad=IScreen(IBadTree());PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            IAdmit(bad,p);[p beginStep];
            PGOperate *op=[PGOperate clickOnNode:bad.nodes.firstObject];op.act=[act isEqual:@"PATH"] ? @"SWIPE" : act;
            if([act isEqual:@"CLICK_ID"]) op.queryIdentifier=@"details";
            if([act isEqual:@"CLICK_TEXT"]) op.queryText=@"Open";
            if([act isEqual:@"SCHEMA"]) op.text=@"https://example.invalid/";
            if([act isEqual:@"PATH"]) op.path=@[@{@"x":@30,@"y":@60},@{@"x":@60,@"y":@90}];
            PGOperateResult result=IPlay(op,bad,p,YES);
            ICheck(result==PGOperateResultSkipped && PGTestTapCount==0 && PGTestTextCount==0 && PGTestQueryCount==0 &&
                PGTestElementSnapshotCount==0,@"actual command/case Player must reject corrupt capture before query or injection");
        });
    scenario(@"sealed_protected_permission_cannot_override_bad_frame",^{
        PGStepScreen *bad=IScreen(IBadTree());PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];IAdmit(bad,p);
        PGOperate *close=[PGOperate clickOnNode:bad.nodes.firstObject];
        PGOverlayDecision *permit=[PGOverlayDecision new];permit.action=PGOverlayActionOperate;permit.operate=close;
        [p observeDecision:permit scene:@"ad"];[p authorizeCoverDismissal:close];
        ICheck(IPlay(close,bad,p,NO)==PGOperateResultSkipped && PGTestTapCount==0,@"sealed coordinate permission cannot repair invalid source evidence");
    });
    scenario(@"missing_evidence_does_not_release_known_invalid",^{
        PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];PGStepScreen *bad=IScreen(IBadTree());IAdmit(bad,p);
        PGStepScreen *unknown=[PGStepScreen new];unknown.nodes=bad.nodes;
        [p beginStep];ICheck(!IAdmit(unknown,p),@"legacy absence cannot erase known corruption");
    });
    scenario(@"new_valid_capture_releases_hold_but_still_requires_gates",^{
        PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];IAdmit(IScreen(IBadTree()),p);
        PGStepScreen *valid=IScreen(@[IItem(@"Open details")]);
        ICheck(IAdmit(valid,p),@"a new complete parsed tree restores admission");
        PGOverlayDecision *ordinary=[PGOverlayDecision new];[p observeDecision:ordinary scene:@"ordinary"];
        ICheck(IPlay([PGOperate clickOnNode:valid.nodes.firstObject],valid,p,NO)==PGOperateResultSuccess && PGTestTapCount==1,
            @"ordinary legacy/unknown candidate retains a bounded real Player attempt after fresh valid read");
    });
    scenario(@"wait_only_during_quarantine",^{
        PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];PGStepScreen *s=IScreen(IBadTree());IAdmit(s,p);
        PGOperate *wait=[PGOperate new];wait.act=@"WAIT";
        ICheck([p denialForOperate:wait nodes:s.nodes foreground:YES resolveElement:NO]==nil,@"bounded waiting requires no touch");
    });
    scenario(@"direct_automatic_restart_cannot_bypass_bad_frame",^{
        PGExecutionPolicy *p=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];IAdmit(IScreen(IBadTree()),p);
        ICheck([PGAppRestart restartApplication:[XCUIApplication new] source:@"slow_step" policy:p log:nil]==nil,
            @"next-step automatic lifecycle must not bypass the persistent capture hold");
    });
    scenario(@"decoded_integrity_freezes_mutable_input",^{
        Class integrity=NSClassFromString(@"PGTreeIntegrity");
        if(integrity==nil) return; // This model did not exist before the slice.
        NSMutableString *status=[@"invalid" mutableCopy];
        id value=((id(*)(id,SEL,id))objc_msgSend)(integrity,NSSelectorFromString(@"integrityFromFields:"),
            @{@"version":@1,@"scope":@"parsed_tree",@"status":status,@"rejected_subtrees":@1,@"reasons":@{@"visibility":@1}});
        ICheck(value!=nil,@"valid-shaped invalid report must decode");
        [status setString:@"valid"];
        ICheck(![[value valueForKey:@"isValid"] boolValue] &&
            [[value valueForKey:@"fields"][@"status"] isEqual:@"invalid"],
            @"external mutable status must not turn a decoded rejected tree into an executable capture");
    });
    for(NSString *mode in @[@"nil",@"error",@"nonarray",@"timeout",@"empty",@"valid"])
        scenario([@"transport_" stringByAppendingString:mode],^{
            IScriptedClient *client=[IScriptedClient new];
            if([mode isEqual:@"error"]) {client.result=@[IItem(@"Open")];client.error=[NSError errorWithDomain:@"fixture" code:1 userInfo:nil];}
            if([mode isEqual:@"nonarray"]) client.result=@{};
            if([mode isEqual:@"timeout"]) client.neverCompletes=YES;
            if([mode isEqual:@"empty"]) client.result=@[];
            if([mode isEqual:@"valid"]) client.result=@[IItem(@"Open")];
            NSArray *tree=[PGOperateChoice treeFromClient:(PGStubClient *)client port:0];
            BOOL received=[mode isEqual:@"empty"] || [mode isEqual:@"valid"];
            ICheck(received ? [tree isEqual:client.result] : tree==nil,
                @"failed/unreceived transport must remain nil, while genuinely received legacy/empty arrays remain intact");
            if(client.lateCompletion) client.lateCompletion(@[IItem(@"Late")],nil);
        });
    return results;
}
