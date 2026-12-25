#import "PGTestRun.h"
#import "PGObservationAdmission.h"
#import "PGTreeIntegrity.h"
#import "PGAppRestart.h"
#import "PGConfig.h"
#import "PGModel.h"
#import "PGInputGenerator.h"
#import "PGGestureMix.h"
#import "PGStubClient.h"
#import "PGStubWatch.h"
#import "PGSegmentation.h"
#import "PGCaseSchedule.h"
#import "PGCoverage.h"
#import "PGPreference.h"
#import "PGSceneQueue.h"
#import "PGCommandServer.h"
#import "PGBlockRecovery.h"
#import "PGAppletSession.h"
#import "PGSceneCallback.h"
#import "PGAppWatch.h"
#import "PGAlertGate.h"
#import "PGActionFilter.h"
#import "PGActionSafety.h"
#import "PGSceneConfigClient.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"
#import "PGSnapshotTree.h"
#import "PGExploreScore.h"
#import "PGStepScreen.h"
#import "PGScreenOCR.h"
#import "PGVisualIconDetector.h"
#import "PGVisualFingerprint.h"
#import "PGBlindGridFallback.h"
#import "PGClickCorrector.h"
#import "PGOverlayGate.h"
#import "PGImageGate.h"
#import "PGOutsideGate.h"
#import "PGEntryWallGate.h"
#import "PGKeyboardEscape.h"
#import "PGRunFiles.h"
#import "PGStepShots.h"
#import "PGPerfSampler.h"
#import "PGOperateChoice.h"
#import "PGOperatePlayer.h"
#import "PGEnvironment.h"
#import "PGExplorationFeedback.h"
#import "PGStartupGate.h"
#import "PGTransitionGate.h"
#import "PGRecoveryProbe.h"
#import "PGRecoveryLedger.h"
#import <math.h>

static NSString * PGAppStateName(XCUIApplicationState state)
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

static NSArray<NSString *> * PGInputTexts(NSDictionary *environment)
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

static NSInteger PGActionTimeoutMillis(NSDictionary *environment)
{
    id value = environment[@"ACTION_TIMEOUT_MS"];
    NSInteger millis = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
    return millis > 0 ? millis : 8000;
}

static NSInteger PGShotsLimit(NSDictionary *environment)
{
    id value = environment[@"PEREGRINE_SHOTS_LIMIT"];
    NSInteger limit = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
    return limit > 0 ? limit : 500;
}

static NSTimeInterval PGIdleWaitSeconds(NSDictionary *environment, NSString *key, NSTimeInterval fallback)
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

static void PGReturnToApp(PGAppWatch *appWatch, XCUIApplication *app, PGEventLog *events, PGStartupGate *startup, BOOL allowsRestart)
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

static NSString *PGImageExhaustionEndReason(PGEventLog *events, BOOL allowsRestart)
{
    NSString *reason = @"image_preview_exhausted";
    [events recordEventType:@"image_preview_exhausted" fields:@{
        @"reason":@"dedicated_recovery_budget_exhausted", @"end_reason":reason,
        @"allows_restart":@(allowsRestart), @"scene":@"image_preview"}];
    return reason;
}

static NSString *PGPaywallExhaustionEndReason(PGOverlayGate *gate, PGEventLog *events)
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

static NSString *PGUnavailableObservationEndReason(PGOverlayGate *overlayGate, PGImageGate *imageGate, PGStepScreen *screens, PGEventLog *events, BOOL allowsRestart)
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

static void PGNoteOutside(PGExploreScore *score, PGStepScreen *screens, NSString *bundleID)
{
    NSString *activity = screens.activity.length > 0 ? screens.activity : @"foreground";
    [score noteSource:@"outside" activity:activity fingerprint:screens.fingerprint operate:nil bundleID:bundleID];
}

static NSArray<PGElementNode *> *PGPointSpaceNodesForScreen(PGStepScreen *screens)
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

@implementation PGTestRun

