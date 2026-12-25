#pragma once
#import "PGExecutionPolicy.h"

// Included after preparation_feedback_scenarios.m's Node/Screen/Check helpers.
// This suite supplies parsed observations and per-step semantic snapshots at
// PGStepScreen's boundary. It does NOT run captureInApplication:, screenshot
// decoding, PGSnapshotTree conversion, Stub HTTP, or a real XCTest transport.
// Gate classification, form recovery, Stub node parsing and permits are real.
// test_source_capture.py and test_snapshot_pipeline.py cover the two earlier
// production boundaries separately; these fixtures do not replace their proof.
@interface PGCrossSourceScreen : PGStepScreen
@property (nonatomic, strong) PGStepSnapshot *semanticSnapshot;
@property (nonatomic, assign) NSInteger semanticReads;
@end
@implementation PGCrossSourceScreen
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    self.semanticReads += 1;
    return self.semanticSnapshot;
}
@end

static PGElementNode *CSNode(NSString *type, NSString *label, PGElementRect rect)
{
    PGElementNode *n=Node(label,rect.left);n.type=type;n.rect=rect;return n;
}
static NSArray *CSScene(NSString *scene, NSString *button, NSString *field)
{
    if([scene isEqual:@"ad"])
        return @[CSNode(button,@"Install",(PGElementRect){40,650,300,50}),
                 CSNode(button,@"Skip ad",(PGElementRect){300,60,70,40})];
    if([scene isEqual:@"paywall"])
        return @[CSNode(button,@"Subscribe $9.99",(PGElementRect){40,650,300,50}),
                 CSNode(button,@"Back",(PGElementRect){10,60,40,40})];
    if([scene isEqual:@"form"])
    {
        PGElementNode *entry=CSNode(field,@"",(PGElementRect){40,150,250,40});entry.identifier=@"answer";
        return @[entry,CSNode(button,@"Submit",(PGElementRect){40,650,300,44})];
    }
    return @[CSNode(button,@"Alpha",(PGElementRect){20,200,80,44}),
             CSNode(button,@"Beta",(PGElementRect){220,200,80,44})];
}
static PGCrossSourceScreen *CSFrame(NSArray *nodes, NSArray *semantics, BOOL points, uint64_t fingerprint)
{
    PGStepScreen *template=Screen(YES);
    PGCrossSourceScreen *s=[PGCrossSourceScreen new];s.source=points?@"snapshot":@"screenshot";
    s.usePoints=points;s.hierarchyInspected=YES;s.activity=template.activity;
    s.screenSize=template.screenSize;s.pixelSize=CGSizeMake(1170,2532);s.fingerprint=fingerprint;
    s.nodes=nodes;[PGElementNode assignPaths:nodes parentPath:@""];
    s.semanticSnapshot=[PGStepSnapshot new];s.semanticSnapshot.nodes=semantics;
    [PGElementNode assignPaths:semantics parentPath:@""];return s;
}
static PGCrossSourceScreen *CSPixels(NSArray *semantics, uint64_t fingerprint)
{
    return CSFrame(@[CSNode(@"Image",@"",(PGElementRect){60,600,240,132})],semantics,NO,fingerprint);
}
static NSArray *CSStubNodes(NSArray<PGElementNode *> *nodes)
{
    NSMutableArray *raw=[NSMutableArray new];
    for(PGElementNode *n in nodes)
        [raw addObject:@{@"elem_info":@{@"type":n.type,@"label":n.label,@"identifier":n.identifier,
            @"value":n.value,@"visible":@(n.visible),@"enabled":n.enabled ?: @YES,
            @"interactive":@(n.interactive),@"clickable":@(n.clickable),
            @"rect":@{@"left":@(n.rect.left),@"top":@(n.rect.top),@"width":@(n.rect.width),@"height":@(n.rect.height)}},
            @"children":@[]}];
    NSArray *parsed=[PGElementNode nodesFromResult:raw];
    Check(parsed.count==nodes.count,@"Stub-shaped input must pass the production parser");return parsed;
}
static PGOverlayDecision *CSDecide(PGOverlayGate *gate, PGCrossSourceScreen *s)
{
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    [gate beginStep];PGOverlayDecision *d=[gate decisionForScreen:s application:app];
    [gate.eventLog recordEventType:@"cross_source_decision" fields:@{
        @"source":s.source,@"fingerprint":@(s.fingerprint),@"semantic_reads":@(s.semanticReads),
        @"decision":@(d.action),@"scene":d.outcomeScene ?: @"unknown",
        @"act":d.operate.act ?: @"",@"text":d.operate.text ?: @"",
        @"rect":@[@(d.operate.rect.left),@(d.operate.rect.top),@(d.operate.rect.width),@(d.operate.rect.height)]}];
    return d;
}
static void CSProtected(PGOverlayDecision *d, NSString *scene, NSArray *nodes)
{
    Check(d.action==PGOverlayActionOperate && [d.outcomeScene isEqual:scene],@"Current semantic evidence must select its dedicated gate on this frame");
    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
    [policy observeDecision:d scene:scene];
    PGOperate *ordinary=[PGOperate clickOnNode:Node(@"Alpha",20)];
    Check([[policy denialForOperate:ordinary nodes:nodes foreground:YES resolveElement:NO] isEqual:@"protected_scene"],@"A protected observation must deny ordinary model actions");
    if([scene isEqual:@"form"])
        Check(![d.operate.act isEqual:@"CLICK"],@"A submit button must never become a form exit");
    else
    {
        Check(![d.operate.act isEqual:@"TYPE"],@"Ad/paywall precedence must suppress form filling");
        if([d.operate.act isEqual:@"CLICK"])
        {
            Check(d.operate.rect.top<150,@"Ad/paywall content and purchase CTA must not be tapped");
            Check([policy denialForOperate:d.operate nodes:nodes foreground:YES resolveElement:NO]==nil,@"Only the unchanged dedicated coordinate action may pass");
            Check([policy denialForOperate:d.operate nodes:nodes foreground:NO resolveElement:NO]!=nil,@"A gate permit cannot waive foreground ownership");
            Check([policy denialForOperate:d.operate nodes:nodes foreground:YES resolveElement:YES]!=nil,@"A gate permit cannot acquire ordinary element resolution");
        }
    }
}

