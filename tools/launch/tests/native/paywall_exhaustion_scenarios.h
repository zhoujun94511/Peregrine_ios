#pragma once
#include "image_exhaustion_scenarios.h"

@interface PGSettlementLog : PGImageLog
@property NSTimeInterval clock;
@end
@implementation PGSettlementLog
- (NSTimeInterval)currentUptime {return self.clock;}
@end
@interface PGSettlementNoFeedbackGate : PGOverlayGate
@end
@implementation PGSettlementNoFeedbackGate
- (void)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded {}
@end

// Controlled ordinary response includes source-bound body evidence. A bare
// node list is intentionally insufficient for the production TransitionGate.
@interface PGSettlementHome : PGStepScreen
@end
@implementation PGSettlementHome
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    PGStepSnapshot *snapshot=[super snapshotInApplication:application];
    snapshot.sourceObservationID=self.observationID;snapshot.navigationOnly=@NO;snapshot.bodyAvailable=YES;
    return snapshot;
}
@end
static PGStepScreen *PGPWHome(void)
{
    PGStepScreen *screen=[PGSettlementHome new];screen.source=@"snapshot";screen.usePoints=YES;
    screen.hierarchyInspected=YES;screen.activity=@"Generic.Host";screen.screenSize=CGSizeMake(390,844);
    screen.pixelSize=screen.screenSize;screen.fingerprint=707;
    screen.nodes=@[PGImageNode(@"Button",@"other.entry",@"Other destination",(PGElementRect){180,240,160,44})];
    [PGElementNode assignPaths:screen.nodes parentPath:@""];return screen;
}

static NSString *PGPWEnd(PGOverlayGate *gate)
{return [gate respondsToSelector:NSSelectorFromString(@"paywallExitEndReason")] ? [gate valueForKey:@"paywallExitEndReason"] : nil;}
static NSDictionary *PGPWFields(PGOverlayGate *gate)
{return [gate respondsToSelector:NSSelectorFromString(@"paywallExitFields")] ? [gate valueForKey:@"paywallExitFields"] : @{};}
static PGStepScreen *PGPWFrame(void)
{
    return PGImageFrame(@[PGImageNode(@"StaticText",@"",@"Premium subscription",(PGElementRect){40,150,300,60}),
        PGImageNode(@"Button",@"close",@"Cancel",(PGElementRect){330,40,44,44}),
        PGImageNode(@"Button",@"subscribe",@"Subscribe $9.99 per month",(PGElementRect){20,700,350,50})]);
}