+ (void)runWithEnvironment:(NSDictionary *)environment testCase:(XCTestCase *)testCase
{
    testCase.continueAfterFailure = YES;
    PGSession *session = [PGSession sessionFromEnvironment:environment];
    XCTAssertTrue(session != nil, @"Set PEREGRINE_BUNDLEID to the app under test");
    if(session == nil)
    {
        return;
    }
    PGConfig *config = [PGConfig loadedConfig];
    PGExecutionPolicy *execution = [[PGExecutionPolicy alloc] initWithAllowsRestart:!config.skipRestart];
    execution.ordinaryIdleWaitLimit = PGIdleWaitSeconds(environment, @"PEREGRINE_IDLE_WAIT_SECONDS", 2.0);
    execution.protectedIdleWaitLimit = PGIdleWaitSeconds(environment, @"PEREGRINE_PROTECTED_IDLE_WAIT_SECONDS", 2.0);
    [PGAlertGate resetHoldState];
    [PGActionFilter resetShareSheetState];
    [PGAlertGate setIdleWaitLimit:execution.protectedIdleWaitLimit];
    PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
    model.skipRestart = config.skipRestart;
    // Explicit experiment until controlled and cross-application acceptance.
    // All protected gates and execution policies remain outside this choice.
    NSString *explorationPolicy=[PGEnvironment stringForKey:@"PEREGRINE_EXPLORATION_POLICY" inEnvironment:environment];
    model.selector.primaryFrontierActions=[explorationPolicy isEqualToString:@"primary_frontier"];
    model.selector.gestures = [[PGGestureMix alloc] initWithRatios:config.gestureRatios];
    PGActionCycle *cycle = [[PGActionCycle alloc] init];
    cycle.agentKind = PGAgentKindNStepQ;
    PGSceneLimit *sceneLimit = [[PGSceneLimit alloc] init];
    [config applyToSceneLimit:sceneLimit];
    PGPreference *preference = [[PGPreference alloc] init];
    [config applyToPreference:preference];
    NSArray *scheduledCases = config.cases ?: @[];
    NSString *replayCasesJSON = [PGEnvironment stringForKey:@"PEREGRINE_REPLAY_CASES_JSON" inEnvironment:environment];
    if(replayCasesJSON.length > 0)
    {
        NSData *replayData = [replayCasesJSON dataUsingEncoding:NSUTF8StringEncoding];
        id parsedReplay = replayData.length > 0 ? [NSJSONSerialization JSONObjectWithData:replayData options:0 error:nil] : nil;
        if([parsedReplay isKindOfClass:[NSArray class]] && [(NSArray *)parsedReplay count] > 0)
        {
            scheduledCases = [(NSArray *)parsedReplay arrayByAddingObjectsFromArray:scheduledCases];
            NSLog(@"replay cases loaded count %lu", (unsigned long)[(NSArray *)parsedReplay count]);
        }
    }
    PGCaseSchedule *cases = [[PGCaseSchedule alloc] initWithCases:scheduledCases];
    PGCoverage *coverage = [[PGCoverage alloc] init];
    PGStubClient *client = [[PGStubClient alloc] init];
    PGSegmentation *segmentation = [[PGSegmentation alloc] init];
    segmentation.excludeRects = config.excludeRects;
    PGBlockRecovery *block = [[PGBlockRecovery alloc] init];
    NSString *callbackURL = config.sceneCallbackURL;
    id callbackOverride = environment[@"SCENE_CALLBACK"];
    if(callbackURL.length == 0 && [callbackOverride isKindOfClass:[NSString class]])
    {
        callbackURL = callbackOverride;
    }
    PGSceneCallback *sceneCallback = [[PGSceneCallback alloc] initWithURL:callbackURL];
    PGAppletSession *applet = [[PGAppletSession alloc] initWithSchema:config.appletSchema];
    NSString *rawSeeds = [PGEnvironment stringForKey:@"PEREGRINE_SEED_URLS" inEnvironment:environment];
    NSArray<NSURL *> *seedURLs = [PGAppletSession parseSeedURLsFromString:rawSeeds];
    if(seedURLs.count > 0)
    {
        NSString *rawInterval = [PGEnvironment stringForKey:@"PEREGRINE_SEED_INTERVAL" inEnvironment:environment];
        NSTimeInterval interval = rawInterval.length > 0 ? rawInterval.doubleValue : 90.0;
        [applet configureSeedURLs:seedURLs intervalSeconds:interval];
        NSLog(@"seed urls configured count %lu interval %.0fs", (unsigned long)seedURLs.count, interval >= 15.0 ? interval : 90.0);
    }
    NSString *sceneURL = config.sceneConfigURL;
    id sceneOverride = environment[@"SCENE_CONFIG_URL"];
    if(sceneURL.length == 0 && [sceneOverride isKindOfClass:[NSString class]])
    {
        sceneURL = sceneOverride;
    }
    NSArray *remoteScenes = sceneURL.length > 0 ? [PGSceneConfigClient scenesFromURL:sceneURL timeout:8] : nil;
    PGSceneQueue *sceneQueue = [[PGSceneQueue alloc] initWithScenes:remoteScenes != nil ? remoteScenes : config.sceneLimits];
    PGAppWatch *appWatch = [[PGAppWatch alloc] initWithPolicy:execution];
    id portValue = environment[@"PEREGRINE_COMMAND_PORT"];
    NSInteger commandPort = [portValue respondsToSelector:@selector(integerValue)] ? [portValue integerValue] : 0;
    PGCommandServer *commands = [[PGCommandServer alloc] initWithPort:commandPort];
    if(![commands start])
    {
        commandPort = 0;
    }

    NSMutableDictionary *launchEnvironment = [[PGSession launchEnvironmentFromEncoded:environment[@"PEREGRINE_LAUNCHENV"]] mutableCopy];
    if(session.dataPort > 0 && launchEnvironment[@"stubPort"] == nil)
    {
        launchEnvironment[@"stubPort"] = [NSString stringWithFormat:@"%ld", (long)session.dataPort];
    }
    [PGAlertGate installSystemMonitorOn:testCase];
    if(!config.skipHome)
    {
        [[XCUIDevice sharedDevice] pressButton:XCUIDeviceButtonHome];
    }
    XCUIApplication *app = [[XCUIApplication alloc] initWithBundleIdentifier:session.bundleID];
    BOOL perfEnabled = session.dataPort > 0 && [[PGEnvironment stringForKey:@"PEREGRINE_PERF" inEnvironment:environment] isEqualToString:@"1"];
    if(perfEnabled)
    {
        launchEnvironment[@"stubPerf"] = @"1";
    }
    app.launchEnvironment = launchEnvironment;
    [app launch];

    PGStubWatch *stubWatch = [[PGStubWatch alloc] initWithClient:client port:session.dataPort bundleID:session.bundleID];
    BOOL stubAlive = [stubWatch probeAtLaunch];
    PGSnapshotSourceMode sourceMode = [PGSnapshotTree sourceModeInEnvironment:environment];
    BOOL snapshotEnabled = !stubAlive && sourceMode == PGSnapshotSourceModeSnapshot;
    BOOL correctClicks = !stubAlive && sourceMode == PGSnapshotSourceModeCombined;
    NSString *uiMode = stubAlive ? @"stub" : (snapshotEnabled ? @"snapshot" : (correctClicks ? @"combined" : @"screenshot"));
    NSLog(@"stub probe port %ld alive %d channel %@ command %ld ui %@", (long)session.dataPort, stubAlive, config.channel, (long)commandPort, uiMode);
    NSString *coverageDirectory = [PGEnvironment stringForKey:@"PEREGRINE_COVERAGE_DIR" inEnvironment:environment];
    NSString *outputDirectory = [coverageDirectory isKindOfClass:[NSString class]] ? coverageDirectory : @"";
    [PGRunFiles keepPreviousRunInDirectory:outputDirectory];
    PGEventLog *events = [[PGEventLog alloc] initWithDirectory:outputDirectory];
    if([[PGEnvironment stringForKey:@"PEREGRINE_OBSERVATION_TRACE" inEnvironment:environment] isEqualToString:@"1"])
        [events enableObservationTrace];
    PGStepShotsMode shotsMode = [PGStepShots modeFromText:[PGEnvironment stringForKey:@"PEREGRINE_SHOTS" inEnvironment:environment]];
    NSString *shotsRawValue = [[PGEnvironment stringForKey:@"PEREGRINE_SHOTS_RAW" inEnvironment:environment] lowercaseString] ?: @"";
    // Default ON whenever screenshots are enabled so offline vision training always has unannotated frames;
    // opt out explicitly with PEREGRINE_SHOTS_RAW=0/false/no.
    BOOL shotsRawEnabled = (shotsMode != PGStepShotsModeOff)
        && !([shotsRawValue isEqualToString:@"0"] || [shotsRawValue isEqualToString:@"false"] || [shotsRawValue isEqualToString:@"no"]);
    PGStepShots *shots = [[PGStepShots alloc] initWithMode:shotsMode directory:outputDirectory limit:PGShotsLimit(environment) rawEnabled:shotsRawEnabled];
    PGPerfSampler *perf = [[PGPerfSampler alloc] initWithEnabled:perfEnabled && stubAlive client:client port:session.dataPort log:events];
    NSString *buildVersion = stubWatch.targetVersion.length > 0
        ? stubWatch.targetVersion
        : [PGEnvironment stringForKey:@"PEREGRINE_BUILD_VERSION" inEnvironment:environment];
    [model loadReuseFromDirectory:outputDirectory bundleID:session.bundleID buildVersion:buildVersion];
    NSString *seedRaw = [PGEnvironment stringForKey:@"PEREGRINE_SEED" inEnvironment:environment];
    if(seedRaw.length > 0)
    {
        unsigned long long parsedSeed = strtoull(seedRaw.UTF8String, NULL, 10);
        if(parsedSeed > 0) model.selector.randomSeed = (uint64_t)parsedSeed;
    }
    model.selector.inputTexts = PGInputTexts(environment);
    if([PGEnvironment stringForKey:@"PEREGRINE_STRINGS" inEnvironment:environment].length == 0)
    {
        model.selector.inputGenerator = [PGInputGenerator generatorFromEnvironment:environment];
    }
    NSInteger actionTimeoutMillis = PGActionTimeoutMillis(environment);
    NSDate *taskStarted = [NSDate date];
    [appWatch startPulse];
    [self runLoginPauseWindowWithEnvironment:environment session:session appWatch:appWatch commands:commands events:events];
    NSString *lifecycleStressRaw = [PGEnvironment stringForKey:@"PEREGRINE_LIFECYCLE_STRESS_INTERVAL" inEnvironment:environment];
    NSTimeInterval lifecycleStressInterval = lifecycleStressRaw.length > 0 ? MIN(600.0, MAX(0.0, lifecycleStressRaw.doubleValue)) : 0.0;
    if(lifecycleStressInterval > 0.0 && lifecycleStressInterval < 30.0) lifecycleStressInterval = 30.0;
    NSTimeInterval lastLifecycleStressAt = NSProcessInfo.processInfo.systemUptime;
    if(lifecycleStressInterval >= 30.0)
        NSLog(@"lifecycle stress active interval %.0fs", lifecycleStressInterval);
    [events recordEventType:@"task_start" fields:@{@"app_state": PGAppStateName(app.state), @"result": session.bundleID ?: @"", @"allows_restart": @(execution.allowsRestart), @"execution_policy_version": @1, @"exploration_outcome_version": @2, @"recovery_outcome_version": @1, @"preparation_budget_version": @1, @"preparation_recovery_version": @1, @"candidate_preparation_version": @1, @"exploration_planning_version": @1, @"ad_exit_version": @1, @"ad_visual_close_version": @1}];
    [events recordEventType:@"source_selection" fields:[stubWatch diagnostics]];
    [events recordEventType:@"task_capability" fields:@{@"exploration_cycle_version":@1,
        @"exploration_policy":model.selector.primaryFrontierActions ? @"primary_frontier" : @"current"}];
    PGRecoveryProbe *recoveryProbe = [[PGRecoveryProbe alloc] initWithLog:events];
    PGStepScreen *screens = [[PGStepScreen alloc] init];
    screens.eventLog = events;
    screens.snapshotIdleWaitLimit = execution.ordinaryIdleWaitLimit;
    screens.exclusion = [[PGElementExclusion alloc] initWithNames:config.excludeElements];
    screens.screenOCR = [[PGScreenOCR alloc] init];
    screens.screenOCR.enabled = [PGScreenOCR enabledFromEnvironment:environment];
    screens.visualFingerprint = [[PGVisualFingerprint alloc] init];
    screens.visualFingerprint.enabled = [PGVisualFingerprint enabledFromEnvironment:environment];
    screens.visualDetector = [[PGVisualIconDetector alloc] init];
    screens.visualDetector.enabled = [PGVisualIconDetector enabledFromEnvironment:environment];
    screens.visualDetector.modelURL = [PGVisualIconDetector modelURLFromEnvironment:environment];
    [PGVisualIconDetector setSharedAdCloseDetector:screens.visualDetector];
    NSLog(@"visual detector enabled %d model %@", screens.visualDetector.enabled, screens.visualDetector.modelURL.lastPathComponent ?: @"missing");
    PGBlindGridFallback *blindGrid = [[PGBlindGridFallback alloc] init];
    blindGrid.enabled = [PGBlindGridFallback enabledFromEnvironment:environment];
    blindGrid.eventLog = events;
    PGClickCorrector *corrector = [[PGClickCorrector alloc] init];
    PGOverlayGate *overlayGate = [[PGOverlayGate alloc] init];
    overlayGate.allowsRestart = !config.skipRestart;
    overlayGate.eventLog = events;
    PGImageGate *imageGate = [[PGImageGate alloc] init];
    imageGate.allowsRestart = !config.skipRestart;
    imageGate.eventLog = events;
    PGOutsideGate *outsideGate = [[PGOutsideGate alloc] init];
    outsideGate.eventLog = events;
    PGEntryWallGate *entryWallGate = [[PGEntryWallGate alloc] init];
    entryWallGate.eventLog = events;
    PGKeyboardEscape *keyboardEscape = [[PGKeyboardEscape alloc] init];
    PGExploreScore *score = [[PGExploreScore alloc] init];
    PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc] initWithModel:model log:events];
    feedback.allowsCanvasRestart = !config.skipRestart;
    appWatch.eventLog = events;
    PGStartupGate *startup = [[PGStartupGate alloc] initWithClock:^NSTimeInterval {
        return [events traceUptimeForSite:@"startup"];
    }];
    startup.eventLog = events;
    NSUInteger lastStubLaunchGeneration = startup.launchGeneration;
    PGTransitionGate *transitionGate = [[PGTransitionGate alloc] initWithClock:^NSTimeInterval {
        return [events traceUptimeForSite:@"navigation_transition"];
    }];
    transitionGate.eventLog = events;
    BOOL loopCompleted = NO;
    NSString *endReason = @"duration";
    NSUInteger consecutiveStepExceptions = 0;
    @try
    {
    while(![session timeIsUp])
    {
        @autoreleasepool
        {
            [feedback beginStep];
            @try
            {
            [appWatch beat];
            [recoveryProbe tick];
            if(execution.protectedScene)
                [blindGrid verifyOutcomeForeground:YES outside:NO specialScene:YES afterGray:nil pixelSize:CGSizeZero];
            [execution beginStep];
            [overlayGate beginStep];
            if(app.state != XCUIApplicationStateRunningForeground)
                [blindGrid verifyOutcomeForeground:NO outside:NO specialScene:NO afterGray:nil pixelSize:CGSizeZero];
            else if(overlayGate.protectingPaywall || imageGate.protectingPreview)
                [blindGrid verifyOutcomeForeground:YES outside:NO specialScene:YES afterGray:nil pixelSize:CGSizeZero];
            BOOL alertHandled = [PGAlertGate dismissBlockingAlertsInApplication:app checkInApp:!screens.pixelFallback];
            [events traceKind:@"alert_result" payload:@{@"handled": @(alertHandled), @"input_recorded": @NO}];
            if(alertHandled)
            {
                NSString *blocked = PGUnavailableObservationEndReason(overlayGate, imageGate, nil, events, !config.skipRestart);
                if(blocked) { endReason = blocked; break; }
                [recoveryProbe observeUnavailable:@"system_alert" foreground:NO];
                if([PGAlertGate consecutiveAppQueryFailures] >= 5 && !config.skipRestart &&
                   !imageGate.protectingPreview && !overlayGate.protectingPaywall)
                {
                    NSLog(@"run app ax unavailable restart (failures=%lu)", (unsigned long)[PGAlertGate consecutiveAppQueryFailures]);
                    [events recordEventType:@"hang_detected" fields:@{
                        @"reason": @"app_ax_unavailable",
                        @"recovery": @"restart",
                        @"recovery_status": @"requested",
                        @"activity": events.activity ?: @""
                    }];
                    [feedback interrupt];
                    [PGAlertGate resetHoldState];
                    if([PGAppRestart restartApplication:app source:@"app_ax_unavailable" policy:execution log:events].length > 0)
                    {
                        [startup noteLaunch];
                        [appWatch noteInApplication];
                    }
                }
                [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                continue;
            }
            if([appWatch consumeSlowStep] && !config.skipRestart && !imageGate.protectingPreview && !overlayGate.protectingPaywall)
            {
                NSLog(@"run step slow restart");
                [events recordEventType:@"hang_detected" fields:@{
                    @"reason": @"slow_step",
                    @"recovery": @"restart",
                    @"recovery_status": @"requested",
                    @"activity": events.activity ?: @""
                }];
                [feedback interrupt];
                if([PGAppRestart restartApplication:app source:@"slow_step" policy:execution log:events].length > 0)
                {
                    [startup noteLaunch];
                    [appWatch noteInApplication];
                }
            }
            else if([appWatch exploreIdle] && !config.skipRestart && !imageGate.protectingPreview && !overlayGate.protectingPaywall)
            {
                NSLog(@"run explore idle restart");
                [events recordEventType:@"hang_detected" fields:@{
                    @"reason": @"explore_idle",
                    @"recovery": @"restart",
                    @"recovery_status": @"requested",
                    @"activity": events.activity ?: @""
                }];
                [feedback interrupt];
                if([PGAppRestart restartApplication:app source:@"explore_idle" policy:execution log:events].length > 0)
                {
                    [startup noteLaunch];
                    [appWatch noteInApplication];
                }
            }
            PGForegroundWatch process = [appWatch considerProcess:app allowsRestart:!config.skipRestart && !imageGate.protectingPreview && !overlayGate.protectingPaywall];
            [events traceKind:@"process_result" payload:@{@"verdict": @(process), @"state": @(appWatch.lastState), @"recovery": @(appWatch.lastRecovery)}];
            [feedback observeForeground:process state:appWatch.lastState recovery:appWatch.lastRecovery];
            if(process != PGForegroundWatchTarget)
            {
                NSString *blocked = PGUnavailableObservationEndReason(overlayGate, imageGate, nil, events, !config.skipRestart);
                if(blocked) { endReason = blocked; break; }
                [recoveryProbe observeUnavailable:@"outside" foreground:NO];
                [execution holdForScene:@"outside"];
                if(process == PGForegroundWatchReturn)
                {
                    if(appWatch.lastRecovery == PGAppWatchRecoveryRestart) [startup noteLaunch];
                    BOOL crashed = appWatch.lastState == XCUIApplicationStateNotRunning;
                    NSString *kind = @"left_foreground";
                    if(crashed && appWatch.lastRecovery == PGAppWatchRecoveryRestart)
                    {
                        kind = @"suspected_crash_restart";
                    }
                    else if(crashed)
                    {
                        kind = @"suspected_crash";
                    }
                    else if(appWatch.lastRecovery == PGAppWatchRecoveryRestart)
                    {
                        kind = @"left_foreground_restart";
                    }
                    [events recordEventType:@"app_state_changed" fields:@{
                        @"app_state": PGAppStateName(appWatch.lastState),
                        @"result": kind
                    }];
                    NSLog(@"return app to foreground %@ %ld", kind, (long)appWatch.lastAttempt);
                }
                [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                continue;
            }
            if(!stubAlive && ([appWatch coverHoldActive] || events.recovery.active))
            {
                [screens discardTreeCache];
            }
            if(session.dataPort > 0 && startup.launchGeneration != lastStubLaunchGeneration)
            {
                lastStubLaunchGeneration = startup.launchGeneration;
                BOOL wasAlive = stubAlive;
                stubAlive = [stubWatch reprobeAfterRestart];
                if(stubAlive != wasAlive)
                {
                    [execution resetTreeIntegrity];
                    [events recordEventType:@"source_selection" fields:[stubWatch diagnostics]];
                }
            }
            else if(!stubAlive && session.dataPort > 0 && !imageGate.protectingPreview && !overlayGate.protectingPaywall && [stubWatch attemptReconnectIfEligible])
            {
                stubAlive = YES;
                [execution resetTreeIntegrity];
                [events recordEventType:@"source_selection" fields:[stubWatch diagnostics]];
            }
            snapshotEnabled = !stubAlive && sourceMode == PGSnapshotSourceModeSnapshot;
            correctClicks = !stubAlive && sourceMode == PGSnapshotSourceModeCombined;
            screens.forceFullAXProbe = overlayGate.protectingPaywall || imageGate.protectingPreview || [appWatch coverHoldActive];
            [screens captureInApplication:app stubAlive:stubAlive client:client port:session.dataPort snapshotMode:snapshotEnabled correctClicks:correctClicks segmentation:segmentation];
            if(screens.outside)
                [blindGrid verifyOutcomeForeground:YES outside:YES specialScene:NO afterGray:nil pixelSize:CGSizeZero];
            if(screens.unstableSnapshot)
            {
                [feedback interrupt];
                [screens discardTreeCache];
                [NSThread sleepForTimeInterval:0.2];
                continue;
            }
            [execution observeTreeIntegrity:screens.treeIntegrity];
            PGStubTreeVerdict verdict = stubAlive ? [stubWatch noteTree:screens.treeIntegrity!=nil && !screens.treeIntegrity.isValid ? @[] : screens.rawTree busy:screens.stubBusy] : PGStubTreeKeep;
            [events traceKind:@"stub_verdict" payload:@{@"verdict": @(verdict), @"stub_alive": @(stubAlive), @"stub_busy": @(screens.stubBusy)}];
            if(verdict == PGStubTreeRetry)
            {
                [screens captureInApplication:app stubAlive:YES client:client port:session.dataPort snapshotMode:NO correctClicks:NO segmentation:segmentation];
                [execution observeTreeIntegrity:screens.treeIntegrity];
                verdict = [stubWatch noteTree:screens.treeIntegrity!=nil && !screens.treeIntegrity.isValid ? @[] : screens.rawTree busy:screens.stubBusy];
                [events traceKind:@"stub_verdict" payload:@{@"verdict": @(verdict), @"stub_alive": @YES, @"stub_busy": @(screens.stubBusy)}];
            }
            if(verdict == PGStubTreeLost)
            {
                [events recordEventType:@"source_selection" fields:[stubWatch diagnostics]];
                stubAlive = NO;
                [execution resetTreeIntegrity];
                snapshotEnabled = sourceMode == PGSnapshotSourceModeSnapshot;
                correctClicks = sourceMode == PGSnapshotSourceModeCombined;
                [screens captureInApplication:app stubAlive:NO client:client port:session.dataPort snapshotMode:snapshotEnabled correctClicks:correctClicks segmentation:segmentation];
            }
            if(![PGObservationAdmission admitScreen:screens policy:execution])
            {
                NSString *blocked = PGUnavailableObservationEndReason(overlayGate, imageGate, screens, events, !config.skipRestart);
                if(blocked) { endReason = blocked; break; }
                [feedback interrupt];
                [recoveryProbe observeUnavailable:@"source_tree_invalid" foreground:YES];
                [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                continue;
            }
            if(!stubAlive || screens.outside)
            {
                if(screens.outside) [transitionGate interruptForScene:@"outside"];
                if(!stubAlive && screens.hierarchyUnread)
                {
                    NSLog(@"foreground hierarchy unread");
                }
                BOOL readCover = screens.hierarchyInspected || screens.outside || screens.hierarchyUnread;
                if(readCover)
                {
                    BOOL coveredNow = screens.outside || screens.hierarchyUnread;
                    if(coveredNow) [recoveryProbe observeScreen:screens decision:nil foreground:app.state == XCUIApplicationStateRunningForeground];
                    PGForegroundWatch covered = [appWatch considerCovered:coveredNow application:app allowsRestart:!config.skipRestart && !imageGate.protectingPreview && !overlayGate.protectingPaywall];
                    [events traceKind:@"cover_result" payload:@{@"covered": @(coveredNow), @"verdict": @(covered), @"recovery": @(appWatch.lastRecovery)}];
                    if(covered != PGForegroundWatchTarget)
                    {
                        NSString *blocked = PGUnavailableObservationEndReason(overlayGate, imageGate, screens, events, !config.skipRestart);
                        if(blocked) { endReason = blocked; break; }
                        events.activity = screens.activity ?: @"";
                        PGNoteOutside(score, screens, session.bundleID);
                        if(covered == PGForegroundWatchReturn && appWatch.lastRecovery != PGAppWatchRecoveryRestart)
                        {
                            PGOperate *dismiss = [outsideGate dismissCoveringScreen:screens.screenSize snapshot:screens.capturedSnapshot];
                            [execution authorizeCoverDismissal:dismiss];
                            NSLog(@"foreground covered dismiss");
                            [PGOperatePlayer traceOperate:dismiss nodes:@[] inApp:app cases:cases log:events timeoutMillis:actionTimeoutMillis resolveElement:NO screen:screens.screenSize policy:execution];
                        }
                        else if(appWatch.lastRecovery == PGAppWatchRecoveryRestart)
                        {
                            [startup noteLaunch];
                            NSLog(@"return app to foreground foreign_screen_restart %ld", (long)appWatch.lastAttempt);
                        }
                        [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                        continue;
                    }
                }
                else if([appWatch coverHoldActive])
                {
                    NSString *blocked = PGUnavailableObservationEndReason(overlayGate, imageGate, screens, events, !config.skipRestart);
                    if(blocked) { endReason = blocked; break; }
                    [recoveryProbe observeUnavailable:@"unknown" foreground:YES];
                    events.activity = screens.activity ?: @"";
                    PGNoteOutside(score, screens, session.bundleID);
                    NSLog(@"foreground covered unreadable");
                    [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                    continue;
                }
            }
            if(screens.activity.length == 0)
            {
                screens.activity = session.bundleID;
            }
            events.activity = screens.activity;
            NSLog(@"ui source %@ nodes %lu activity %@", screens.source, (unsigned long)screens.nodes.count, screens.activity);
            // StoreKit/App Store extension pages are external system UI. They
            // must never enter the model explorer, especially after an ad CTA
            // or a mistaken close candidate opens the store — even when an
            // embedded video preview shifts the activity name (e.g. AVFullScreenView).
            BOOL externalStorePage = [screens.activity hasPrefix:@"ProductPageExtension."] ||
                [screens.activity hasPrefix:@"JetUI."];
            if(!externalStorePage)
            {
                for(PGElementNode *node in screens.nodes)
                {
                    NSString *ident = node.identifier ?: @"";
                    NSString *path = node.path ?: @"";
                    NSString *ctrl = node.controller ?: @"";
                    if([ident hasPrefix:@"ProductPageExtension."] ||
                       [ident hasPrefix:@"JetUI."] ||
                       [path containsString:@"ProductPageExtension."] ||
                       [path containsString:@"JetUI."] ||
                       [ctrl hasPrefix:@"ProductPageExtension."] ||
                       [ctrl hasPrefix:@"JetUI."])
                    {
                        externalStorePage = YES;
                        break;
                    }
                }
            }
            if(externalStorePage)
            {
                NSString *blocked = PGUnavailableObservationEndReason(overlayGate, imageGate, screens, events, !config.skipRestart);
                if(blocked) { endReason = blocked; break; }
                [recoveryProbe observeUnavailable:@"outside" foreground:YES];
                [execution holdForScene:@"outside"];
                NSLog(@"external system page %@ return app", screens.activity);
                PGReturnToApp(appWatch, app, events, startup, !config.skipRestart && !imageGate.protectingPreview && !overlayGate.protectingPaywall);
                [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                continue;
            }
            PGOverlayDecision *overlay = [outsideGate decisionForScreen:screens];
            NSString *protection = @"outside";
            if(overlay.action == PGOverlayActionNone)
            {
                protection = @"overlay";
                overlay = [overlayGate decisionForScreen:screens application:app];
                if(overlay.action == PGOverlayActionNone)
                {
                    protection = @"image";
                    overlay = [imageGate decisionForScreen:screens application:app];
                    if(overlay.action == PGOverlayActionNone)
                    {
                        protection = @"navigation_transition";
                        overlay = [transitionGate decisionForScreen:screens application:app];
                    }
                }
            }
            [transitionGate interruptForDecision:overlay scene:protection];
            [execution observeDecision:overlay scene:protection];
            if(overlay.action != PGOverlayActionNone)
                [recoveryProbe observeScreen:screens decision:overlay foreground:app.state == XCUIApplicationStateRunningForeground];
            BOOL transientTransitionWait = [protection isEqual:@"navigation_transition"] &&
                overlay.action == PGOverlayActionOperate &&
                [overlay.operate.act isEqual:@"WAIT"];
            if(!transientTransitionWait)
            {
                [feedback observeProtectedDecision:overlay];
            }
            // A higher-priority outside gate may hide an unresolved paywall;
            // it spends observation budget, never another recovery request.
            if([protection isEqual:@"outside"]) [overlayGate noteUnavailablePaywallScreen:screens];
            NSString *blockedPaywall=PGPaywallExhaustionEndReason(overlayGate,events);
            if(blockedPaywall) {endReason=blockedPaywall; break;}
            if([protection isEqual:@"overlay"] && overlayGate.formExitEndReason.length > 0)
            {
                endReason = overlayGate.formExitEndReason;
                break;
            }
            if([protection isEqual:@"image"] && imageGate.exhausted)
            {
                endReason = PGImageExhaustionEndReason(events, !config.skipRestart);
                break;
            }
            if(overlay.action == PGOverlayActionForeground)
            {
                [score noteSource:screens.source activity:screens.activity fingerprint:screens.fingerprint operate:nil bundleID:session.bundleID];
                // ImageGate owns its one restart opportunity; AppWatch only
                // activates here and cannot silently create another budget.
                PGReturnToApp(appWatch, app, events, startup, !config.skipRestart && ![protection isEqual:@"image"] && !overlayGate.protectingPaywall);
                if([protection isEqual:@"image"]) [screens discardTreeCache];
                [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                continue;
            }
            if(overlay.action == PGOverlayActionOperate)
            {
                [coverage recordActivity:screens.activity.length > 0 ? screens.activity : session.bundleID];
                [applet observeActivity:screens.activity];
                [score noteSource:screens.source activity:screens.activity fingerprint:screens.fingerprint operate:overlay.operate bundleID:session.bundleID];
                if(overlay.operate.act.length > 0)
                {
                    [shots recordScreen:screens operate:overlay.operate application:app];
                    // Keep overlay actions coordinate-only. Ad close candidates
                    // can be visually named while their backing element is the
                    // ad CTA; resolving them as XCUI elements can open the store.
                    PGOperateResult result = [PGOperatePlayer traceOperate:overlay.operate nodes:screens.nodes inApp:app cases:cases log:events timeoutMillis:actionTimeoutMillis resolveElement:NO screen:screens.screenSize policy:execution];
                    [overlayGate noteDecision:overlay succeeded:result == PGOperateResultSuccess];
                    [feedback noteProtectedExecution:overlay.operate result:result];
                    if(overlay.operate.restartID.length > 0) [startup noteLaunch];
                    if([protection isEqual:@"image"]) [screens discardTreeCache];
                }
                else
                {
                    // A gate that holds with an empty operate is otherwise invisible: no action_start, no event.
                    // Record it (rate-limited) so a swallowed step can be attributed to its gate.
                    execution.silentHoldCount += 1;
                    NSUInteger silentHolds = execution.silentHoldCount;
                    if(silentHolds <= 5 || silentHolds % 100 == 0)
                        [events recordEventType:@"gate_hold" fields:@{@"protection": protection ?: @"", @"source": screens.source ?: @"", @"count": @(silentHolds)}];
                }
                NSTimeInterval overlayPause = overlay.operate.throttle > 0 ? overlay.operate.throttle / 1000.0 : session.throttleMilliseconds / 1000.0;
                [NSThread sleepForTimeInterval:overlayPause];
                continue;
            }
            // Leaving the overlay gate is not exploration. Startup and absence
            // frames reach here without an action and must keep a no-exit
            // paywall restart in memory until an ordinary action is issued.
            NSURL *schemaURL = [applet URLToOpenOnce] ?: [applet nextDueSeedURLAtUptime:NSProcessInfo.processInfo.systemUptime];
            if(schemaURL != nil)
            {
                PGOperate *schema = [PGOperate new]; schema.act = @"SCHEMA"; schema.name = schemaURL.absoluteString;
                [overlayGate noteOrdinaryExploration];
                [PGOperatePlayer traceOperate:schema nodes:@[] inApp:app cases:cases log:events timeoutMillis:actionTimeoutMillis resolveElement:NO screen:screens.screenSize policy:execution];
                [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                continue;
            }
            PGOperate *remote = [PGOperate operateFromDictionary:[commands takeCommand]];
            PGOperate *scheduled = remote.act.length > 0 ? nil : [cases dueOperateAt:[NSDate date] allowsRestart:!config.skipRestart];
            PGOperate *sceneOperate = config.skipCheckBlock ? nil : [sceneQueue restrictionForActivity:screens.activity at:[NSDate date]];
            if(sceneQueue.actionSource == 3)
            {
                [sceneCallback enteredScheme:sceneQueue.activeScheme allow:sceneQueue.activeAllow block:sceneQueue.activeBlock];
            }
            else
            {
                [sceneCallback exitedScheme:sceneQueue.activeScheme];
            }
            if(sceneOperate == nil && config.sceneLimits.count == 0 && !config.skipCheckBlock && screens.activity.length > 0 && ![sceneLimit allowsViewController:screens.activity])
            {
                sceneOperate = [[PGOperate alloc] init];
                sceneOperate.act = @"BACK";
            }
            if(sceneOperate.act.length > 0 && [sceneOperate.act caseInsensitiveCompare:@"BACK"] == NSOrderedSame)
            {
                [model blacklistLastAction];
            }
            if(remote.act.length == 0 && scheduled.act.length == 0 && sceneOperate.act.length == 0 &&
               [startup shouldWaitForScreen:screens application:app])
            {
                [feedback interrupt];
                [NSThread sleepForTimeInterval:0.3];
                continue;
            }
            [appWatch noteInApplication];
            [blindGrid verifyOutcomeForeground:YES outside:NO specialScene:NO afterGray:screens.stepGray pixelSize:screens.pixelSize];
            [coverage recordActivity:screens.activity.length > 0 ? screens.activity : session.bundleID];
            [applet observeActivity:screens.activity];
            BOOL higherPriority = remote.act.length > 0 || scheduled.act.length > 0 || sceneOperate.act.length > 0;
            if(higherPriority) [recoveryProbe interrupt:remote.act.length > 0 ? @"remote_command" : (scheduled.act.length > 0 ? @"scheduled_case" : @"scene_queue")];
            else
            {
                [recoveryProbe observeScreen:screens decision:overlay foreground:app.state == XCUIApplicationStateRunningForeground];
                if([recoveryProbe shouldWaitForVerification])
                {
                    [feedback holdForRecoveryVerificationWithScreen:screens];
                    [screens discardTreeCache];
                    [NSThread sleepForTimeInterval:0.12];
                    continue;
                }
            }
            if(higherPriority) [feedback interrupt];
            else [feedback observeScreen:screens];
            NSString *signature = [block signatureForNodes:screens.nodes fingerprint:screens.fingerprint activity:screens.activity];
            PGOperate *recovery = !higherPriority ? [feedback recoveryForSignature:signature guard:block allowsRestart:!config.skipRestart] : nil;
            if(!higherPriority && recovery.act.length == 0 && feedback.pendingOperate == nil)
            {
                if(lifecycleStressInterval >= 30.0 && app.state == XCUIApplicationStateRunningForeground &&
                   (NSProcessInfo.processInfo.systemUptime - lastLifecycleStressAt) >= lifecycleStressInterval)
                {
                    lastLifecycleStressAt = NSProcessInfo.processInfo.systemUptime;
                    [self performLifecycleStressPulseWithApplication:app appWatch:appWatch events:events feedback:feedback screens:screens];
                    continue;
                }
                PGOperate *entryOperate = [entryWallGate operateForScreen:screens];
                PGOperate *assistOperate = entryOperate ?: [keyboardEscape operateForNodes:PGPointSpaceNodesForScreen(screens) fingerprint:screens.fingerprint keyboardVisible:screens.keyboardVisible keyboardTopY:screens.keyboardTopY keyboardHasSubmit:screens.keyboardHasSubmit screenSize:screens.screenSize];
                if(assistOperate.act.length > 0)
                {
                    [feedback interrupt];
                    [overlayGate noteOrdinaryExploration];
                    [score noteSource:screens.source activity:screens.activity fingerprint:screens.fingerprint operate:assistOperate bundleID:session.bundleID];
                    [shots recordScreen:screens operate:assistOperate application:app];
                    BOOL resolveElement = stubAlive || screens.usePoints;
                    [PGOperatePlayer traceOperate:assistOperate nodes:PGPointSpaceNodesForScreen(screens) inApp:app cases:cases log:events timeoutMillis:actionTimeoutMillis resolveElement:resolveElement screen:screens.screenSize policy:execution];
                    NSTimeInterval assistPause = assistOperate.throttle > 0 ? assistOperate.throttle / 1000.0 : session.throttleMilliseconds / 1000.0;
                    [NSThread sleepForTimeInterval:assistPause];
                    continue;
                }
            }
            NSString *treeText = stubAlive ? (screens.rawTree.count > 0 ? @"{\"source\":\"ui-stub-tree\"}" : @"[]") : (screens.usePoints ? @"{\"source\":\"xcui-snapshot-tree\"}" : @"");
            PGOperate *operate = remote.act.length > 0 ? remote : (scheduled.act.length > 0 ? scheduled : (sceneOperate.act.length > 0 ? sceneOperate : (recovery ?: feedback.pendingOperate ?: (screens.usePoints
                ? [PGOperateChoice operateForNodes:screens.explorationNodes tree:treeText cycle:cycle model:model preference:preference session:session activity:screens.activity actionSource:sceneQueue.actionSource screen:screens.screenSize]
                : [PGOperateChoice operateForScreenshotNodes:screens.explorationNodes model:model preference:preference activity:screens.activity pixels:screens.pixelSize screen:screens.screenSize]))));
            if(!higherPriority && recovery.act.length > 0)
            {
                NSLog(@"block recovery %@ signature %@", recovery.act, signature);
                [events recordEventType:@"hang_detected" fields:@{
                    @"reason": @"cycle_recovery",
                    @"recovery": recovery.act ?: @"",
                    @"recovery_status": @"requested",
                    @"signature": signature ?: @"",
                    @"activity": screens.activity ?: @""
                }];
                operate = recovery;
                [feedback prepareForOrdinaryRecovery:operate];
            }
            if([operate.act caseInsensitiveCompare:@"RESTART"] == NSOrderedSame && higherPriority)
                operate.restartSource = remote.act.length > 0 ? @"remote_command" : (scheduled.act.length > 0 ? @"scheduled_case" : @"scene_queue");
            BOOL modelClick = !higherPriority && recovery.act.length == 0;
            if(modelClick && model.explorationExhausted)
            {
                endReason = @"exploration_exhausted";
                [events recordEventType:@"exploration_exhausted" fields:@{
                    @"reason":model.explorationExhaustionReason ?: @"no_reachable_frontier_recovery_budget_exhausted",
                    @"allows_restart":@(!config.skipRestart), @"end_reason":endReason}];
                break;
            }
            if(modelClick) operate = [feedback guardVisualOperate:operate screen:screens signature:signature];
            if(modelClick && operate.act.length == 0)
            {
                NSString *gridSceneKey = (screens.pixelFallback && screens.fingerprint != 0)
                    ? [NSString stringWithFormat:@"%@#%llx", session.bundleID, (unsigned long long)screens.fingerprint]
                    : (screens.activity.length > 0
                        ? screens.activity
                        : (screens.fingerprint != 0
                            ? [NSString stringWithFormat:@"%@#%llx", session.bundleID, (unsigned long long)screens.fingerprint]
                            : session.bundleID));
                PGOperate *gridOp = [blindGrid proposeOperateForSceneKey:gridSceneKey
                                                                   nodes:screens.nodes
                                                           ocrAddedNodes:screens.lastOCRAddedNodes
                                                                  source:screens.source
                                                              screenSize:screens.screenSize
                                                                    gray:screens.stepGray
                                                               pixelSize:screens.pixelSize];
                if(gridOp != nil)
                {
                    operate = gridOp;
                    modelClick = NO;
                }
            }
            if(correctClicks && !screens.pixelFallback && [corrector allowsCorrectionForOperate:operate modelClick:modelClick usePoints:screens.usePoints correctionDone:screens.correctionDone])
            {
                PGClickCorrection *correction = [corrector traceCorrectOperate:operate application:app screen:screens pixelNodes:screens.pixelNodes ?: screens.nodes pixelSize:screens.pixelSize log:events];
                if(events.observationTrace) [events traceKind:@"correction_result" payload:@{
                    @"operate": [PGObservationTrace fieldsForOperate:correction.operate],
                    @"outside": @(correction.outside), @"inspected": @(correction.inspected),
                    @"corrected": @(correction.corrected), @"slow": @(correction.slow)}];
                operate = correction.operate;
                if(correction.outside)
                {
                    [model discardLatestOperate];
                    [screens rememberOutsidePage:correction.pageName fingerprint:screens.fingerprint];
                    screens.outside = YES;
                    screens.source = @"snapshot-outside";
                    [recoveryProbe observeScreen:screens decision:nil foreground:app.state == XCUIApplicationStateRunningForeground];
                    PGForegroundWatch covered = [appWatch considerCovered:YES application:app allowsRestart:!config.skipRestart];
                    [events traceKind:@"cover_result" payload:@{@"covered": @YES, @"verdict": @(covered), @"recovery": @(appWatch.lastRecovery), @"site": @"corrected_outside"}];
                    events.activity = screens.activity ?: @"";
                    PGNoteOutside(score, screens, session.bundleID);
                    if(covered == PGForegroundWatchReturn && appWatch.lastRecovery != PGAppWatchRecoveryRestart)
                    {
                        PGOperate *dismiss = [outsideGate dismissCoveringScreen:screens.screenSize snapshot:screens.capturedSnapshot];
                        [execution authorizeCoverDismissal:dismiss];
                        NSLog(@"foreground covered dismiss");
                        [PGOperatePlayer traceOperate:dismiss nodes:@[] inApp:app cases:cases log:events timeoutMillis:actionTimeoutMillis resolveElement:NO screen:screens.screenSize policy:execution];
                    }
                    else if(appWatch.lastRecovery == PGAppWatchRecoveryRestart)
                    {
                        [startup noteLaunch];
                        NSLog(@"return app to foreground foreign_screen_restart %ld", (long)appWatch.lastAttempt);
                    }
                    [NSThread sleepForTimeInterval:session.throttleMilliseconds / 1000.0];
                    continue;
                }
                if(correction.inspected)
                {
                    PGForegroundWatch covered = [appWatch considerCovered:NO application:app allowsRestart:!config.skipRestart];
                    [events traceKind:@"cover_result" payload:@{@"covered": @NO, @"verdict": @(covered), @"recovery": @(appWatch.lastRecovery), @"site": @"correction_inspected"}];
                }
                if(correction.corrected)
                {
                    [screens rememberCorrectedNodes:correction.nodes activity:correction.pageName fingerprint:screens.fingerprint];
                    // The replacement hierarchy has not passed the scene gates
                    // for this action. Re-enter them on the next observation;
                    // correction is preparation, never permission to inject.
                    [execution holdForScene:@"corrected_observation"];
                    [feedback interrupt];
                    [NSThread sleepForTimeInterval:0.1];
                    continue;
                }
                else if(!correction.slow)
                {
                    [screens rememberCorrectionAttempted];
                }
                if(operate.act.length == 0)
                {
                    [model discardLatestOperate];
                }
            }
            if(modelClick && [feedback prepareOperate:operate screen:screens] != PGTargetReadinessReady)
            {
                [score noteSource:screens.source activity:screens.activity fingerprint:screens.fingerprint operate:nil bundleID:session.bundleID];
                [NSThread sleepForTimeInterval:0.02];
                continue;
            }
            [score noteSource:screens.source activity:screens.activity fingerprint:screens.fingerprint operate:operate bundleID:session.bundleID];
            if(operate.act.length > 0)
            {
                [overlayGate noteOrdinaryExploration];
                [shots recordScreen:screens operate:operate application:app];
                BOOL resolveElement = stubAlive || screens.usePoints;
                PGExecutionReceipt *receipt = nil;
                PGOperateResult result = [PGOperatePlayer traceOperate:operate nodes:PGPointSpaceNodesForScreen(screens) inApp:app cases:cases log:events timeoutMillis:actionTimeoutMillis resolveElement:resolveElement screen:screens.screenSize policy:execution receipt:&receipt];
                if(operate.restartID.length > 0)
                {
                    [block confirmRestartIssued];
                    [model confirmCycleRestart];
                    [startup noteLaunch];
                }
                if(modelClick && (result == PGOperateResultTargetNotFound || result == PGOperateResultExecutionFailed || result == PGOperateResultSkipped))
                {
                    // Possible delivery keeps the exact-action blacklist. A
                    // receipt proving no injection uses Feedback's expiring
                    // preparation backoff, never a permanent lost frontier.
                    [events recordEventType:@"action_feedback" fields:@{
                        @"result": result == PGOperateResultTargetNotFound ? @"target_not_found" : (result == PGOperateResultSkipped ? @"skipped" : @"execution_failed"),
                        @"act": operate.act ?: @"",
                        @"action_id": operate.actionID ?: @"",
                        @"signature": signature ?: @"",
                        @"blacklisted": @(receipt == nil || receipt.injectionAttempted)
                    }];
                    if(receipt == nil || receipt.injectionAttempted) [model blacklistLastAction];
                    // Feedback must see the selected operation and actual
                    // receipt before it clears the failed plan. Otherwise a
                    // possible injection is lost from shared attempt history.
                }
                if(modelClick) [feedback noteExecution:operate result:result screen:screens receipt:receipt];
                if(modelClick && result == PGOperateResultSkipped &&
                   [[PGActionSafety isPermanentSafetyDenialForOperate:operate nodes:PGPointSpaceNodesForScreen(screens)] boolValue])
                {
                    // noteExecution: already cleared model.latestOperate; blacklist operate.actionID directly.
                    BOOL permanentSafetyBlock = YES;
                    if(permanentSafetyBlock) [model.selector blacklistActionID:operate.actionID];
                }
                if(receipt.injectionAttempted) { [screens.screenOCR noteActionExecuted]; [screens.visualDetector noteActionExecuted]; }
                if(!higherPriority && recovery.act.length > 0)
                    [feedback noteOrdinaryRecoveryExecution:operate result:result receipt:receipt];
            }
            [perf sampleWithStubAlive:stubWatch.alive];
            consecutiveStepExceptions = 0;
            if(operate.act.length > 0)
            {
                NSTimeInterval pause = operate.throttle > 0 ? operate.throttle / 1000.0 : session.throttleMilliseconds / 1000.0;
                if(pause > 0) [NSThread sleepForTimeInterval:pause];
            }
            }
            @catch (NSException *stepException)
            {
                consecutiveStepExceptions += 1;
                NSLog(@"run step exception (%lu): %@ %@", (unsigned long)consecutiveStepExceptions,
                      stepException.name ?: @"NSException", stepException.reason ?: @"");
                [events recordEventType:@"step_exception" fields:@{
                    @"name": stepException.name ?: @"NSException",
                    @"reason": stepException.reason ?: @"",
                    @"consecutive": @(consecutiveStepExceptions)
                }];
                [feedback interrupt];
                [screens discardTreeCache];
                if(consecutiveStepExceptions >= 5)
                {
                    endReason = @"step_exception_limit";
                    break;
                }
                [NSThread sleepForTimeInterval:MAX(0.2, session.throttleMilliseconds / 1000.0)];
            }
            @finally
            {
                [feedback finishStep];
                [events traceKind:@"step_end" payload:@{}];
            }
        }
    }
    loopCompleted = YES;
    }
    @finally
    {
        [recoveryProbe finish];
        [appWatch stopPulse];
        [commands stop];
        [feedback interrupt];
        [feedback finishStep];
        NSLog(@"%@", [events anomaliesLine]);
        if(!loopCompleted)
        {
            NSInteger interruptedElapsed = (NSInteger)([[NSDate date] timeIntervalSinceDate:taskStarted] * 1000.0);
            NSMutableDictionary *interruptedEnd = [@{
                @"app_state": @"unknown",
                @"result": @"run_interrupted",
                @"end_reason": @"run_interrupted",
                @"action": @{@"duration_ms": @(MAX(0, interruptedElapsed))}
            } mutableCopy];
            [interruptedEnd addEntriesFromDictionary:[score fields]];
            [interruptedEnd addEntriesFromDictionary:[events anomaliesFields]];
            [interruptedEnd addEntriesFromDictionary:[perf fields]];
            [events recordEventType:@"task_end" fields:interruptedEnd];
            [events traceKind:@"gap" payload:@{@"reason": @"run_interrupted"}];
            [events.observationTrace finishAt:[events currentUptime]];
            @try { [model saveReuse]; } @catch (NSException *ignored) {}
            @try { [sceneCallback finishWithin:3]; } @catch (NSException *ignored) {}
            @try { [shots finish]; } @catch (NSException *ignored) {}
            [events finish];
        }
    }
    [self captureStubNetErrorsWithWatch:stubWatch client:client dataPort:session.dataPort events:events];
    NSInteger elapsedMillis = (NSInteger)([[NSDate date] timeIntervalSinceDate:taskStarted] * 1000.0);
    NSLog(@"%@", [score line]);
    if([perf line] != nil)
    {
        NSLog(@"%@", [perf line]);
    }
    NSMutableDictionary *endFields = [@{
        @"app_state": PGAppStateName(app.state),
        @"result": [endReason isEqual:@"duration"] ? @"finished" : endReason,
        @"end_reason": endReason,
        @"action": @{@"duration_ms": @(elapsedMillis)}
    } mutableCopy];
    [endFields addEntriesFromDictionary:[score fields]];
    [endFields addEntriesFromDictionary:[events anomaliesFields]];
    [endFields addEntriesFromDictionary:[perf fields]];
    [events recordEventType:@"task_end" fields:endFields];
    [events.observationTrace finishAt:[events currentUptime]];
    [model saveReuse];
    [sceneCallback finishWithin:3];
    [events finish];
    NSLog(@"%@", [coverage summary]);
    NSLog(@"%@", [applet summary]);
    NSError *coverageError = nil;
    if([coverage writeSummaryToDirectory:outputDirectory error:&coverageError])
    {
        NSLog(@"coverage written");
    }
    NSError *appletError = nil;
    if([applet writeSummaryToDirectory:outputDirectory error:&appletError])
    {
        NSLog(@"applet summary written");
    }
    [shots finish];
    [PGVisualIconDetector setSharedAdCloseDetector:nil];
    [app terminate];
}

#pragma mark - Phase 7/8 Session Helpers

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
        // Only RESUME / LOGIN_DONE end the window; every other queued command stays for the main loop.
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
    // Reset explore_idle timer so a long manual login pause does not trigger an immediate hang restart.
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
    __block BOOL finished = NO;
    [client fetchAppStateOnPort:dataPort completion:^(NSDictionary * _Nullable state) {
        id raw = [state isKindOfClass:[NSDictionary class]] ? state[@"net_errors"] : nil;
        [lock lock];
        // A late completion (after the wait timed out) must not mutate what the caller already read.
        if(!finished && [raw isKindOfClass:[NSArray class]] && [(NSArray *)raw count] > 0)
        {
            netErrors = (NSArray *)raw;
        }
        [lock unlock];
        dispatch_semaphore_signal(netSem);
    }];
    dispatch_semaphore_wait(netSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
    [lock lock];
    finished = YES;
    NSArray *captured = netErrors;
    [lock unlock];
    if(captured.count > 0)
    {
        [events recordEventType:@"stub_net_errors" fields:@{
            @"count": @(captured.count),
            @"errors": captured
        }];
        NSLog(@"stub net_errors captured count %lu", (unsigned long)captured.count);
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
        // pressButton / activate are blocking XCUI IPC calls: keep the watchdog fed around them.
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
        // activation is asynchronous: poll up to ~3s instead of sampling once after 1s.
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
