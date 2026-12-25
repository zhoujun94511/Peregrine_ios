#import "PGTransitionGate.h"
#import "PGOverlayRules.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"

static const NSTimeInterval PGTransitionWaitSeconds = 3;
static const NSUInteger PGTransitionIconBackAfterPostBack = 6;
static const NSUInteger PGTransitionReleaseAfterPostBack = 12;

@implementation PGTransitionGate
{
    NSTimeInterval (^_clock)(void);
    NSTimeInterval _startedAt;
    BOOL _holding, _backAttempted, _iconBackAttempted;
    NSUInteger _observations, _postBackObservations;
    NSString *_lastObservation, *_lastPhase;
}
- (instancetype)init
{
    return [self initWithClock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }];
}
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock
{
    if((self = [super init])) _clock = [clock copy];
    return self;
}
- (BOOL)heldAfterBudget
{
    return _holding && _backAttempted;
}
- (void)recordPhase:(NSString *)phase screen:(PGStepScreen *)screen elapsed:(NSTimeInterval)elapsed reason:(NSString *)reason
{
    if([_lastPhase isEqual:phase]) return;
    _lastPhase = [phase copy];
    [self.eventLog recordEventType:@"transition_readiness" fields:@{
        @"phase": phase, @"reason": reason, @"observation_id": screen.observationID ?: @"",
        @"elapsed_ms": @((NSInteger)(MAX(0, elapsed) * 1000)), @"observations": @(_observations),
        @"budget_ms": @3000,
        @"content_ownership": @"unverified", @"activity_origin": @"navigation_title",
        @"recovered": @NO
    }];
}
- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    [self.eventLog.observationTrace beginGate:@"transition" screen:screen uptime:[self.eventLog currentUptime]];
    PGOverlayDecision *decision = [self evaluateScreen:screen application:application];
    [self.eventLog.observationTrace endGate:decision screen:screen uptime:[self.eventLog currentUptime]];
    return decision;
}
- (void)interruptForScene:(NSString *)scene
{
    if(!_holding) return;
    [self.eventLog traceKind:@"transition_interrupt" payload:@{@"scene": scene ?: @"protected"}];
    PGStepScreen *last = [PGStepScreen new];
    last.observationID = _lastObservation;
    [self recordPhase:@"interrupted" screen:last elapsed:0 reason:@"known_scene"];
    _holding = NO; _backAttempted = NO; _iconBackAttempted = NO; _observations = 0; _postBackObservations = 0;
    _lastObservation = nil; _lastPhase = nil;
}
- (void)interruptForDecision:(PGOverlayDecision *)decision scene:(NSString *)scene
{
    if(decision.action != PGOverlayActionNone && ([scene isEqual:@"outside"] || decision.outcomeScene.length > 0))
        [self interruptForScene:scene];
}
- (PGOverlayDecision *)evaluateScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    PGOverlayDecision *decision = [PGOverlayDecision new];
    // Stub metadata has a different producer contract. Never reinterpret it
    // as public XCUI structure, or replace known scene gates with this guard.
    if([screen.source isEqual:@"stub"])
    {
        if(_holding) [self interruptForScene:@"stub"];
        return decision;
    }
    // Pixel-only steps (readable but empty AX tree: games, canvases) have no navigation shell to wait out.
    if(screen.pixelFallback)
    {
        if(_holding) [self interruptForScene:@"pixel_fallback"];
        return decision;
    }
    PGStepSnapshot *snapshot = [screen snapshotInApplication:application];
    BOOL bound = screen.observationID.length > 0 && [snapshot.sourceObservationID isEqual:screen.observationID];
    BOOL readable = !screen.outside && !screen.hierarchyUnread && !snapshot.outside && snapshot.failure == nil;
    BOOL evidence = bound && readable && snapshot.navigationOnly != nil;
    if(evidence && !snapshot.navigationOnly.boolValue && (!_holding || snapshot.bodyAvailable))
    {
        if(_holding) [self recordPhase:@"body_observed" screen:screen elapsed:MAX(0, _clock() - _startedAt) reason:@"fresh_body_evidence"];
        _holding = NO; _backAttempted = NO; _iconBackAttempted = NO; _observations = 0; _postBackObservations = 0;
        _lastObservation = nil; _lastPhase = nil;
        return decision;
    }
    NSTimeInterval now = _clock();
    if(!_holding) { _holding = YES; _startedAt = now; _observations = 0; _postBackObservations = 0; _backAttempted = NO; _iconBackAttempted = NO; _lastPhase = nil; }
    BOOL fresh = bound && ![_lastObservation isEqual:screen.observationID];
    if(fresh) { _observations++; _lastObservation = [screen.observationID copy]; }
    NSTimeInterval elapsed = MAX(0, now - _startedAt);
    NSString *reason = evidence ? (snapshot.navigationOnly.boolValue ? @"navigation_shell" : @"awaiting_body_evidence") : @"missing_or_unbound_structure";
    decision.action = PGOverlayActionOperate;
    decision.operate = [PGOperate new];
    decision.operate.act = @"WAIT";
    // Exhaustion never grants normal exploration on the first wait; after the
    // edge-back attempt, allow one unlabeled top-left back icon tap on a fresh
    // readable shell, and bounded release if the shell never resolves.
    if(evidence && snapshot.navigationOnly.boolValue && fresh && !_backAttempted && elapsed >= PGTransitionWaitSeconds)
    {
        _backAttempted = YES;
        _postBackObservations = 0;
        decision.operate.act = @"BACK";
        [self recordPhase:@"back_attempted" screen:screen elapsed:elapsed reason:reason];
    }
    else if(_backAttempted)
    {
        if(fresh) _postBackObservations += 1;
        if(evidence && snapshot.navigationOnly.boolValue && fresh && !_iconBackAttempted &&
           _postBackObservations >= PGTransitionIconBackAfterPostBack)
        {
            NSArray<PGElementNode *> *pointNodes = screen.usePoints ? screen.nodes : (snapshot.nodes ?: @[]);
            PGElementNode *iconBack = [PGOverlayRules topLeftBackControlInNodes:pointNodes screenSize:screen.screenSize];
            if(iconBack != nil)
            {
                _iconBackAttempted = YES;
                decision.operate = [PGOperate clickOnNode:iconBack];
                decision.operate.name = @"transition:top_left_back";
                decision.operate.actionID = @"TRANSITION_TOP_LEFT_BACK";
                [self recordPhase:@"icon_back_attempted" screen:screen elapsed:elapsed reason:reason];
                return decision;
            }
        }
        if(fresh && _postBackObservations >= PGTransitionReleaseAfterPostBack)
        {
            [self recordPhase:@"released_after_exhaustion" screen:screen elapsed:elapsed reason:reason];
            _holding = NO; _backAttempted = NO; _iconBackAttempted = NO; _observations = 0; _postBackObservations = 0;
            _lastObservation = nil; _lastPhase = nil;
            decision.action = PGOverlayActionNone;
            decision.operate = nil;
            return decision;
        }
        [self recordPhase:@"held_after_budget" screen:screen elapsed:elapsed reason:reason];
    }
    else [self recordPhase:@"waiting" screen:screen elapsed:elapsed reason:reason];
    // outcomeScene intentionally stays nil: an unknown observation cannot
    // receive known protected-scene progress/recovery credit.
    return decision;
}
@end
