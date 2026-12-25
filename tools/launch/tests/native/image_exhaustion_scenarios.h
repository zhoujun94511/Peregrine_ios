#pragma once
#import "PGExploreScore.h"
#import "PGCoverage.h"
#import "PGStepShots.h"
#import "PGRecoveryProbe.h"
#import "PGTransitionGate.h"
#import "PGAppletSession.h"
#import "PGObservationAdmission.h"
#import "PGTreeIntegrity.h"
#import "PGImageGate.h"
#import "PGOutsideGate.h"
#import "PGAppWatch.h"
// PGAlertGate.h needs XCTest, which this host harness does not have; the runner alert branch only
// uses these two class methods, so declare just them (implemented by the real PGAlertGate.m or a stub).
#ifndef PG_ALERT_GATE_HEADER_IMPORTED
@interface PGAlertGate : NSObject
+ (NSUInteger)consecutiveAppQueryFailures;
+ (void)resetHoldState;
@end
// Host stub: the whitebox scenarios drive AX-unavailable via the `alertHandled` flag, not the real gate.
@implementation PGAlertGate
+ (NSUInteger)consecutiveAppQueryFailures { return 0; }
+ (void)resetHoldState {}
@end
#endif
#import "PGStartupGate.h"
#import "PGOperatePlayer.h"
#import "PGExplorationFeedback.h"
#import "PGModel.h"

static void PGImageCheck(BOOL ok, NSString *reason)
{ if(!ok) @throw [NSException exceptionWithName:@"ImageExhaustionScenario" reason:reason userInfo:nil]; }
static PGElementNode *PGImageNode(NSString *type, NSString *identifier, NSString *label, PGElementRect rect)
{
    PGElementNode *n=[PGElementNode new];n.type=type;n.identifier=identifier;n.label=label;n.value=@"";
    n.controller=@"";n.rect=rect;n.visible=YES;n.enabled=@YES;n.clickable=YES;n.interactive=YES;n.children=@[];return n;
}
static PGStepScreen *PGImageFrame(NSArray *nodes)
{
    PGStepScreen *s=[PGStepScreen new];s.source=@"snapshot";s.usePoints=YES;s.hierarchyInspected=YES;
    s.activity=@"Generic.Host";s.screenSize=CGSizeMake(390,844);s.pixelSize=s.screenSize;s.fingerprint=202;
    s.nodes=nodes;[PGElementNode assignPaths:nodes parentPath:@""];return s;
}
static PGStepScreen *PGImagePreview(void)
{
    return PGImageFrame(@[PGImageNode(@"Image",@"",@"",(PGElementRect){0,286,390,300}),
        PGImageNode(@"Button",@"preview.close",@"Close",(PGElementRect){5,40,44,44}),
        PGImageNode(@"StaticText",@"",@"3 / 20",(PGElementRect){170,780,70,30}),
        PGImageNode(@"Button",@"",@"Share",(PGElementRect){330,780,44,44})]);
}
static PGStepScreen *PGImageHome(void)
{
    return PGImageFrame(@[PGImageNode(@"Button",@"other.entry",@"Other destination",(PGElementRect){180,240,160,44})]);
}

static void PGImageConfigure(PGImageGate *gate, BOOL allows)
{
    // Same behavioral baseline can run without a newly introduced API.
    if([gate respondsToSelector:NSSelectorFromString(@"setAllowsRestart:")]) [gate setValue:@(allows) forKey:@"allowsRestart"];
}
static BOOL PGImageFlag(PGImageGate *gate, NSString *name)
{ return [gate respondsToSelector:NSSelectorFromString(name)] && [[gate valueForKey:name] boolValue]; }

// Included after the existing host observation/transport helpers. Only the
// selected Runner branches are compiled, not the full XCTest run lifecycle.
@interface PGImageLog : PGEventLog
@property NSMutableArray *rows;
@end
@implementation PGImageLog
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if(!self.rows) self.rows=[NSMutableArray new];
    NSMutableDictionary *row=[fields mutableCopy] ?: [NSMutableDictionary new];row[@"event_type"]=type;[self.rows addObject:row];
}
@end
@interface PGImageConfig : NSObject
@property BOOL skipRestart;
@end
@implementation PGImageConfig
@end
#if __has_include("runner-image.inc")
// Only the independent driver supplies these exact source fragments. Common
// registration can include this header and run the Gate cases without claiming
// Runner coverage; test_image_exhaustion.py runs both sets explicitly.
static NSString *PGAppStateName(XCUIApplicationState state) { return state==XCUIApplicationStateRunningForeground ? @"running" : @"unknown"; }
#include "runner-return.inc"
#include "runner-outside-score.inc"

