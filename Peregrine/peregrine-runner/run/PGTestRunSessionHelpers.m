#import "PGTestRunSessionHelpers.h"
#import "PGEnvironment.h"
#import "PGSession.h"
#import "PGAppWatch.h"
#import "PGCommandServer.h"
#import "PGEventLog.h"
#import "PGStubWatch.h"
#import "PGStubClient.h"
#import "PGExplorationFeedback.h"
#import "PGStepScreen.h"
#import "PGStartupGate.h"
#import "PGOverlayGate.h"
#import "PGImageGate.h"
#import "PGExploreScore.h"
#include <math.h>

NSString *PGAppStateName(XCUIApplicationState state)
{
    switch(state)
    {
        case XCUIApplicationStateNotRunning: return @"not_running";
        case XCUIApplicationStateRunningBackgroundSuspended: return @"background_suspended";
        case XCUIApplicationStateRunningBackground: return @"background";
        case XCUIApplicationStateRunningForeground: return @"running";
        default: return @"unknown";
    }
}

NSArray<NSString *> *PGInputTexts(NSDictionary *environment)
{
    NSString *path = [PGEnvironment stringForKey:@"PEREGRINE_STRINGS" inEnvironment:environment];
    NSString *text = path.length > 0 ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for(NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
    {
        if(line.length > 0)
        {
            [lines addObject:line];
        }
    }
    return lines.count > 0 ? lines : @[@"peregrine", @"1", @"test"];
}

NSInteger PGActionTimeoutMillis(NSDictionary *environment)
{
    id value = environment[@"ACTION_TIMEOUT_MS"];
    NSInteger millis = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
    return millis > 0 ? millis : 8000;
}

NSInteger PGShotsLimit(NSDictionary *environment)
{
    id value = environment[@"PEREGRINE_SHOTS_LIMIT"];
    NSInteger limit = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
    return limit > 0 ? limit : 500;
}

NSTimeInterval PGIdleWaitSeconds(NSDictionary *environment, NSString *key, NSTimeInterval fallback)
{
    NSString *raw = [PGEnvironment stringForKey:key inEnvironment:environment];
    if(raw.length == 0) return fallback;
    NSString *lower = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if([lower isEqual:@"0"] || [lower isEqual:@"off"] || [lower isEqual:@"false"] || [lower isEqual:@"none"]) return 0;
    NSScanner *scanner = [NSScanner scannerWithString:lower];
    double seconds = 0;
    if([scanner scanDouble:&seconds] && scanner.isAtEnd && isfinite(seconds) && seconds >= 0.1 && seconds <= 5.0)
        return seconds;
    return 0;
}

void PGReturnToApp(PGAppWatch *appWatch, XCUIApplication *app, PGEventLog *events, PGStartupGate *startup, BOOL allowsRestart)
{
    [appWatch returnFromForeignScreen:app allowsRestart:allowsRestart];
    if(appWatch.lastRecovery == PGAppWatchRecoveryRestart) [startup noteLaunch];
    NSString *kind = appWatch.lastRecovery == PGAppWatchRecoveryRestart ? @"foreign_screen_restart" : @"foreign_screen_activate";
    NSLog(@"return app to foreground %@ %ld", kind, (long)appWatch.lastAttempt);
    [events recordEventType:@"app_state_changed" fields:@{
        @"app_state": PGAppStateName(app.state),
        @"result": kind
    }];
}

NSString *PGImageExhaustionEndReason(PGEventLog *events, BOOL allowsRestart)
{
    NSString *reason = @"image_preview_exhausted";
    [events recordEventType:@"image_preview_exhausted" fields:@{
        @"reason":@"dedicated_recovery_budget_exhausted", @"end_reason":reason,
        @"allows_restart":@(allowsRestart), @"scene":@"image_preview"}];
    return reason;
}

NSString *PGPaywallExhaustionEndReason(PGOverlayGate *gate, PGEventLog *events)
{
    NSString *reason=gate.paywallExitEndReason;
    if(!reason.length) return nil;
    NSMutableDictionary *fields=[gate.paywallExitFields mutableCopy];
    fields[@"phase"]=@"finished";
    fields[@"allows_restart"]=@(gate.allowsRestart);
    fields[@"end_reason"]=reason;
    fields[@"reason"]=[reason isEqual:@"paywall_exit_exhausted"] ? @"protected_page_persists" :
        (fields[@"settlement_end_basis"] ?: @"exit_not_verified_within_observation_budget");
    fields[@"scene"]=[reason isEqual:@"paywall_exit_exhausted"] ? @"paywall" : @"unknown";
    [events recordEventType:reason fields:fields];
    return reason;
}

NSString *PGUnavailableObservationEndReason(PGOverlayGate *overlayGate, PGImageGate *imageGate, PGStepScreen *screens, PGEventLog *events, BOOL allowsRestart)
{
    if(screens != nil)
        [overlayGate noteUnavailablePaywallScreen:screens];
    else
        [overlayGate noteUnavailablePaywallObservation];
    NSString *blocked = PGPaywallExhaustionEndReason(overlayGate, events);
    if(blocked) return blocked;
    if([imageGate noteUnavailableObservation])
        return PGImageExhaustionEndReason(events, allowsRestart);
    return nil;
}

void PGNoteOutside(PGExploreScore *score, PGStepScreen *screens, NSString *bundleID)
{
    NSString *activity = screens.activity.length > 0 ? screens.activity : @"foreground";
    [score noteSource:@"outside" activity:activity fingerprint:screens.fingerprint operate:nil bundleID:bundleID];
}

NSArray<PGElementNode *> *PGPointSpaceNodesForScreen(PGStepScreen *screens)
{
    NSArray<PGElementNode *> *nodes = screens.nodes ?: @[];
    if(screens.usePoints || nodes.count == 0 ||
       screens.pixelSize.width <= 1 || screens.pixelSize.height <= 1 ||
       screens.screenSize.width <= 1 || screens.screenSize.height <= 1)
    {
        return nodes;
    }
    CGFloat sx = screens.screenSize.width / screens.pixelSize.width;
    CGFloat sy = screens.screenSize.height / screens.pixelSize.height;
    NSMutableArray<PGElementNode *> *scaled = [NSMutableArray arrayWithCapacity:nodes.count];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        PGElementNode *copy = [PGElementNode new];
        copy.type = node.type;
        copy.rawType = node.rawType;
        copy.identifier = node.identifier;
        copy.label = node.label;
        copy.value = node.value;
        copy.controller = node.controller;
        copy.path = node.path;
        copy.visible = node.visible;
        copy.clickable = node.clickable;
        copy.interactive = node.interactive;
        copy.scrollable = node.scrollable;
        copy.sheet = node.sheet;
        copy.enabled = node.enabled;
        copy.rect = (PGElementRect){
            (NSInteger)llround(node.rect.left * sx),
            (NSInteger)llround(node.rect.top * sy),
            MAX(1, (NSInteger)llround(node.rect.width * sx)),
            MAX(1, (NSInteger)llround(node.rect.height * sy))
        };
        [scaled addObject:copy];
    }
    return scaled;
}

