#import "verification_feedback_scenarios.h"
#import "PGExplorationFeedback.h"
#import "PGRecoveryProbe.h"
#import "PGRecoveryLedger.h"
#import "PGExecutionReceipt.h"
#import "PGImageGate.h"
#import "PGModel.h"

@interface PGExplorationFeedback (PGVerificationContract)
- (void)holdForRecoveryVerificationWithScreen:(PGStepScreen *)screen;
@end

// Only transport and monotonic time are controlled. The real selector,
// readiness, Player, Gate, Probe, Ledger, Feedback and outcome memory run here.
@interface PGVerificationClockLog : PGEventLog
@property NSTimeInterval clock;
@property NSMutableArray<NSDictionary *> *rows;
@property NSTimeInterval actionEndDelay;
@end
@implementation PGVerificationClockLog
- (NSTimeInterval)currentUptime { return self.clock; }
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    if([type isEqual:@"action_end"]) {self.clock+=self.actionEndDelay;self.actionEndDelay=0;}
    [super recordEventType:type fields:fields];
    if(!self.rows) self.rows=[NSMutableArray array];
    NSMutableDictionary *row=[fields mutableCopy] ?: [NSMutableDictionary dictionary];
    row[@"event_type"]=type; [self.rows addObject:row];
}
@end
static void Check(BOOL ok, NSString *reason)
{ if(!ok) @throw [NSException exceptionWithName:@"VerificationFeedback" reason:reason userInfo:nil]; }
static PGElementNode *Node(NSString *type, NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *n=[PGElementNode new];n.type=type;n.identifier=identifier;n.label=label;n.value=@"";
    n.rect=rect;n.visible=YES;n.enabled=@YES;n.children=@[];
    n.clickable=[@[@"Button",@"TextField"] containsObject:type];n.interactive=n.clickable;return n;
}
static PGStepScreen *Screen(BOOL preview)
{
    PGStepScreen *s=[PGStepScreen new];s.source=@"snapshot";s.usePoints=YES;s.hierarchyInspected=YES;
    s.activity=preview ? @"Generic.Preview" : @"Generic.Origin";s.fingerprint=preview?202:101;
    s.screenSize=CGSizeMake(390,844);s.pixelSize=s.screenSize;
    s.nodes=preview ? @[
        Node(@"Image",@"",@"Photo viewer",(PGElementRect){20,160,350,580}),
        Node(@"Button",@"preview.close",@"Close",(PGElementRect){12,60,60,44})] : @[
        Node(@"Button",@"preview.entry",@"Open preview",(PGElementRect){12,80,80,44}),
        Node(@"Button",@"other.entry",@"Other destination",(PGElementRect){180,240,160,44}),
        Node(@"TextField",@"business.value",@"Answer",(PGElementRect){20,400,160,44})];
    [PGElementNode assignPaths:s.nodes parentPath:@""];return s;
}
static NSArray *Events(PGVerificationClockLog *log, NSString *type, NSString *stage)
{
    NSMutableArray *a=[NSMutableArray array];
    for(NSDictionary *e in log.rows) if([e[@"event_type"] isEqual:type] && (!stage || [e[@"stage"] isEqual:stage])) [a addObject:e];
    return a;
}
static PGOperateResult Execute(PGExplorationFeedback *f, PGOperate *op, PGStepScreen *s, XCUIApplication *app,
    PGExecutionPolicy *policy, PGVerificationClockLog *log, BOOL ordinary)
{
    PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:s.nodes inApp:app cases:nil log:log timeoutMillis:8000
        resolveElement:NO screen:s.screenSize policy:policy receipt:&receipt];
    if(ordinary) [f noteExecution:op result:result screen:s receipt:receipt];
    else [f noteProtectedExecution:op result:result];
    return result;
}
// Mirrors the runner ordering, including Gate early continue and the distinct
// ordinary Probe verification wait before ordinary Feedback can see the tree.
static PGOverlayDecision *Step(PGExplorationFeedback *f, PGRecoveryProbe *probe, PGImageGate *gate,
    PGVerificationClockLog *log, PGStepScreen *screen, XCUIApplication *app, PGExecutionPolicy *policy)
{
    [f beginStep];screen.observationID=NSUUID.UUID.UUIDString;screen.captureStartedAt=log.clock-0.001;
    PGOverlayDecision *d=[gate decisionForScreen:screen application:app];
    [policy observeDecision:d scene:@"image"];
    if(d.action!=PGOverlayActionNone) [probe observeScreen:screen decision:d foreground:YES];
    [f observeProtectedDecision:d];
    if(d.action==PGOverlayActionOperate)
    {
        if(d.operate.act.length) Execute(f,d.operate,screen,app,policy,log,NO);
    }
    else if(d.action==PGOverlayActionNone)
    {
        [probe observeScreen:screen decision:d foreground:YES];
        if([probe shouldWaitForVerification])
        {
            if([f respondsToSelector:@selector(holdForRecoveryVerificationWithScreen:)]) [f holdForRecoveryVerificationWithScreen:screen];
            else [f holdForRecoveryVerification]; // Frozen production must fail semantically, not for a missing selector.
        }
        else [f observeScreen:screen];
    }
    else [f interrupt];
    [f finishStep];return d;
}
NSArray<NSDictionary *> *PGVerificationFeedbackScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    for(NSString *mode in @[@"confirmed",@"retry_expiry",@"changed_value",@"unexecuted_origin",@"failed_close",
        @"sample_budget",@"time_budget",@"superseded",@"preemption",@"restart",@"unreadable",@"unknown_gate",@"scene_switch",
        @"protected_budget",@"pixels",@"cached",@"outside_capture",@"failed_source",@"early_time_budget",@"early_sample_budget",@"command_time_budget",@"selector_accounting"])
    {
        PGResetTestTransport();
        PGVerificationClockLog *log=[[PGVerificationClockLog alloc] initWithDirectory:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        @try
        {
            log.clock=100;
            PGModel *model=[PGModel new];model.skipRestart=YES;
            PGExplorationFeedback *f=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return log.clock;}];
            PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];PGImageGate *gate=[PGImageGate new];
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGStepScreen *home=Screen(NO),*preview=Screen(YES);
            NSMutableArray *live=[NSMutableArray array];
            for(PGElementNode *n in home.nodes)
            {
                XCUIElement *element=[XCUIElement new];element.elementType=[n.type isEqual:@"TextField"]?XCUIElementTypeTextField:XCUIElementTypeButton;
                element.identifier=n.identifier;element.label=n.label;element.value=n.value;element.exists=YES;
                element.frame=CGRectMake(n.rect.left,n.rect.top,n.rect.width,n.rect.height);[live addObject:element];
            }
            PGTestElements=live;PGTestSnapshotNodes=home.nodes;
            [f beginStep];[f observeScreen:home];model.selector.target=@"preview.entry";
            PGOperate *entry=[model operateForNodes:home.nodes activity:home.activity];model.selector.target=nil;
            Check([entry.text isEqual:@"Open preview"],@"Real selector must choose ordinary source");
            NSInteger entryChoices=model.selector.storedStepCount;
            Check(entryChoices==1,@"Initial ordinary selection increments choice accounting before execution");
            Check([f prepareOperate:entry screen:home]==PGTargetReadinessWait,@"Source needs first readiness observation");[f finishStep];
            [f beginStep];[f observeScreen:home];Check([f prepareOperate:entry screen:home]==PGTargetReadinessReady,@"Source must become ready");
            if(![mode isEqual:@"unexecuted_origin"])
            {
                if([mode isEqual:@"failed_source"]) PGTestInjectionFailures=1;
                PGOperateResult result=Execute(f,entry,home,app,policy,log,YES);
                Check([mode isEqual:@"failed_source"] ? result!=PGOperateResultSuccess : result==PGOperateResultSuccess,
                    [NSString stringWithFormat:@"Source Player result did not match fixture: %@",log.rows]);
            }
            [f finishStep];
            if([mode isEqual:@"failed_close"]) PGTestInjectionFailures=1;
            if([mode isEqual:@"command_time_budget"]) log.actionEndDelay=16;
            log.clock=100.1;PGOverlayDecision *close=Step(f,probe,gate,log,preview,app,policy);
            Check(close.action==PGOverlayActionOperate && [close.operate.act isEqual:@"CLICK"],@"Real ImageGate must select dedicated close");
            if([mode isEqual:@"protected_budget"])
                for(NSUInteger i=0;i<31;i++) {[f beginStep];[f observeProtectedDecision:close];[f finishStep];}
            if([mode isEqual:@"early_time_budget"])
            {
                log.clock=116;[probe tick];
            }
            if([mode isEqual:@"early_sample_budget"])
            {
                PGOverlayDecision *held=[PGOverlayDecision new];held.action=PGOverlayActionOperate;held.outcomeScene=@"image_preview";
                for(NSUInteger i=0;i<12;i++)
                {
                    log.clock=100.11+i*.01;preview.observationID=NSUUID.UUID.UUIDString;preview.captureStartedAt=log.clock-.001;
                    [f beginStep];[probe observeScreen:preview decision:held foreground:YES];[f observeProtectedDecision:held];[f finishStep];
                }
            }
            NSTimeInterval delay=[@[@"early_time_budget",@"command_time_budget"] containsObject:mode]?16:0;
            log.clock=100.3+delay;Step(f,probe,gate,log,home,app,policy); // Gate's first ordinary-looking hold.
            if([mode isEqual:@"pixels"]) home.source=@"screenshot";
            if([mode isEqual:@"cached"]) home.hierarchyInspected=NO;
            if([mode isEqual:@"outside_capture"]) home.outside=YES;
            log.clock=100.5+delay;Step(f,probe,gate,log,home,app,policy); // Probe wait; missing in older Feedback tests.
            home.source=@"snapshot";home.hierarchyInspected=YES;home.outside=NO;
            Check(model.graph.transitions.count==0 && f.pendingOperate==nil,@"Verification cannot learn protected edges or retain queued taps");
            if([mode isEqual:@"changed_value"]) home.nodes[2].value=@"changed";
            if([mode isEqual:@"preemption"]) {[probe interrupt:@"remote_command"];[f interrupt];}
            if([mode isEqual:@"restart"]) [f observeForeground:PGForegroundWatchReturn state:XCUIApplicationStateNotRunning recovery:PGAppWatchRecoveryRestart];
            if([mode isEqual:@"unknown_gate"] || [mode isEqual:@"scene_switch"])
            {
                PGOverlayDecision *boundary=[PGOverlayDecision new];boundary.action=PGOverlayActionOperate;
                boundary.outcomeScene=[mode isEqual:@"scene_switch"] ? @"paywall" : nil;
                [f beginStep];[f observeProtectedDecision:boundary];[f finishStep];
            }
            if([mode isEqual:@"unreadable"])
            {
                home.hierarchyUnread=YES;log.clock=100.7;Step(f,probe,gate,log,home,app,policy);home.hierarchyUnread=NO;
            }
            if([mode isEqual:@"sample_budget"])
            {
                for(NSUInteger i=0;i<12;i++) {log.clock=100.6+i*.01;Step(f,probe,gate,log,home,app,policy);}
            }
            if([mode isEqual:@"superseded"])
            {
                [probe interrupt:@"different_episode"];
                [log recordEventType:@"hang_detected" fields:@{@"reason":@"other_recovery"}];
                [log recordEventType:@"action_start" fields:@{@"scene":@"image",@"action":@{@"type":@"BACK"}}];
                [log recordEventType:@"action_end" fields:@{@"result":@"success"}];
            }
            log.clock=[mode isEqual:@"time_budget"] ? 116 : 101.2+delay;Step(f,probe,gate,log,home,app,policy);
            log.clock+=.6;Step(f,probe,gate,log,home,app,policy);
            BOOL expected=[@[@"confirmed",@"retry_expiry",@"selector_accounting"] containsObject:mode];
            NSArray *returns=Events(log,@"exploration_outcome",@"protected_return");
            Check(returns.count==(expected?1:0),[NSString stringWithFormat:@"Real Probe wait lost or fabricated protected return (%@): %@",mode,returns]);
            Check(model.selector.nodeEligibility(home.nodes[0])!=expected,@"Only confirmed source entry may cool");
            Check(model.selector.nodeEligibility(home.nodes[1]),@"Other ordinary destination must remain eligible");
            Check(Events(log,@"exploration_outcome",@"observed_progress").count==0,@"Dedicated exit or value change must not grant ordinary progress");
            Check(model.selector.storedStepCount==entryChoices,@"Protected recovery must not add selector choices");
            if(expected)
            {
                Check([returns[0][@"cooldown_observations"] unsignedIntegerValue]==8,@"Keep existing bounded eight-observation cooldown");
                Check(!log.recovery.active && [[log.anomalies fields][@"anomalies"][@"recovery_episodes_recovered"] integerValue]==1,@"Only confirmed Ledger exit permits settlement");
                if([mode isEqual:@"selector_accounting"])
                {
                    model.selector.target=@"other.entry";
                    PGOperate *other=[model operateForNodes:home.nodes activity:home.activity];model.selector.target=nil;
                    Check([other.text isEqual:@"Other destination"] && model.selector.storedStepCount==entryChoices+1,
                        @"A deliberate unexecuted ordinary alternative adds one choice, not a protected reward");
                    [model discardLatestOperate];
                    Check(model.graph.transitions.count==0 && f.pendingOperate==nil &&
                        Events(log,@"exploration_outcome",@"observed_progress").count==0,@"Selection cannot fabricate an executed edge or progress");
                }
                if([mode isEqual:@"retry_expiry"])
                {
                    for(NSUInteger i=0;i<8;i++) {[f beginStep];[f observeScreen:home];[f finishStep];}
                    Check(model.selector.nodeEligibility(home.nodes[0]),@"Expired cooldown must permit retry");
                }
            }
            [results addObject:@{@"name":[@"verification_feedback_" stringByAppendingString:mode],@"passed":@YES}];
        }
        @catch(NSException *e) {[results addObject:@{@"name":[@"verification_feedback_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: @""}];}
        @finally {[log finish];[[NSFileManager defaultManager] removeItemAtPath:log.filePath.stringByDeletingLastPathComponent error:NULL];}
    }
    return results;
}