static NSDictionary *PGImageRunner(NSString *mode, PGImageLog *events)
{
    BOOL allows=![mode isEqual:@"restart_disabled"];
    PGImageConfig *config=[PGImageConfig new];config.skipRestart=!allows;
    PGImageGate *imageGate=[PGImageGate new];imageGate.eventLog=events;PGImageConfigure(imageGate,allows);
    PGOverlayGate *overlayGate=[PGOverlayGate new];overlayGate.eventLog=events;overlayGate.allowsRestart=allows;
    PGOutsideGate *outsideGate=[PGOutsideGate new];
    PGTransitionGate *transitionGate=[PGTransitionGate new];
    PGExecutionPolicy *execution=[[PGExecutionPolicy alloc] initWithAllowsRestart:![mode isEqual:@"restart_denied"] && allows];
    PGAppWatch *appWatch=[[PGAppWatch alloc] initWithPolicy:execution];appWatch.eventLog=events;
    if([mode isEqual:@"appwatch_debt"]) [appWatch setValue:@2 forKey:@"foreignScreens"];
    PGStartupGate *startup=[PGStartupGate new];
    PGModel *model=[PGModel new];
    PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:events];
    PGRecoveryProbe *recoveryProbe=[[PGRecoveryProbe alloc] initWithLog:events];
    PGExploreScore *score=[PGExploreScore new];
    PGCoverage *coverage=nil;PGAppletSession *applet=nil;PGStepShots *shots=nil;PGCaseSchedule *cases=nil;
    PGSession *session=[PGSession new];session.bundleID=@"generic.host";session.throttleMilliseconds=0;
    XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
    NSInteger actionTimeoutMillis=8000,elapsedMillis=0;
    NSString *endReason=@"duration";
    NSUInteger ordinary=0,step=0;
    NSDate *sentinel=[NSDate dateWithTimeIntervalSinceNow:-1];[appWatch setValue:sentinel forKey:@"lastExplore"];
    for(step=0;step<256;step++)
    {
        [execution beginStep];[overlayGate beginStep];[feedback beginStep];
        PGStepScreen *screens=PGImagePreview();screens.fingerprint=step+1;
        if([mode isEqual:@"exit_reentry"] && (step==4 || step==5)) screens=PGImageHome();
        if([mode isEqual:@"foreground_process"] || [mode isEqual:@"unavailable_process"])
        {
            if(step==1 || ([mode isEqual:@"unavailable_process"] && step>0))
            {
                app.state=XCUIApplicationStateRunningBackground;
                [appWatch setValue:[NSDate dateWithTimeIntervalSinceNow:-4] forKey:@"leftSince"];
                [appWatch setValue:@2 forKey:@"misses"];
            }
        }
        if([mode isEqual:@"foreground_lost"] && step==1)
            [appWatch setValue:[NSDate dateWithTimeIntervalSinceNow:-4] forKey:@"leftSince"];
        BOOL alertHandled = ([mode isEqual:@"unavailable_alert"] && step > 0);
        #include "runner-alert.inc"
        #include "runner-process.inc"
        if([mode isEqual:@"pixels"]) {screens.usePoints=NO;screens.pixelSize=CGSizeMake(1170,2532);}
        if([mode isEqual:@"unread_after_restart"] && step>=4) {screens.fingerprint=0;screens.hierarchyUnread=YES;screens.nodes=@[];}
        BOOL stubAlive=YES;
        if(([mode isEqual:@"unavailable_cover"] || [mode isEqual:@"unavailable_cover_uninspected"]) && step>0)
        {
            stubAlive=NO;screens.nodes=@[];screens.fingerprint=0;
            screens.hierarchyUnread=[mode isEqual:@"unavailable_cover"];
            screens.hierarchyInspected=NO;
            [appWatch setValue:[NSDate date] forKey:@"coveredSince"];
        }
        if([mode isEqual:@"unavailable_source"] && step>0)
        {
            screens.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",
                @"rejected_subtrees":@1,@"reasons":@{@"rect":@1}}];
            PGImageCheck(screens.treeIntegrity!=nil && !screens.treeIntegrity.isValid,@"Source-rejection fixture must actually be invalid");
        }
        #include "runner-admission.inc"
        #include "runner-cover.inc"
        if([mode isEqual:@"unavailable_store"] && step>0) screens.activity=@"ProductPageExtension.Generic";
        #include "runner-store.inc"
        if([mode isEqual:@"long_duration"] && step>0)
        {
            // Advancing the watch's observation time, without blocking sleeps.
            [appWatch setValue:[NSDate dateWithTimeIntervalSinceNow:-180] forKey:@"lastExplore"];
            #include "runner-watchdog.inc"
        }
        if([mode isEqual:@"terminate_failure"]) PGTestLifecycleFailure=@"terminate";
        if([mode isEqual:@"launch_failure"]) PGTestLifecycleFailure=@"launch";
        if([mode isEqual:@"close_failure"] && step==0) PGTestInjectionFailures=1;
        if([mode isEqual:@"back_failure"] && step==1) PGTestInjectionFailures=1;
        if([mode isEqual:@"foreground_lost"] && step==0) app.state=XCUIApplicationStateRunningBackground;
        #include "runner-image.inc"
        ordinary++;
    }
    #include "runner-end.inc"
    [events recordEventType:@"task_end" fields:endFields];
    [feedback interrupt];[feedback finishStep];[recoveryProbe finish];
    [events recordEventType:@"whitebox_image_observation" fields:@{@"steps":@(step+1),@"ordinary_fallthrough":@(ordinary),
        @"terminate_calls":@(PGTestTerminateCount),@"launch_calls":@(PGTestLaunchCount),@"end_fields":endFields}];
    PGImageCheck(ordinary==0 || ([mode isEqual:@"exit_reentry"] && ordinary==1),@"Only confirmed business return may reach ordinary exploration");
    PGImageCheck([endReason isEqual:@"image_preview_exhausted"] && step<16,
        @"Persistent preview must terminate with image_preview_exhausted within finite dedicated budget");
    NSInteger episodes=[mode isEqual:@"exit_reentry"] ? 2 : 1;
    PGImageCheck(PGTestTerminateCount<=episodes && PGTestLaunchCount<=episodes,@"Unresolved preview cannot cause unbounded restarts");
    if([mode isEqual:@"restart_disabled"] || [mode isEqual:@"restart_denied"] || [mode hasPrefix:@"unavailable_"])
        PGImageCheck(PGTestTerminateCount==0 && PGTestLaunchCount==0,@"Disabled or denied restart cannot reach lifecycle transport");
    else PGImageCheck(PGTestTerminateCount==episodes,@"Each allowed persistent preview receives exactly one dedicated restart attempt");
    if([mode isEqual:@"foreground_lost"]) PGImageCheck(PGTestTapCount==1,@"Foreground race must deny the first tap; later foreground BACK alone is injected");
    if(![mode isEqual:@"long_duration"] && ![mode isEqual:@"exit_reentry"])
        PGImageCheck([[appWatch valueForKey:@"lastExplore"] isEqual:sentinel],@"Protected actions/holds must not refresh exploration heartbeat");
    PGImageCheck([endFields[@"result"] isEqual:@"image_preview_exhausted"],@"task_end result must retain dedicated exhausted status");
    NSUInteger terminal=0,restarts=0;
    for(NSDictionary *r in events.rows)
    {
        if([r[@"event_type"] isEqual:@"image_preview_exhausted"]) terminal++;
        if([r[@"event_type"] isEqual:@"app_restart"] && [r[@"phase"] isEqual:@"attempt"])
        { restarts++;PGImageCheck([r[@"source"] isEqual:@"image_preview_exhaustion"],@"Restart must carry dedicated source, never explore_idle"); }
    }
    PGImageCheck(terminal==1 && restarts==PGTestTerminateCount,@"Terminal event and actual restart accounting must be distinct and complete");
    return @{@"steps":@(step+1),@"ordinary_fallthrough":@(ordinary),@"terminate_calls":@(PGTestTerminateCount),
        @"launch_calls":@(PGTestLaunchCount),@"tap_calls":@(PGTestTapCount),@"end_fields":endFields};
}
#endif