static NSDictionary *PGPWRunner(NSString *mode, PGSettlementLog *events, NSArray *recorded)
{
    PGImageConfig *config=[PGImageConfig new];config.skipRestart=[mode isEqual:@"restart_disabled"];
    PGImageGate *imageGate=[PGImageGate new];imageGate.eventLog=events;imageGate.allowsRestart=!config.skipRestart;
    PGOverlayGate *overlayGate=[mode isEqual:@"missing_feedback"] ? [PGSettlementNoFeedbackGate new] : [PGOverlayGate new];
    overlayGate.eventLog=events;overlayGate.allowsRestart=!config.skipRestart;
    PGOutsideGate *outsideGate=[PGOutsideGate new];
    PGTransitionGate *transitionGate=[[PGTransitionGate alloc] initWithClock:^NSTimeInterval {return events.clock;}];
    PGExecutionPolicy *execution=[[PGExecutionPolicy alloc] initWithAllowsRestart:!config.skipRestart && ![mode isEqual:@"restart_denied"]];
    PGAppWatch *appWatch=[[PGAppWatch alloc] initWithPolicy:execution];appWatch.eventLog=events;
    PGStartupGate *startup=[PGStartupGate new];PGModel *model=[PGModel new];
    PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:events];
    PGRecoveryProbe *recoveryProbe=[[PGRecoveryProbe alloc] initWithLog:events];
    PGExploreScore *score=[PGExploreScore new];
    PGCoverage *coverage=nil;PGAppletSession *applet=nil;PGStepShots *shots=nil;PGCaseSchedule *cases=nil;
    PGSession *session=[PGSession new];session.bundleID=@"generic.host";session.throttleMilliseconds=0;
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    NSInteger actionTimeoutMillis=8000,elapsedMillis=0;NSString *endReason=@"duration";
    NSUInteger ordinary=0,step=0;BOOL afterFinal=NO;NSUInteger following=0,homeSamples=0;
    NSDate *sentinel=[NSDate dateWithTimeIntervalSinceNow:-180];[appWatch setValue:sentinel forKey:@"lastExplore"];
    for(step=0;step<64;step++)
    {
        [execution beginStep];[overlayGate beginStep];[feedback beginStep];
        PGStepScreen *screens=PGPWFrame();
        screens.observationID=[NSString stringWithFormat:@"generic-%lu",(unsigned long)step];screens.captureStartedAt=100+step;
        if([mode isEqual:@"recorded"])
        {
            PGImageCheck(step<recorded.count,@"Original continuous window must conclude before its saved observations run out");
            NSError *error=nil;screens=[PGObservationTrace screenFromFrame:recorded[step][@"frame"] error:&error];
            PGImageCheck(screens && !error,@"Whole recorded frame must decode without reconstruction");
        }
        events.clock=screens.captureStartedAt+.1;
        // The response environment reacts to issued commands in the existing
        // event stream, not to a newly added production property. The exact
        // same response therefore runs against pre-fix and candidate sources.
        BOOL finalIssued=NO;
        for(NSDictionary *event in events.rows.reverseObjectEnumerator)
            if([event[@"event_type"] isEqual:@"paywall_exit"] &&
               ([event[@"phase"] isEqual:@"restart_requested"] || [event[@"basis"] isEqual:@"restart_disabled"]))
            {finalIssued=YES;break;}
        if(finalIssued) {afterFinal=YES;following++;}
        if([mode isEqual:@"normal"]) screens=PGPWHome();
        if(([mode isEqual:@"close_success"] && step>=1) || ([mode isEqual:@"back_success"] && step>=2)) screens=PGPWHome();
        if(afterFinal && ([mode isEqual:@"successful_exit"] || [mode isEqual:@"exit_reentry"]) && homeSamples<2)
        {screens=PGPWHome();homeSamples++;}
        if(afterFinal && [mode isEqual:@"single_business"] && following==1) screens=PGPWHome();
        if(afterFinal && [mode isEqual:@"late_departure"] && following>=2) screens=PGPWHome();
        if(afterFinal && [mode isEqual:@"duplicate_business"]) screens=PGPWHome();
        // All generated scenarios carry independent source observations; the
        // recorded case retains the original IDs, capture times and geometry.
        if(![mode isEqual:@"recorded"])
        {screens.observationID=[NSString stringWithFormat:@"generic-%lu",(unsigned long)step];screens.captureStartedAt=100+step;}
        if(afterFinal)
        {
            if([mode isEqual:@"duplicate"]) {screens.observationID=@"same";screens.captureStartedAt=103;}
            if([mode isEqual:@"duplicate_business"]) {screens.observationID=@"same-business";screens.captureStartedAt=103;}
            if([mode isEqual:@"stale"]) screens.captureStartedAt=1;
            if([mode isEqual:@"missing_metadata"]) {screens.observationID=nil;screens.captureStartedAt=0;}
            if([mode isEqual:@"fast_captures"]) screens.captureStartedAt=102.2+following*.001;
            if([mode isEqual:@"blank"] || [mode isEqual:@"unread"] || ([mode isEqual:@"unknown_interrupt"] && following==2))
            {screens.fingerprint=0;screens.hierarchyUnread=YES;screens.nodes=@[];}
            if([mode isEqual:@"uninspected"]) screens.hierarchyInspected=NO;
            if([mode isEqual:@"unavailable_source"])
                screens.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"rect":@1}}];
            if([mode isEqual:@"unavailable_process"])
            {app.state=XCUIApplicationStateRunningBackground;[appWatch setValue:[NSDate dateWithTimeIntervalSinceNow:-4] forKey:@"leftSince"];}
            if([mode isEqual:@"unavailable_store"]) screens.activity=@"ProductPageExtension.Generic";
            BOOL staleAfterAd=[mode isEqual:@"stale_absence_after_ad"] || [mode isEqual:@"stale_absence_after_unread_ad"];
            if([mode isEqual:@"ad_after_restart"] || (staleAfterAd && following==1))
            {
                screens=PGImageFrame(@[PGImageNode(@"StaticText",@"",@"Close Advertisement",(PGElementRect){0,0,390,844}),
                    PGImageNode(@"Button",@"",@"Install",(PGElementRect){20,700,350,50})]);
                screens.nodes[0].clickable=NO;screens.nodes[0].interactive=NO;
                screens.observationID=[NSString stringWithFormat:@"ad-%lu",(unsigned long)step];screens.captureStartedAt=110+step;
                if([mode isEqual:@"stale_absence_after_unread_ad"]) screens.hierarchyInspected=NO;
            }
            if(staleAfterAd && following>=2)
            {screens=PGPWHome();screens.observationID=[NSString stringWithFormat:@"stale-home-%lu",(unsigned long)step];screens.captureStartedAt=101+following;}
            BOOL staleAfterUnavailable=[mode isEqual:@"stale_absence_after_invalid_source"] || [mode isEqual:@"stale_absence_after_store"];
            if(staleAfterUnavailable && following==1)
            {
                screens.captureStartedAt=110+step;
                if([mode isEqual:@"stale_absence_after_invalid_source"])
                    screens.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"rect":@1}}];
                else screens.activity=@"ProductPageExtension.Generic";
            }
            if(staleAfterUnavailable && following>=2)
            {screens=PGPWHome();screens.observationID=[NSString stringWithFormat:@"stale-home-%lu",(unsigned long)step];screens.captureStartedAt=101+following;}
        }
        #include "runner-process.inc"
        BOOL stubAlive=YES;
        #include "runner-admission.inc"
        #include "runner-cover.inc"
        #include "runner-store.inc"
        if([mode isEqual:@"watchdog"] && step>0)
        {
            [appWatch setValue:[NSDate dateWithTimeIntervalSinceNow:-180] forKey:@"lastExplore"];
            #include "runner-watchdog.inc"
        }
        if([mode isEqual:@"close_failure"] && step==0) PGTestInjectionFailures=1;
        if([mode isEqual:@"back_failure"] && step==1) PGTestInjectionFailures=1;
        if([mode isEqual:@"terminate_failure"]) PGTestLifecycleFailure=@"terminate";
        if([mode isEqual:@"launch_failure"]) PGTestLifecycleFailure=@"launch";
        #include "runner-image.inc"
        ordinary++;
        if([@[@"normal",@"successful_exit",@"late_departure",@"close_success",@"back_success"] containsObject:mode]) break;
    }
    #include "runner-end.inc"
    [events recordEventType:@"task_end" fields:endFields];
    [feedback interrupt];[feedback finishStep];[recoveryProbe finish];
    BOOL departed=[@[@"normal",@"successful_exit",@"late_departure",@"close_success",@"back_success"] containsObject:mode];
    BOOL uncertain=[@[@"duplicate",@"duplicate_business",@"stale",@"missing_metadata",@"fast_captures",@"blank",@"unread",@"uninspected",
        @"unavailable_source",@"unavailable_process",@"unavailable_store",@"launch_failure",@"ad_after_restart",@"stale_absence_after_ad",@"stale_absence_after_unread_ad",@"stale_absence_after_invalid_source",@"stale_absence_after_store"] containsObject:mode];
    NSString *expected=departed ? @"duration" : uncertain ? @"paywall_exit_unverified" : @"paywall_exit_exhausted";
    PGImageCheck([endReason isEqual:expected],[@"Runner must preserve explicit terminal meaning: " stringByAppendingString:expected]);
    PGImageCheck(step<20,@"Unresolved paywall must not consume an entire task in WAIT");
    PGImageCheck(ordinary==(departed || [mode isEqual:@"exit_reentry"] ? 1 : 0),@"Only two fresh ordinary frames may release protection");
    NSInteger episodes=[mode isEqual:@"exit_reentry"]?2:1;
    PGImageCheck(PGTestTerminateCount<=episodes && PGTestLaunchCount<=episodes,@"Watchdog or unknown frames must not replenish restarts");
    if([@[@"restart_disabled",@"restart_denied",@"normal",@"close_success",@"back_success"] containsObject:mode])
        PGImageCheck(PGTestTerminateCount==0 && PGTestLaunchCount==0,@"Disabled/denied/unneeded restart must not reach transport");
    else PGImageCheck(PGTestTerminateCount==episodes,@"Exactly the allowed dedicated restart must be attempted per continuous visit");
    if(!departed && ![mode isEqual:@"exit_reentry"] && ![mode isEqual:@"watchdog"])
        PGImageCheck([[appWatch valueForKey:@"lastExplore"] isEqual:sentinel],@"Protected waits and actions must not masquerade as ordinary exploration heartbeat");
    NSUInteger terminal=0;
    NSUInteger adEvents=0;
    for(NSDictionary *r in events.rows)
    {
        if([r[@"event_type"] isEqual:@"ad_exit"]) adEvents++;
        if([r[@"event_type"] isEqual:expected]) terminal++;
        if([r[@"event_type"] isEqual:@"action_end"])
        {PGImageCheck(![r[@"scene"] isEqual:@"ordinary"],@"No protected input may acquire ordinary authority");
         PGImageCheck([r[@"action"][@"target"] rangeOfString:@"Subscribe"].location==NSNotFound,@"Purchase content must never be injected");}
        if([r[@"event_type"] isEqual:@"app_restart"] && [r[@"phase"] isEqual:@"attempt"])
            PGImageCheck([r[@"source"] isEqual:@"paywall_exit"],@"All lifecycle attempts must retain dedicated paywall source");
    }
    PGImageCheck(terminal==(departed?0:1),@"Terminal event must be emitted once, never for each exhausted WAIT");
    if([mode isEqual:@"ad_after_restart"] || [mode isEqual:@"stale_absence_after_ad"] || [mode isEqual:@"stale_absence_after_unread_ad"])
        PGImageCheck(adEvents>0,@"Interrupting scene must actually reach the production advertisement gate");
    PGImageCheck([endFields[@"result"] isEqual:departed?@"finished":expected],@"task_end must distinguish blocked/unverified from duration completion");
    return @{@"steps":@(step+1),@"ordinary_fallthrough":@(ordinary),@"terminate_calls":@(PGTestTerminateCount),
        @"launch_calls":@(PGTestLaunchCount),@"end_fields":endFields,@"settlement":PGPWFields(overlayGate)};
}