@implementation PGTestRunSessionHelpers

+ (void)runLoginPauseWindowWithEnvironment:(NSDictionary *)environment
                                   session:(PGSession *)session
                                  appWatch:(PGAppWatch *)appWatch
                                  commands:(PGCommandServer *)commands
                                    events:(PGEventLog *)events
{
    NSString *loginPauseRaw = [PGEnvironment stringForKey:@"PEREGRINE_LOGIN_PAUSE_SECONDS" inEnvironment:environment];
    NSTimeInterval loginPauseSeconds = loginPauseRaw.length > 0 ? MIN(180.0, MAX(0.0, loginPauseRaw.doubleValue)) : 0.0;
    if(loginPauseSeconds < 1.0) return;

    NSLog(@"login pause active %.0fs (auto-continue on timeout)", loginPauseSeconds);
    [events recordEventType:@"login_pause" fields:@{@"phase": @"start", @"budget_seconds": @(loginPauseSeconds)}];
    NSTimeInterval pauseStart = NSProcessInfo.processInfo.systemUptime;
    NSString *endKind = @"timeout";
    while(![session timeIsUp] && (NSProcessInfo.processInfo.systemUptime - pauseStart) < loginPauseSeconds)
    {
        [appWatch beat];
        if([commands takeCommandWithActs:@[@"RESUME", @"LOGIN_DONE"]] != nil)
        {
            endKind = @"resumed";
            break;
        }
        [NSThread sleepForTimeInterval:0.25];
    }
    NSTimeInterval waited = NSProcessInfo.processInfo.systemUptime - pauseStart;
    NSLog(@"login pause ended reason %@ waited %.1fs", endKind, waited);
    [events recordEventType:@"login_pause" fields:@{
        @"phase": @"end",
        @"reason": endKind,
        @"waited_seconds": @(round(waited * 10.0) / 10.0)
    }];
    [appWatch noteInApplication];
}

