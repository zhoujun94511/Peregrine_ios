#import "ad_exit_scenarios.h"
#import "PGOverlayGate.h"
#import "PGOperatePlayer.h"
#import "PGActionTiming.h"
#import "PGObservationTrace.h"

// Only monotonic time and the existing simulated device transport are controlled.
@interface PGAdExitClockGate : PGOverlayGate
@property NSTimeInterval clock;
@property NSUInteger clockReads;
@end
@implementation PGAdExitClockGate
- (NSTimeInterval)observationUptime { self.clockReads++; return self.clock; }
@end

@interface PGAdExitLog : PGEventLog
@property NSTimeInterval clock;
@property NSMutableArray<NSDictionary *> *rows;
@end
@implementation PGAdExitLog
- (NSTimeInterval)currentUptime { return self.clock; }
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields]; // Real AnomalyTrail receives every event.
    if(!self.rows) self.rows = [NSMutableArray array];
    NSMutableDictionary *row = [fields mutableCopy] ?: [NSMutableDictionary dictionary];
    row[@"event_type"] = type; row[@"test_uptime"] = @(self.clock);
    [self.rows addObject:row];
}
@end

@interface PGAdExitClockPlayer : PGOperatePlayer
@end
@implementation PGAdExitClockPlayer
+ (PGActionTiming *)actionTiming
{ return [[PGActionTiming alloc] initWithClock:^NSTimeInterval { return PGTestUptime; }]; }
@end

static void Check(BOOL condition, NSString *reason)
{ if(!condition) @throw [NSException exceptionWithName:@"AdExitContract" reason:reason userInfo:nil]; }

static PGElementNode *Node(NSString *type, NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *n = [PGElementNode new];
    n.type=type; n.identifier=identifier; n.label=label; n.value=@""; n.rect=rect;
    n.visible=YES; n.enabled=@YES; n.children=@[];
    n.clickable=[type isEqual:@"Button"]; n.interactive=n.clickable;
    return n;
}

static PGStepScreen *Screen(NSString *layout, NSUInteger frame)
{
    PGStepScreen *s = [PGStepScreen new];
    s.source=@"snapshot"; s.usePoints=YES; s.hierarchyInspected=YES;
    s.activity=@"Generic.Host"; s.fingerprint=1000+frame;
    s.screenSize=CGSizeMake(390,844); s.pixelSize=s.screenSize;
    if([layout isEqual:@"ordinary"])
        s.nodes=@[Node(@"Button",@"home.library",@"Library",(PGElementRect){20,180,160,48}),
                  Node(@"Button",@"home.settings",@"Settings",(PGElementRect){210,180,160,48})];
    else
    {
        NSMutableArray *nodes = [NSMutableArray arrayWithObjects:
            Node(@"Image",@"creative",@"Advertisement",(PGElementRect){0,100,390,640}),
            Node(@"Button",@"advertiser.cta",@"Install",(PGElementRect){70,720,250,60}),
            Node(@"StaticText",@"countdown",@"5s",(PGElementRect){170,100,50,30}),nil];
        if([layout isEqual:@"wide"])
            [nodes addObject:Node(@"Button",@"ad.close.bar",@"Close ad",(PGElementRect){8,40,374,40})];
        else
        {
            if([layout isEqual:@"dual"] || [layout isEqual:@"left"])
                [nodes addObject:Node(@"Button",@"ad.close.left",@"Close ad",(PGElementRect){8,40,40,40})];
            if(![layout isEqual:@"left"])
                [nodes addObject:Node(@"Button",[layout isEqual:@"unnamed"] ? @"corner.control" : @"ad.close.right",[layout isEqual:@"unnamed"] ? @"" : @"Close ad",
                    (PGElementRect){342,40,40,40})];
        }
        if([layout isEqual:@"disabled"]) ((PGElementNode *)nodes.lastObject).enabled=@NO;
        s.nodes=nodes;
    }
    [PGElementNode assignPaths:s.nodes parentPath:@""];
    return s;
}