NSArray *PGCrossSourceGuardScenarios(void)
{
    NSMutableArray *results=[NSMutableArray new];
    void (^scenario)(NSString *,void (^)(PGPreparationLog *))=^(NSString *name,void (^body)(PGPreparationLog *)) {
        PGResetTestTransport();NSString *dir=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:dir];
        BOOL passed=YES;NSString *reason=nil;
        @try {body(log);Check(PGTestTapCount==0,@"Gate and policy evaluation must not inject");}
        @catch(NSException *e) {passed=NO;reason=e.reason ?: e.name;}
        NSMutableDictionary *r=[@{@"name":[@"cross_source_" stringByAppendingString:name],@"passed":@(passed),@"events":log.rows ?: @[]} mutableCopy];
        if(reason) r[@"reason"]=reason;[results addObject:r];
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    };
    for(NSString *scene in @[@"ad",@"paywall",@"form"])
    {
        scenario([scene stringByAppendingString:@"_first_pixel_frame"],^(PGPreparationLog *log) {
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;NSArray *nodes=CSScene(scene,@"Button",@"TextField");
            PGCrossSourceScreen *s=CSPixels(nodes,1);CSProtected(CSDecide(g,s),scene,nodes);
            Check(s.semanticReads==1,@"First-frame protection must read the current per-step semantic boundary");
        });
        scenario([scene stringByAppendingString:@"_changing_pixels"],^(PGPreparationLog *log) {
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
            for(uint64_t i=1;i<=5;i++)
            {
                NSArray *nodes=CSScene(scene,@"Button",@"TextField");
                PGOverlayDecision *d=CSDecide(g,CSPixels(nodes,i));CSProtected(d,scene,nodes);[g noteDecision:d succeeded:YES];
            }
        });
        scenario([scene stringByAppendingString:@"_same_pixels_new_semantics"],^(PGPreparationLog *log) {
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
            for(NSInteger i=0;i<2;i++) Check(CSDecide(g,CSPixels(CSScene(@"ordinary",@"Button",nil),7)).action==PGOverlayActionNone,@"Warm-up is an ordinary readable page");
            NSArray *nodes=CSScene(scene,@"Button",@"TextField");CSProtected(CSDecide(g,CSPixels(nodes,7)),scene,nodes);
        });
    }
    // Removing diagnostic work can move a read across the existing 1500ms
    // boundary. Test both sides with the same protected semantics, then a
    // fresh read. These are injected times, not device latency measurements.
    for(NSString *scene in @[@"ad",@"paywall",@"form"])
        for(NSNumber *millis in @[@1499,@1500,@1501])
            scenario([NSString stringWithFormat:@"%@_latency_%@",scene,millis],^(PGPreparationLog *log) {
                PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
                NSArray *nodes=CSScene(scene,@"Button",@"TextField");
                PGCrossSourceScreen *s=CSPixels(nodes,1);s.semanticSnapshot.elapsedMillis=millis.integerValue;
                PGOverlayDecision *d=CSDecide(g,s);
                if(millis.integerValue<=1500) CSProtected(d,scene,nodes);
                else Check(![d.operate.act isEqual:@"TYPE"] && ![d.operate.act isEqual:@"CLICK"],
                    @"Slow rejected observations cannot authorize a semantic injection");
                CSProtected(CSDecide(g,CSPixels(nodes,2)),scene,nodes);
            });
    for(NSString *failure in @[@"exception",@"slow",@"outside"])
        scenario([failure stringByAppendingString:@"_snapshot_not_positive_evidence"],^(PGPreparationLog *log) {
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
            PGCrossSourceScreen *s=CSPixels(CSScene(@"form",@"Button",@"TextField"),1);
            if([failure isEqual:@"exception"]) s.semanticSnapshot.failure=@"unreadable";
            if([failure isEqual:@"slow"]) s.semanticSnapshot.elapsedMillis=1501;
            if([failure isEqual:@"outside"]) s.semanticSnapshot.outside=YES;
            PGOverlayDecision *d=CSDecide(g,s);
            Check(![d.operate.act isEqual:@"TYPE"] && ![d.operate.act isEqual:@"CLICK"],@"Rejected semantic observations cannot authorize input or close clicks");
        });
    for(NSString *failure in @[@"exception",@"slow"])
        scenario([failure stringByAppendingString:@"_then_fresh_protection"],^(PGPreparationLog *log) {
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
            for(NSInteger i=0;i<2;i++)
            {
                PGCrossSourceScreen *s=CSPixels(@[],9);
                if([failure isEqual:@"exception"]) s.semanticSnapshot.failure=@"unreadable";
                else s.semanticSnapshot.elapsedMillis=1501;
                CSDecide(g,s);
            }
            NSArray *nodes=CSScene(@"paywall",@"Button",nil);CSProtected(CSDecide(g,CSPixels(nodes,9)),@"paywall",nodes);
        });
    for(NSString *label in @[@"Submit",@"提交答案"])
        scenario([@"stub_form_" stringByAppendingString:label],^(PGPreparationLog *log) {
            NSArray *rawNodes=CSScene(@"form",@"UIButton",@"UITextField");((PGElementNode *)rawNodes.lastObject).label=label;
            NSArray *nodes=CSStubNodes(rawNodes);Check([((PGElementNode *)nodes.lastObject).type isEqual:@"UIButton"],@"Parser must preserve the Stub UIKit role");
            PGCrossSourceScreen *s=CSFrame(nodes,@[],YES,1);s.source=@"stub";
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;PGOverlayDecision *d=CSDecide(g,s);CSProtected(d,@"form",nodes);
            Check([d.operate.act isEqual:@"TYPE"] && s.semanticReads==0,@"Stub form must fill once using its own parsed evidence");
        });
    scenario(@"snapshot_form_role_control",^(PGPreparationLog *log) {
        NSArray *nodes=CSScene(@"form",@"Button",@"TextField");PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
        Check([CSDecide(g,CSFrame(nodes,@[],YES,1)).operate.act isEqual:@"TYPE"],@"Existing snapshot form behavior must remain");
    });
    scenario(@"stub_disabled_entry_no_fill",^(PGPreparationLog *log) {
        NSArray *input=CSScene(@"form",@"UIButton",@"UITextField");((PGElementNode *)input.firstObject).enabled=@NO;
        NSArray *nodes=CSStubNodes(input);PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
        PGOverlayDecision *d=CSDecide(g,CSFrame(nodes,@[],YES,1));CSProtected(d,@"form",nodes);
        Check(![d.operate.act isEqual:@"TYPE"],@"Disabled entry stays evidence but must not be typed into");
    });
    scenario(@"form_budget_exit_verification_and_reentry",^(PGPreparationLog *log) {
        PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;NSInteger fills=0,restarts=0,attempts=0;
        for(uint64_t i=1;i<=12;i++)
        {
            NSArray *nodes=CSScene(@"form",@"Button",@"TextField");PGOverlayDecision *d=CSDecide(g,CSPixels(nodes,i));CSProtected(d,@"form",nodes);
            fills += [d.operate.act isEqual:@"TYPE"];restarts += [d.operate.act isEqual:@"RESTART"];attempts += d.operate.act.length>0;
            [g noteDecision:d succeeded:YES];
        }
        Check(fills==1 && restarts==1 && attempts==4,@"Changing pixels cannot renew the one-fill and finite exit budget");
        PGOverlayDecision *wait=CSDecide(g,CSPixels(CSScene(@"ordinary",@"Button",nil),20));
        Check(wait.action==PGOverlayActionOperate && wait.operate.act.length==0,@"One ordinary observation cannot confirm departure");
        Check(CSDecide(g,CSPixels(CSScene(@"ordinary",@"Button",nil),21)).action==PGOverlayActionNone,@"Two readable departure observations release the ordinary explorer");
        Check([CSDecide(g,CSPixels(CSScene(@"form",@"Button",@"TextField"),22)).operate.act isEqual:@"TYPE"],@"A verified new visit can receive its own bounded form budget");
    });
    for(NSString *scene in @[@"ad",@"paywall"])
        scenario([scene stringByAppendingString:@"_precedes_form"],^(PGPreparationLog *log) {
            NSArray *nodes=[CSScene(scene,@"Button",nil) arrayByAddingObjectsFromArray:CSScene(@"form",@"Button",@"TextField")];
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;CSProtected(CSDecide(g,CSPixels(nodes,1)),scene,nodes);
        });
    scenario(@"ordinary_pixel_and_stub_remain_ordinary",^(PGPreparationLog *log) {
        NSArray *nodes=CSScene(@"ordinary",@"Button",nil);PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
        Check(CSDecide(g,CSPixels(nodes,1)).action==PGOverlayActionNone,@"Readable ordinary screenshot semantics remain eligible for exploration");
        PGCrossSourceScreen *s=CSFrame(CSStubNodes(CSScene(@"ordinary",@"UIButton",nil)),@[],YES,2);s.source=@"stub";
        Check(CSDecide(g,s).action==PGOverlayActionNone && s.semanticReads==0,@"UIKit button roles alone must not establish a task");
    });
    scenario(@"search_and_secure_entries_do_not_become_tasks",^(PGPreparationLog *log) {
        for(NSString *field in @[@"UISearchField",@"SecureTextField"])
        {
            PGOverlayGate *g=[PGOverlayGate new];g.eventLog=log;
            Check(CSDecide(g,CSFrame(CSStubNodes(CSScene(@"form",@"UIButton",field)),@[],YES,1)).action==PGOverlayActionNone,@"Search and secure entry exclusions must remain");
        }
    });
    return results;
}