+ (void)captureStubNetErrorsWithWatch:(PGStubWatch *)stubWatch
                               client:(PGStubClient *)client
                             dataPort:(NSInteger)dataPort
                               events:(PGEventLog *)events
{
    if(!stubWatch.alive || dataPort <= 0) return;
    dispatch_semaphore_t netSem = dispatch_semaphore_create(0);
    NSLock *lock = [NSLock new];
    __block NSArray *netErrors = nil;
    __block NSArray *leakedVCs = nil;
    __block NSDictionary *appDiag = nil;
    __block BOOL finished = NO;
    [client fetchAppStateOnPort:dataPort completion:^(NSDictionary * _Nullable state) {
        BOOL valid = [state isKindOfClass:[NSDictionary class]];
        id rawNet = valid ? state[@"net_errors"] : nil;
        id rawLeaks = valid ? state[@"leaked_view_controllers"] : nil;
        id rawDiag = valid ? state[@"app_diagnostics"] : nil;
        [lock lock];
        if(!finished)
        {
            if([rawNet isKindOfClass:[NSArray class]] && [(NSArray *)rawNet count] > 0) netErrors = (NSArray *)rawNet;
            if([rawLeaks isKindOfClass:[NSArray class]] && [(NSArray *)rawLeaks count] > 0) leakedVCs = (NSArray *)rawLeaks;
            if([rawDiag isKindOfClass:[NSDictionary class]] && [(NSDictionary *)rawDiag count] > 0) appDiag = (NSDictionary *)rawDiag;
        }
        [lock unlock];
        dispatch_semaphore_signal(netSem);
    }];
    dispatch_semaphore_wait(netSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
    [lock lock];
    finished = YES;
    NSArray *captured = netErrors;
    NSArray *capturedLeaks = leakedVCs;
    NSDictionary *capturedDiag = appDiag;
    [lock unlock];
    if(captured.count > 0)
    {
        [events recordEventType:@"stub_net_errors" fields:@{
            @"count": @(captured.count),
            @"errors": captured
        }];
        NSLog(@"stub net_errors captured count %lu", (unsigned long)captured.count);
    }
    if(capturedLeaks.count > 0)
    {
        [events recordEventType:@"stub_leaked_vcs" fields:@{
            @"count": @(capturedLeaks.count),
            @"leaked_view_controllers": capturedLeaks
        }];
        NSLog(@"stub leaked_view_controllers captured count %lu", (unsigned long)capturedLeaks.count);
    }
    if(capturedDiag.count > 0)
    {
        [events recordEventType:@"stub_app_diagnostics" fields:@{@"diagnostics": capturedDiag}];
    }
}

+ (void)performLifecycleStressPulseWithApplication:(XCUIApplication *)app
                                          appWatch:(PGAppWatch *)appWatch
                                            events:(PGEventLog *)events
                                          feedback:(PGExplorationFeedback *)feedback
                                           screens:(PGStepScreen *)screens
{
    NSLog(@"lifecycle stress pulse: background 3s -> foreground");
    [events recordEventType:@"lifecycle_stress" fields:@{@"phase": @"background_start", @"dwell_seconds": @3.0}];
    [feedback interrupt];
    BOOL returnedFG = NO;
    NSString *failure = nil;
    @try
    {
        [appWatch beat];
        [[XCUIDevice sharedDevice] pressButton:XCUIDeviceButtonHome];
        [appWatch beat];
        for(NSInteger i = 0; i < 3; i++)
        {
            [NSThread sleepForTimeInterval:1.0];
            [appWatch beat];
        }
        [app activate];
        [appWatch beat];
        for(NSInteger i = 0; i < 12 && !returnedFG; i++)
        {
            [NSThread sleepForTimeInterval:0.25];
            returnedFG = (app.state == XCUIApplicationStateRunningForeground);
        }
    }
    @catch(NSException *exception)
    {
        failure = exception.reason ?: exception.name;
        NSLog(@"lifecycle stress pulse failed: %@", failure);
    }
    [appWatch beat];
    [screens discardTreeCache];
    NSMutableDictionary *fields = [@{
        @"phase": failure ? @"error" : @"foreground_return",
        @"dwell_seconds": @3.0,
        @"returned_foreground": @(returnedFG)
    } mutableCopy];
    if(failure) fields[@"reason"] = failure;
    [events recordEventType:@"lifecycle_stress" fields:fields];
}

@end