static BOOL IsWait(PGOverlayDecision *d)
{ return d.action==PGOverlayActionOperate && (d.operate.act.length==0 || [d.operate.act isEqual:@"WAIT"]); }
static BOOL IsClick(PGOverlayDecision *d)
{ return d.action==PGOverlayActionOperate && [d.operate.act isEqual:@"CLICK"]; }
static BOOL SameTarget(PGOperate *a, PGOperate *b)
{
    return a.rect.left==b.rect.left && a.rect.top==b.rect.top &&
        a.rect.width==b.rect.width && a.rect.height==b.rect.height;
}
static NSArray *Events(PGAdExitLog *log, NSString *phase)
{
    NSMutableArray *rows=[NSMutableArray array];
    for(NSDictionary *row in log.rows)
        if([row[@"event_type"] isEqual:@"ad_exit"] && (!phase || [row[@"phase"] isEqual:phase])) [rows addObject:row];
    return rows;
}

@interface PGAdExitRun : NSObject
@property PGAdExitClockGate *gate;
@property PGAdExitLog *log;
@property PGExecutionPolicy *policy;
@property XCUIApplication *app;
@property PGStepScreen *screen;
@property NSMutableArray<NSMutableDictionary *> *steps;
- (PGOverlayDecision *)observe:(PGStepScreen *)screen at:(NSTimeInterval)elapsed;
- (PGOperateResult)execute:(PGOverlayDecision *)decision;
@end
@implementation PGAdExitRun
- (instancetype)init
{
    self=[super init];
    if(self) {
        _gate=[PGAdExitClockGate new];
        _log=[[PGAdExitLog alloc] initWithDirectory:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        _gate.eventLog=_log;
        _policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
        _app=[XCUIApplication new]; _app.state=XCUIApplicationStateRunningForeground;
        _steps=[NSMutableArray array];
    }
    return self;
}
- (PGOverlayDecision *)observe:(PGStepScreen *)screen at:(NSTimeInterval)elapsed
{
    self.screen=screen; self.gate.clock=100+elapsed; self.log.clock=self.gate.clock; PGTestUptime=self.gate.clock;
    PGTestSnapshotNodes=screen.nodes;
    [self.policy beginStep]; [self.gate beginStep];
    PGOverlayDecision *d=[self.gate decisionForScreen:screen application:self.app];
    [self.policy observeDecision:d scene:@"overlay"];
    if(d.action!=PGOverlayActionNone)
        Check(self.policy.protectedScene,@"Real ExecutionPolicy must retain protection for every Gate wait/exit action");
    [self.steps addObject:[@{@"elapsed":@(elapsed), @"fingerprint":@(screen.fingerprint), @"gate_action":@(d.action),
        @"act":d.operate.act ?: @"", @"target":d.operate.text ?: @"", @"scene":d.outcomeScene ?: @"",
        @"left":@(d.operate.rect.left), @"top":@(d.operate.rect.top),
        @"width":@(d.operate.rect.width), @"height":@(d.operate.rect.height)} mutableCopy]];
    return d;
}
- (PGOperateResult)execute:(PGOverlayDecision *)decision
{
    // PGTestRun skips Player and noteDecision for the Gate's empty-act waits.
    if(decision.action!=PGOverlayActionOperate || decision.operate.act.length==0) return PGOperateResultSkipped;
    PGExecutionReceipt *receipt=nil;
    PGOperateResult result=[PGAdExitClockPlayer traceOperate:decision.operate nodes:self.screen.nodes inApp:self.app
        cases:nil log:self.log timeoutMillis:8000 resolveElement:NO screen:self.screen.screenSize policy:self.policy receipt:&receipt];
    NSUInteger reads=self.gate.clockReads;
    [self.gate noteDecision:decision succeeded:result==PGOperateResultSuccess];
    Check(self.gate.clockReads==reads,@"noteDecision must consume the receipt without reading the observation clock");
    NSMutableDictionary *row=self.steps.lastObject;
    row[@"result"]=@(result); row[@"injection_attempted"]=@(receipt.injectionAttempted);
    Check(receipt!=nil,@"Real Player must provide an execution receipt");
    return result;
}
@end

static PGOverlayDecision *FirstClose(PGAdExitRun *run, NSString *layout)
{
    PGOverlayDecision *d=[run observe:Screen(layout,0) at:0];
    Check(IsClick(d) && [d.outcomeScene isEqual:@"ad"],@"Real OverlayGate must classify this as ad and immediately request its named close");
    Check([run execute:d]==PGOperateResultSuccess && PGTestTapCount==1,@"First named close must execute through the real protected Player");
    return d;
}

// Drive an unchanged ad until the first restart request. This is an external
// elapsed-time/action bound, not a copy of the Gate's internal state machine.
static PGOverlayDecision *DriveToRestart(PGAdExitRun *run, NSString *layout, NSTimeInterval from, NSTimeInterval until)
{
    for(NSTimeInterval t=from;t<=until;t+=.25) {
        PGOverlayDecision *d=[run observe:Screen(layout,(NSUInteger)(t*100)+1) at:t];
        Check(d.action!=PGOverlayActionNone,@"An ad may never leak into ordinary exploration while waiting or escalating");
        Check([run execute:d]==(IsWait(d)?PGOperateResultSkipped:PGOperateResultSuccess),@"Every real exit action must execute successfully in this transport");
        if([d.operate.act isEqual:@"RESTART"]) return d;
    }
    return nil;
}

static NSArray<NSDictionary *> *Clicks(PGAdExitRun *run)
{ return [run.steps filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"act == 'CLICK'"]]; }

