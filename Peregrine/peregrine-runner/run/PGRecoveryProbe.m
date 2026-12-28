#import "PGRecoveryProbe.h"
#import "PGRecoveryLedger.h"
#import "PGStepScreen.h"
#import "PGOverlayGate.h"
#import "PGEventLog.h"
#import "PGRecoveryIdentity.h"
#import "PGTreeIntegrity.h"

@implementation PGRecoveryProbe
{
    __weak PGEventLog *_log;
    NSString *_salt;
}
- (instancetype)initWithLog:(PGEventLog *)log
{
    if((self = [super init])) { _log = log; _salt = NSUUID.UUID.UUIDString; }
    return self;
}
- (void)tick
{
    if(_log.recovery.active) [_log recordEventType:@"recovery_tick" fields:nil];
}
- (void)observeScreen:(PGStepScreen *)screen decision:(PGOverlayDecision *)decision foreground:(BOOL)foreground
{
    BOOL outside = screen.outside || decision.action == PGOverlayActionForeground;
    NSString *scene = outside ? @"outside" : (decision.action != PGOverlayActionNone ? (decision.outcomeScene ?: @"protected_unknown") : @"ordinary");
    BOOL readable = screen.usePoints && !screen.hierarchyUnread && screen.nodes.count > 0 &&
        (screen.treeIntegrity==nil || screen.treeIntegrity.isValid);
    BOOL fresh = readable && ([screen.source isEqual:@"stub"] || screen.hierarchyInspected);
    NSDictionary *identity=[PGRecoveryIdentity evidenceForScreen:screen salt:_salt];
    [_log recordEventType:@"recovery_observation" fields:@{@"scene": scene, @"foreground": @(foreground),
        @"readable": @(readable), @"fresh": @(fresh), @"key": readable ? identity[@"key"] : @"", @"identity":identity[@"identity"],
        @"observation_id": screen.observationID ?: @"", @"capture_started_uptime": @(screen.captureStartedAt),
        @"source": screen.source ?: @"unknown"}];
}
- (void)observeUnavailable:(NSString *)scene foreground:(BOOL)foreground
{
    [_log recordEventType:@"recovery_observation" fields:@{@"scene": scene ?: @"unknown", @"foreground": @(foreground),
        @"readable": @NO, @"fresh": @NO, @"key": @"", @"observation_id": NSUUID.UUID.UUIDString,
        @"capture_started_uptime": @(NSProcessInfo.processInfo.systemUptime)}];
}
- (void)interrupt:(NSString *)reason
{
    [_log recordEventType:@"recovery_interruption" fields:@{@"reason": reason ?: @"preempted"}];
}
- (BOOL)shouldWaitForVerification
{
    if(!_log.recovery.awaitingObservation) return NO;
    [_log recordEventType:@"recovery_verification_wait" fields:nil];
    return YES;
}
- (void)finish { [_log recordEventType:@"recovery_finish" fields:nil]; }
@end