static NSArray<NSDictionary *> *PGImageExhaustionScenarios(void)
{
    NSMutableArray *rows=[NSMutableArray new];
#if __has_include("runner-image.inc")
    for(NSString *mode in @[@"persistent",@"long_duration",@"restart_disabled",@"restart_denied",@"terminate_failure",
        @"launch_failure",@"close_failure",@"back_failure",@"foreground_lost",@"foreground_process",@"appwatch_debt",@"exit_reentry",@"pixels",@"unread_after_restart",
        @"unavailable_alert",@"unavailable_process",@"unavailable_cover",@"unavailable_cover_uninspected",@"unavailable_source",@"unavailable_store"])
    {
        PGResetTestTransport();
        NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGImageLog *log=[[PGImageLog alloc] initWithDirectory:directory];
        @try { NSDictionary *facts=PGImageRunner(mode,log);
            [rows addObject:@{@"name":[@"runner_image_" stringByAppendingString:mode],@"passed":@YES,@"facts":facts,@"events":log.rows ?: @[]}]; }
        @catch(NSException *e) { [rows addObject:@{@"name":[@"runner_image_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: e.name,@"events":log.rows ?: @[]}]; }
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
#endif
    for(NSString *mode in @[@"genuine_exit_reentry",@"single_business_frame",@"blank_after_preview",@"ad_priority",@"paywall_priority",@"sealed_permit"])
    {
        PGResetTestTransport();
        @try {
            PGImageGate *image=[PGImageGate new];PGImageConfigure(image,YES);
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGStepScreen *preview=PGImagePreview();
            if([mode hasSuffix:@"priority"])
            {
                PGOverlayGate *overlay=[PGOverlayGate new];
                NSArray *extra=[mode isEqual:@"ad_priority"] ? @[
                    PGImageNode(@"Button",@"",@"Install",(PGElementRect){40,650,300,50}),PGImageNode(@"Button",@"",@"Skip ad",(PGElementRect){300,60,70,40})] : @[
                    PGImageNode(@"Button",@"",@"Subscribe $9.99",(PGElementRect){40,650,300,50}),PGImageNode(@"Button",@"",@"Back",(PGElementRect){10,60,40,40})];
                preview.nodes=[preview.nodes arrayByAddingObjectsFromArray:extra];
                for(NSUInteger i=0;i<8;i++)
                {
                    [overlay beginStep];PGOverlayDecision *d=[overlay decisionForScreen:preview application:app];
                    PGImageCheck(d.action!=PGOverlayActionNone && ![d.outcomeScene isEqual:@"image_preview"],@"Ad/paywall must precede ImageGate");
                    PGImageCheck(!PGImageFlag(image,@"protectingPreview"),@"Higher priority gate must not consume the image episode");
                }
            }
            else if([mode isEqual:@"sealed_permit"])
            {
                PGOverlayDecision *d=nil;for(NSUInteger i=0;i<4;i++) d=[image decisionForScreen:preview application:app];
                PGImageCheck([d.operate.act isEqual:@"RESTART"],@"Fourth preview observation requests dedicated restart");
                PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:YES];[policy observeDecision:d scene:@"image"];
                PGImageCheck([policy denialForOperate:d.operate nodes:preview.nodes foreground:YES resolveElement:NO]==nil,@"Unchanged dedicated action receives a permit");
                PGOperate *other=[PGOperate clickOnNode:preview.nodes.lastObject];
                PGImageCheck([policy denialForOperate:other nodes:preview.nodes foreground:YES resolveElement:NO]!=nil,@"Preview content cannot use the dedicated permit");
                PGImageCheck([policy denialForOperate:d.operate nodes:preview.nodes foreground:YES resolveElement:YES]!=nil,@"Dedicated permit cannot enable element resolution");
                d.operate.act=@"BACK";
                PGImageCheck([policy denialForOperate:d.operate nodes:preview.nodes foreground:YES resolveElement:NO]!=nil,@"Mutation revokes sealed permit");
            }
            else
            {
                for(NSUInteger i=0;i<5;i++) [image decisionForScreen:preview application:app];
                if([mode isEqual:@"genuine_exit_reentry"])
                {
                    PGOverlayDecision *first=[image decisionForScreen:PGImageHome() application:app];
                    PGImageCheck(first.action!=PGOverlayActionNone,@"Single business return cannot release protection");
                    PGOverlayDecision *second=[image decisionForScreen:PGImageHome() application:app];
                    PGImageCheck(second.action==PGOverlayActionNone && !PGImageFlag(image,@"exhausted"),@"Confirmed business exit resets episode");
                    PGOverlayDecision *again=[image decisionForScreen:preview application:app];
                    PGImageCheck([again.operate.act isEqual:@"CLICK"] && !PGImageFlag(image,@"exhausted"),@"A real exit permits new preview close ladder");
                }
                else
                {
                    PGStepScreen *gap=PGImageHome();
                    if([mode isEqual:@"blank_after_preview"]) {gap.nodes=@[];gap.fingerprint=0;}
                    [image decisionForScreen:gap application:app];
                    PGOverlayDecision *again=[image decisionForScreen:preview application:app];
                    PGImageCheck(again.action!=PGOverlayActionNone && PGImageFlag(image,@"exhausted"),@"Blank or one business frame cannot rearm exhausted preview");
                }
            }
            [rows addObject:@{@"name":[@"gate_image_" stringByAppendingString:mode],@"passed":@YES}];
        }
        @catch(NSException *e) { [rows addObject:@{@"name":[@"gate_image_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason ?: e.name}]; }
    }
    return rows;
}