static void CheckNoCTA(PGAdExitRun *run)
{
    for(NSDictionary *step in Clicks(run)) {
        CGFloat x=[step[@"left"] doubleValue]+[step[@"width"] doubleValue]/2;
        CGFloat y=[step[@"top"] doubleValue]+[step[@"height"] doubleValue]/2;
        Check(!CGRectContainsPoint(CGRectMake(70,720,250,60),CGPointMake(x,y)),@"No Gate close may aim at the advertiser CTA");
        Check(y<100,@"Only observed safe close controls may be tapped in this ad");
    }
}

#include "ad_close_evidence_scenarios.h"

NSArray<NSDictionary *> *PGAdExitScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    void (^scenario)(NSString *,void (^)(PGAdExitRun *))=^(NSString *name,void (^body)(PGAdExitRun *)) {
        PGResetTestTransport(); PGAdExitRun *run=[PGAdExitRun new];
        NSMutableDictionary *result=[@{@"name":name,
            @"evidence_kind":@"synthetic semantic snapshots and deterministic time; not an original device trace replay"} mutableCopy];
        @try { body(run); result[@"passed"]=@YES; }
        @catch(NSException *e) { result[@"passed"]=@NO; result[@"reason"]=e.reason ?: e.name; }
        result[@"steps"]=run.steps; result[@"events"]=run.log.rows ?: @[];
        result[@"metrics"]=[run.log.anomalies fields][@"anomalies"];
        result[@"transport"]=@{@"injections":@(PGTestTapCount),@"terminate":@(PGTestTerminateCount),@"launch":@(PGTestLaunchCount)};
        [run.log finish];
        [[NSFileManager defaultManager] removeItemAtPath:run.log.filePath.stringByDeletingLastPathComponent error:NULL];
        [results addObject:result];
    };

    scenario(@"disabled_named_close_waits_then_enabled_first_attempt_exits",^(PGAdExitRun *run) {
        for(NSNumber *t in @[@0,@1,@3.9]) {
            PGOverlayDecision *d=[run observe:Screen(@"disabled",t.unsignedIntegerValue) at:t.doubleValue];
            if(!IsWait(d)) [run execute:d]; // Preserve a real unsafe baseline injection in red evidence.
            Check(IsWait(d) && [d.outcomeScene isEqual:@"ad"] && PGTestTapCount==0,
                @"A visible but explicitly disabled named close must WAIT with zero injection and no consumed side attempt");
        }
        PGOverlayDecision *close=[run observe:Screen(@"right",4) at:4];
        Check(IsClick(close) && [run execute:close]==PGOperateResultSuccess,@"When enabled at four seconds, the same named close must immediately get its unused first attempt");
        NSArray *requests=Events(run.log,@"close_requested");
        Check(requests.count==1 && [requests[0][@"retry"] isEqual:@NO],@"Disabled observations must not consume the side's first attempt");
        Check(IsWait([run observe:Screen(@"ordinary",5) at:4.1]),@"One ordinary observation after the actual close still requires confirmation");
        Check([run observe:Screen(@"ordinary",6) at:4.2].action==PGOverlayActionNone,@"Two ordinary observations confirm the enabled close's natural exit");
        Check(PGTestTapCount==1 && PGTestTerminateCount==0 && [[run.log.anomalies fields][@"anomalies"][@"restart_attempts"] integerValue]==0,
            @"The delayed-enabled close exits with one safe click and no BACK/restart");
    });

    scenario(@"permanently_disabled_close_escapes_without_any_close_click",^(PGAdExitRun *run) {
        Check(DriveToRestart(run,@"disabled",0,12)!=nil,@"A permanently disabled close must not wait forever");
        Check(Clicks(run).count==0,@"An explicitly disabled close must never be tapped, including at the loading deadline");
        NSUInteger back=NSNotFound;
        for(NSUInteger i=0;i<run.steps.count;i++) if([run.steps[i][@"act"] isEqual:@"BACK"]) {back=i;break;}
        Check(back!=NSNotFound && [run.steps[back][@"elapsed"] doubleValue]>=8 && [run.steps[back][@"elapsed"] doubleValue]<=8.25,
            @"Permanent disability must use the original eight-second window before BACK");
        Check(back+1<run.steps.count && [run.steps[back+1][@"act"] length]==0 && [run.steps.lastObject[@"elapsed"] doubleValue]>=9,
            @"Successful BACK requires a fresh still-ad settling interval before restart");
        Check([[run.log.anomalies fields][@"anomalies"][@"restart_attempts"] integerValue]==1 && PGTestLaunchCount==1,
            @"Only the actual bounded restart is counted as a restart attempt");
    });

    scenario(@"dynamic_disabled_close_does_not_extend_loading_deadline",^(PGAdExitRun *run) {
        BOOL backed=NO;
        for(NSUInteger i=0;i<=33;i++) {
            NSTimeInterval t=i*.25; PGStepScreen *s=Screen(@"disabled",i);
            s.nodes[0].label=[NSString stringWithFormat:@"Advertisement frame %lu",(unsigned long)i];
            s.nodes.lastObject.label=i%2 ? @"Close ad" : @"关闭广告";
            PGOverlayDecision *d=[run observe:s at:t];
            [run execute:d];
            Check(Clicks(run).count==0,@"Dynamic labels/fingerprints cannot make a disabled close actionable");
            if([d.operate.act isEqual:@"BACK"]) {
                Check(t>=8 && t<=8.25,@"Dynamic disabled frames must share one bounded eight-second loading deadline");
                backed=YES;break;
            }
            Check(IsWait(d),@"Before the fixed deadline, disabled ad controls stay protected and wait");
        }
        Check(backed,@"Dynamic disabled frames cannot renew loading forever");
    });

    scenario(@"named_close_returned_still_ad_waits",^(PGAdExitRun *run) {
        FirstClose(run,@"right");
        Check(IsWait([run observe:Screen(@"right",1) at:.05]),@"A successful close command followed by the same ad must WAIT, not immediately BACK/RESTART");
        Check(IsWait([run observe:Screen(@"right",2) at:1.1]),@"After effect settling, the remaining original eight-second loading window must still WAIT");
        Check(Events(run.log,@"effect_wait").count>0 && Events(run.log,@"loading_wait").count>0,@"Effect and loading observations need separate ad_exit evidence");
        Check(PGTestTapCount==1 && [[run.log.anomalies fields][@"anomalies"][@"restart_attempts"] integerValue]==0,@"A returned close command is not an exit or a restart opportunity");
    });

    scenario(@"delayed_close_retries_same_safe_target_then_exits",^(PGAdExitRun *run) {
        PGOverlayDecision *first=FirstClose(run,@"right");
        Check(IsWait([run observe:Screen(@"right",1) at:.1]),@"Still-ad posterior must settle before another action");
        PGOverlayDecision *retry=[run observe:Screen(@"right",2) at:8.1];
        Check(IsClick(retry) && SameTarget(first.operate,retry.operate),@"At the shared deadline, the same still-present safe close gets one retry");
        Check([run execute:retry]==PGOperateResultSuccess,@"Retry must use the real Player");
        Check(IsWait([run observe:Screen(@"right",3) at:8.2]),@"Retry completion needs a new observation settling window");
        Check(IsWait([run observe:Screen(@"ordinary",4) at:8.3]),@"First ordinary observation retains the protection confirmation wait");
        Check([run observe:Screen(@"ordinary",5) at:8.5].action==PGOverlayActionNone,@"Two real ordinary observations confirm exit");
        Check(PGTestTapCount==2 && PGTestTerminateCount==0,@"A delayed close that works must exit without restart");
        NSArray *requests=Events(run.log,@"close_requested");
        Check(requests.count==2 && ![requests[0][@"retry"] boolValue] && [requests[1][@"retry"] boolValue],@"Request evidence must distinguish the first close from its retry");
    });

    scenario(@"ineffective_named_close_is_bounded_with_back_posterior",^(PGAdExitRun *run) {
        FirstClose(run,@"right");
        PGOverlayDecision *restart=DriveToRestart(run,@"right",.25,14);
        Check(restart!=nil && [restart.operate.restartSource isEqual:@"ad_exit"],@"An ineffective close must reach the existing ad_exit restart within a finite bound");
        Check(Clicks(run).count==2,@"Before escalation, a still-present named side must receive exactly first attempt plus one retry");
        NSUInteger back=NSNotFound;
        for(NSUInteger i=0;i<run.steps.count;i++) if([run.steps[i][@"act"] isEqual:@"BACK"]) {back=i;break;}
        Check(back!=NSNotFound && [run.steps[back][@"elapsed"] doubleValue]>=9,@"BACK must follow eight-second loading and a fresh post-retry observation");
        Check(back+1<run.steps.count && [run.steps[back+1][@"act"] length]==0,@"A successful BACK must also get a new still-ad settling observation before restart");
        NSDictionary *metrics=[run.log.anomalies fields][@"anomalies"];
        Check([metrics[@"restart_attempts"] integerValue]==1 && [metrics[@"restart_commands_returned"] integerValue]==1 && PGTestLaunchCount==1,@"Real anomaly metrics count one executed restart, not close/back requests");
        Check(Events(run.log,@"back_requested").count==1 && Events(run.log,@"restart_requested").count==1,@"Bounded escalation requests must be separately explainable");
        CheckNoCTA(run);
    });

    scenario(@"dynamic_pixels_and_labels_do_not_renew_deadline",^(PGAdExitRun *run) {
        FirstClose(run,@"left"); BOOL retried=NO,otherSideTried=NO;
        for(NSUInteger i=1;i<=33;i++) {
            NSTimeInterval t=i*.25; PGStepScreen *s=Screen(t<6 ? @"left" : @"dual",i);
            s.nodes[0].label=[NSString stringWithFormat:@"Advertisement creative frame %lu",(unsigned long)i];
            s.nodes.lastObject.label=i%2 ? @"Close ad" : @"关闭广告";
            PGOverlayDecision *d=[run observe:s at:t];
            Check(IsWait(d) || IsClick(d),@"Dynamic ad frames must not cause pre-deadline BACK/RESTART");
            if(IsClick(d)) {
                if(d.operate.rect.left>300 && !otherSideTried) {
                    Check(t>=6 && t<8,@"A newly observed safe opposite side gets its first attempt inside the existing loading window");
                    Check([run execute:d]==PGOperateResultSuccess,@"The opposite safe close executes through the real Player");
                    otherSideTried=YES;continue;
                }
                Check(t>=8 && t<=8.25,@"Changing pixels or labels cannot renew the first-close eight-second deadline");
                Check([run execute:d]==PGOperateResultSuccess,@"The bounded dynamic-page retry must execute"); retried=YES;break;
            }
        }
        Check(retried && otherSideTried,@"Dynamic labels and another side's first attempt must not renew the shared loading deadline");
    });

    scenario(@"unnamed_corner_preserves_original_eight_second_wait",^(PGAdExitRun *run) {
        for(NSNumber *t in @[@0,@1,@7.9]) {
            PGOverlayDecision *d=[run observe:Screen(@"unnamed",t.unsignedIntegerValue) at:t.doubleValue];
            Check(IsWait(d) && [d.outcomeScene isEqual:@"ad"],@"An unnamed corner stays protected and unclicked for the original loading window");
        }
        Check(PGTestTapCount==0,@"An unnamed candidate must never become an early close tap");
        PGOverlayDecision *d=[run observe:Screen(@"unnamed",9) at:8.1];
        Check([d.operate.act isEqual:@"BACK"] && [run execute:d]==PGOperateResultSuccess,
            @"The loading deadline permits bounded safe return, never a geometry-only close click");
        Check(Clicks(run).count==0,@"No positive close evidence means no close injection at the deadline");
        CheckNoCTA(run);
    });

    for(NSString *layout in @[@"dual",@"wide"]) {
        scenario([layout stringByAppendingString:@"_safe_ends_each_at_most_first_plus_retry"],^(PGAdExitRun *run) {
            FirstClose(run,layout);
            PGOperate *cta=[PGOperate clickOnNode:run.screen.nodes[1]];
            PGExecutionReceipt *receipt=nil;
            PGOperateResult blocked=[PGAdExitClockPlayer traceOperate:cta nodes:run.screen.nodes inApp:run.app cases:nil log:run.log
                timeoutMillis:8000 resolveElement:NO screen:run.screen.screenSize policy:run.policy receipt:&receipt];
            Check(blocked==PGOperateResultSkipped && !receipt.injectionAttempted && PGTestTapCount==1,
                @"A foreign advertiser CTA cannot use the Gate's sealed close permit");
            Check([[run.log.anomalies fields][@"anomalies"][@"blocked_protected"] integerValue]==1,
                @"The actual protected CTA denial must reach aggregated anomaly counts");
            Check(DriveToRestart(run,layout,.25,18)!=nil,@"Two safe ends still have a finite total escape bound");
            NSInteger left=0,right=0;
            for(NSDictionary *step in Clicks(run)) {
                CGFloat x=[step[@"left"] doubleValue]+[step[@"width"] doubleValue]/2;
                if(x<100) left++; else if(x>290) right++;
            }
            Check(left==2 && right==2 && Clicks(run).count==4,@"Each observed side/wide-bar end gets its first attempt and exactly one retry, then no more taps");
            CheckNoCTA(run);
        });
    }

    scenario(@"ordinary_confirmation_allows_a_fresh_ad_episode",^(PGAdExitRun *run) {
        FirstClose(run,@"right");
        Check(IsWait([run observe:Screen(@"ordinary",1) at:.2]),@"One ordinary frame is not enough to reset an ad episode");
        Check(IsWait([run observe:Screen(@"right",2) at:.3]),@"A transient ordinary frame must not reset the previous close budget");
        Check(IsWait([run observe:Screen(@"ordinary",3) at:.4]),@"Ordinary confirmation starts again after the ad reappears");
        Check([run observe:Screen(@"ordinary",4) at:.5].action==PGOverlayActionNone && !run.policy.protectedScene,@"Two ordinary observations release the real execution policy");
        PGOverlayDecision *fresh=[run observe:Screen(@"right",5) at:.6];
        Check(IsClick(fresh) && [run execute:fresh]==PGOperateResultSuccess,@"A truly new ad episode can immediately use the safe named close again");
        Check(PGTestTapCount==2 && PGTestTerminateCount==0,@"Confirmed natural exit and next episode require no restart");
    });

    scenario(@"execution_failure_is_not_reported_as_close_success",^(PGAdExitRun *run) {
        PGOverlayDecision *d=[run observe:Screen(@"right",0) at:0];
        Check(IsClick(d),@"Failure case still uses a real named-close decision");
        PGTestInjectionFailures=1;
        Check([run execute:d]==PGOperateResultExecutionFailed && [run.steps.lastObject[@"injection_attempted"] boolValue],@"The actual transport exception must reach the real Player receipt");
        NSArray *events=Events(run.log,@"action_result");
        Check(events.count==1 && [events[0][@"act"] isEqual:@"CLICK"] && [events[0][@"succeeded"] isEqual:@NO],@"ad_exit evidence must retain a failed close result; a request/attempt must never become close success");
        Check([run observe:Screen(@"right",1) at:.1].action!=PGOverlayActionNone && run.policy.protectedScene,@"An execution failure cannot release ad protection");
        Check([[run.log.anomalies fields][@"anomalies"][@"restart_attempts"] integerValue]==0,@"Failed close is not an executed recovery restart");
    });

    PGAdCloseEvidenceScenarios(scenario);
    return results;
}