static NSArray *PGPaywallExhaustionScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_PAYWALL_EXHAUSTION_FIXTURE"];
    NSDictionary *fixture=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL];
    NSMutableArray *rows=[NSMutableArray new];
    for(NSString *mode in @[@"recorded",@"persistent",@"normal",@"successful_exit",@"exit_reentry",@"single_business",
        @"close_success",@"back_success",@"late_departure",@"duplicate_business",@"unknown_interrupt",@"missing_feedback",
        @"ad_after_restart",@"stale_absence_after_ad",@"stale_absence_after_unread_ad",
        @"stale_absence_after_invalid_source",@"stale_absence_after_store",
        @"duplicate",@"stale",@"missing_metadata",@"fast_captures",@"blank",@"unread",@"uninspected",
        @"unavailable_source",@"unavailable_process",@"unavailable_store",@"watchdog",@"restart_disabled",@"restart_denied",
        @"terminate_failure",@"launch_failure",@"close_failure",@"back_failure"])
    {
        PGResetTestTransport();PGHostStepSnapshotNodes=nil;
        NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGSettlementLog *events=[[PGSettlementLog alloc] initWithDirectory:directory];
        NSMutableDictionary *row=[@{@"name":[@"runner_paywall_" stringByAppendingString:mode]} mutableCopy];
        @try {PGImageCheck([fixture[@"version"] isEqual:@1],@"Original complete gate inputs are required");
            row[@"facts"]=PGPWRunner(mode,events,fixture[@"frames"]);row[@"passed"]=@YES;}
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        row[@"events"]=events.rows ?: @[];[rows addObject:row];
        [events finish];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    return rows;
}
