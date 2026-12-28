#import "PGRecoveryLedger.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static const NSTimeInterval PGRecoveryObservationBudget = 15;
static const NSUInteger PGRecoverySampleBudget = 12;

@implementation PGRecoveryLedger
{
    NSMutableDictionary *_episode;
    NSDictionary *_observation;
    NSMutableArray<NSDictionary *> *_output;
    NSTimeInterval _started, _returned, _candidateAt;
    NSString *_candidate, *_candidateSource, *_candidateBasis, *_pendingAction;
    NSUInteger _candidateCount, _sameCount, _samples;
    BOOL _expectAction, _awaitingObservation, _activationPending;
    BOOL _conditionPersists;
    NSTimeInterval _lastCapture;
    NSMutableDictionary<NSString *, NSMutableSet *> *_restartPhases;
    NSMutableArray<NSString *> *_restartOrder;
    NSMutableSet<NSString *> *_consumedObservations;
    NSDictionary *_lastFinishedEpisode;
    NSString *_planningObservationID;
}
- (instancetype)init
{
    if((self = [super init]))
    {
        _restartPhases = [NSMutableDictionary dictionary];
        _restartOrder = [NSMutableArray array];
    }
    return self;
}
- (BOOL)active { @synchronized(self) { return _episode != nil; } }
- (BOOL)awaitingObservation { @synchronized(self) { return _episode != nil && _awaitingObservation; } }
- (NSDictionary *)currentEpisode { @synchronized(self) { return [_episode copy]; } }
- (NSDictionary *)lastFinishedEpisode { @synchronized(self) { return _lastFinishedEpisode; } }
- (NSString *)planningObservationID { @synchronized(self) { return _planningObservationID; } }
- (NSString *)text:(id)value { return [value isKindOfClass:NSString.class] ? value : @""; }
- (NSString *)identityBasis:(NSDictionary *)event
{
    // Missing is the old wire contract. Explicit malformed/unknown is never legacy.
    id fields=event[@"identity"];
    if(fields==nil) return @"legacy";
    if(![fields isKindOfClass:NSDictionary.class] || [fields count]!=5) return @"unknown";
    id qualified=fields[@"origin_qualified"];
    if(![qualified isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)qualified)!=CFBooleanGetTypeID()) return @"unknown";
    for(NSString *name in @[@"version",@"anchors",@"controls"])
    {
        id value=fields[name];
        if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
           CFNumberIsFloatType((__bridge CFNumberRef)value) || [value longLongValue]<0) return @"unknown";
    }
    if(![fields[@"version"] isEqual:@1]) return @"unknown";
    NSString *basis=[self text:fields[@"basis"]];
    if([basis isEqual:@"named_interactive"] && [fields[@"anchors"] isEqual:@0] && [fields[@"controls"] unsignedIntegerValue]>0) return basis;
    if([basis isEqual:@"anchored_content"] && ![qualified boolValue] && [[self text:event[@"source"]] isEqual:@"snapshot"] &&
       [fields[@"anchors"] unsignedIntegerValue]>=2 && [fields[@"controls"] unsignedIntegerValue]>0) return basis;
    return @"unknown";
}
- (void)emit:(NSString *)stage extra:(NSDictionary *)extra
{
    NSMutableDictionary *event = [_episode mutableCopy];
    event[@"event_type"] = @"recovery_episode";
    event[@"stage"] = stage;
    [event addEntriesFromDictionary:extra ?: @{}];
    [_output addObject:event];
}
- (void)finish:(NSString *)result reason:(NSString *)reason at:(NSTimeInterval)now
{
    if(!self.active) return;
    [self emit:@"finished" extra:@{@"result": result, @"reason": reason,
        @"duration_ms": @((NSInteger)(MAX(0, now - _started) * 1000)), @"samples": @(_samples)}];
    _lastFinishedEpisode = [_output.lastObject copy];
    _episode = nil; _pendingAction = nil; _awaitingObservation = NO; _expectAction = NO; _activationPending = NO;
    _candidate = nil; _candidateCount = 0; _sameCount = 0;
}
- (void)begin:(NSString *)source reason:(NSString *)reason at:(NSTimeInterval)now
{
    [self finish:@"unknown" reason:@"superseded" at:now];
    _started = now; _returned = 0; _samples = 0; _lastCapture = 0; _conditionPersists = NO;
    _planningObservationID=nil;
    _consumedObservations = [NSMutableSet set];
    _episode = [@{@"episode_id": NSUUID.UUID.UUIDString, @"source": source.length ? source : @"unspecified",
        @"trigger": reason.length ? reason : @"unspecified", @"attempts": @0,
        @"origin_observation_id": [self text:_observation[@"observation_id"]],
        @"origin_source": [self text:_observation[@"source"]],
        @"origin_key": [self text:_observation[@"key"]],
        @"origin_scene": [self text:_observation[@"scene"]],
        @"origin_readable": @([_observation[@"readable"] boolValue] && [_observation[@"fresh"] boolValue] &&
            [_observation[@"foreground"] boolValue] && [_observation[@"capture_started_uptime"] doubleValue] <= now &&
            now - [_observation[@"capture_started_uptime"] doubleValue] <= 5)} mutableCopy];
    if(_observation[@"identity"]!=nil)
    {
        _episode[@"origin_identity_basis"]=[self identityBasis:_observation];
        _episode[@"origin_identity_qualified"]=@(![_episode[@"origin_identity_basis"] isEqual:@"unknown"] &&
            [_observation[@"identity"][@"origin_qualified"] boolValue]);
    }
    [self emit:@"started" extra:nil];
}
- (void)attempt:(NSDictionary *)extra
{
    _episode[@"attempts"] = @([_episode[@"attempts"] unsignedIntegerValue] + 1);
    _candidate = nil; _candidateCount = 0; _sameCount = 0;
    [self emit:@"attempt" extra:extra];
}
- (void)returnedAt:(NSTimeInterval)now
{
    _returned = now; _awaitingObservation = YES;
    [self emit:@"commands_returned" extra:@{@"result": @"unknown"}];
}
- (BOOL)consumeRestartPhase:(NSString *)phase identifier:(NSString *)identifier
{
    if(identifier.length == 0) return NO;
    NSMutableSet *phases = _restartPhases[identifier];
    if([phase isEqual:@"attempt"] && phases == nil)
    {
        if(_restartOrder.count >= 128)
        {
            [_restartPhases removeObjectForKey:_restartOrder.firstObject]; [_restartOrder removeObjectAtIndex:0];
        }
        phases = [NSMutableSet set]; _restartPhases[identifier] = phases; [_restartOrder addObject:identifier];
    }
    if(phases == nil || [phases containsObject:phase]) return NO;
    [phases addObject:phase]; return YES;
}
- (NSArray<NSDictionary *> *)consumeEvent:(NSDictionary *)event uptime:(NSTimeInterval)now
{
    @synchronized(self)
    {
        return [self consumeEventLocked:event uptime:now];
    }
}
- (NSArray<NSDictionary *> *)consumeEventLocked:(NSDictionary *)event uptime:(NSTimeInterval)now
{
    _output = [NSMutableArray array];
    NSString *type = [self text:event[@"event_type"]];
    id restartStarted = event[@"injection_started_uptime"];
    BOOL numericStart = [restartStarted isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)restartStarted) != CFBooleanGetTypeID();
    NSTimeInterval restartBegan = numericStart ? [restartStarted doubleValue] : 0;
    BOOL deferredRestart = [type isEqual:@"app_restart"] && [[self text:event[@"phase"]] isEqual:@"attempt"] &&
        isfinite(restartBegan) && restartBegan > 0 && restartBegan <= now;
    // Bind a delayed lifecycle fact to its existing request before expiring that
    // episode; expiring first would create overlapping replacement episodes.
    if(self.active && now - _started >= PGRecoveryObservationBudget && !deferredRestart)
        [self finish:@"unknown" reason:@"observation_time_budget" at:now];
    if([type isEqual:@"hang_detected"])
    {
        [self begin:[self text:event[@"reason"]] reason:@"recovery_request" at:now];
        _expectAction = YES;
    }
    else if([type isEqual:@"recovery_interruption"] || [type isEqual:@"task_end"] || [type isEqual:@"recovery_finish"])
    {
        [self finish:[type isEqual:@"recovery_interruption"] ? @"interrupted" : @"unknown"
            reason:[type isEqual:@"recovery_interruption"] ? [self text:event[@"reason"]] : @"run_ended" at:now];
        _observation = nil;
    }
    else if([type isEqual:@"recovery_attempt"])
    {
        NSString *phase = [self text:event[@"phase"]];
        if([phase isEqual:@"attempt"])
        {
            if(!self.active) [self begin:[self text:event[@"source"]] reason:@"foreground_return" at:now];
            _activationPending = YES;
            [self attempt:@{@"action_type": @"ACTIVATE"}];
        }
        else if(self.active && _activationPending)
        {
            _activationPending = NO;
            if([phase isEqual:@"commands_returned"]) [self returnedAt:now];
            else if([phase isEqual:@"execution_failed"]) [self finish:@"failed" reason:@"activation_failed" at:now];
        }
    }
    else if([type isEqual:@"app_restart"])
    {
        NSString *phase = [self text:event[@"phase"]], *identifier = [self text:event[@"restart_id"]];
        if([self consumeRestartPhase:phase identifier:identifier])
        {
            if([phase isEqual:@"attempt"])
            {
                // New restart facts are emitted only after the first lifecycle
                // call returns/throws. Preserve that call's elapsed cost while
                // replaying old logs without a start field exactly as before.
                NSTimeInterval began = deferredRestart ? restartBegan : now;
                if(!self.active || [_episode[@"restart_id"] length] > 0)
                    [self begin:[self text:event[@"source"]] reason:@"lifecycle_restart" at:began];
                _episode[@"restart_id"] = identifier;
                _episode[@"restart_source"] = [self text:event[@"source"]];
                [self attempt:@{@"action_type": @"RESTART", @"restart_id": identifier}];
            }
            else if([_episode[@"restart_id"] isEqual:identifier])
            {
                if([phase isEqual:@"commands_returned"])
                {
                    [self returnedAt:now];
                    if([@[@"remote_command", @"scheduled_case", @"scene_queue", @"preference_command"] containsObject:_episode[@"restart_source"]])
                        [self finish:@"interrupted" reason:@"commanded_lifecycle" at:now];
                }
                else if([phase isEqual:@"execution_failed"]) [self finish:@"failed" reason:@"lifecycle_failed" at:now];
            }
        }
        if(deferredRestart && self.active && now - _started >= PGRecoveryObservationBudget)
            [self finish:@"unknown" reason:@"observation_time_budget" at:now];
    }
    else if([type isEqual:@"action_start"])
    {
        NSDictionary *action = [event[@"action"] isKindOfClass:NSDictionary.class] ? event[@"action"] : @{};
        NSString *act = [self text:action[@"type"]], *scene = [self text:event[@"scene"]];
        NSString *source = [self text:event[@"recovery_source"]];
        BOOL automatic = source.length && act.length && ![act isEqual:@"WAIT"];
        BOOL protected = [@[@"image", @"overlay", @"outside"] containsObject:scene];
        if(automatic && !self.active) [self begin:source reason:@"automatic_action" at:now];
        if(protected && act.length && ![act isEqual:@"WAIT"] && !self.active)
            [self begin:scene reason:@"protected_exit" at:now];
        if(self.active && (_expectAction || protected || automatic))
        {
            _expectAction = NO; _pendingAction = [self text:action[@"action_id"]];
            if(![act isEqual:@"RESTART"]) [self attempt:@{@"action_type": act, @"action_id": _pendingAction}];
        }
        else if(self.active && ![act isEqual:@"RESTART"])
            [self finish:@"interrupted" reason:@"unrelated_action" at:now];
    }
    else if([type isEqual:@"action_end"] && self.active && _pendingAction != nil)
    {
        NSString *result = [self text:event[@"result"]];
        if([@[@"success", @"intentional", @"app_not_foreground", @"intentional_not_foreground"] containsObject:result])
        {
            [self returnedAt:now];
        }
        else [self finish:[result isEqual:@"skipped"] ? @"interrupted" : @"failed" reason:result at:now];
        _pendingAction = nil;
    }
    else if([type isEqual:@"recovery_observation"])
    {
        _planningObservationID=nil;
        _observation = [event copy];
        if(self.awaitingObservation)
        {
            NSString *identifier = [self text:event[@"observation_id"]];
            BOOL fresh = [event[@"fresh"] boolValue] && identifier.length && ![_consumedObservations containsObject:identifier] &&
                [event[@"capture_started_uptime"] doubleValue] > MAX(_returned, _lastCapture) &&
                [event[@"capture_started_uptime"] doubleValue] <= now;
            if(identifier.length) [_consumedObservations addObject:identifier];
            NSTimeInterval captured = [event[@"capture_started_uptime"] doubleValue];
            if(captured <= now) _lastCapture = MAX(_lastCapture, captured);
            _samples += 1;
            BOOL readable = [event[@"readable"] boolValue] && fresh && [event[@"foreground"] boolValue];
            NSString *key = [self text:event[@"key"]], *scene = [self text:event[@"scene"]];
            NSString *basis=[self identityBasis:event];
            BOOL ordinary = readable && [scene isEqual:@"ordinary"] && key.length > 0 && ![basis isEqual:@"unknown"];
            if(ordinary) _planningObservationID=[identifier copy];
            _conditionPersists = [scene isEqual:@"outside"] || (readable && ![scene isEqual:@"ordinary"] && ![scene isEqual:@"protected_unknown"]);
            NSString *originScene = _episode[@"origin_scene"];
            BOOL knownProtected = [@[@"image_preview", @"ad", @"paywall", @"form", @"review", @"share"] containsObject:originScene];
            BOOL knownOrigin = [_episode[@"origin_readable"] boolValue] && [_episode[@"origin_key"] length] > 0 &&
                ![_episode[@"origin_identity_basis"] isEqual:@"unknown"] &&
                ([originScene isEqual:@"ordinary"] || knownProtected);
            NSString *originSource=[self text:_episode[@"origin_source"]];
            NSString *observedSource=[self text:event[@"source"]];
            // Producer-local keys may differ for the same UI (e.g. UIButton
            // versus Button). Two stable destination captures do not establish
            // comparability with the origin. Legacy source-less observations
            // retain only their original, explicitly legacy wire contract.
            BOOL comparable=(originSource.length && ![originSource isEqual:@"unknown"] &&
                [originSource isEqual:observedSource]) ||
                (!originSource.length && !observedSource.length && [basis isEqual:@"legacy"] &&
                 _episode[@"origin_identity_basis"]==nil);
            BOOL left = knownOrigin && ![key isEqual:_episode[@"origin_key"]] &&
                (![originScene isEqual:@"ordinary"] || comparable);
            if(knownOrigin && knownProtected && ordinary) left = YES;
            // A positive outside observation can establish the condition being escaped,
            // even when the system provides no readable semantic tree for its content.
            if([_episode[@"origin_scene"] isEqual:@"outside"] && ordinary) left = YES;
            BOOL auxiliary=[basis isEqual:@"anchored_content"] || [_episode[@"origin_identity_basis"] isEqual:@"anchored_content"];
            if(auxiliary && !(knownOrigin && knownProtected && [_episode[@"origin_identity_qualified"] boolValue] &&
               ![_episode[@"origin_identity_basis"] isEqual:@"anchored_content"]) &&
               ![originScene isEqual:@"outside"]) left=NO;
            if(ordinary && left)
            {
                NSString *source=[self text:event[@"source"]];
                if(![_candidate isEqual:key] || ((! [basis isEqual:@"legacy"] || ![_candidateBasis isEqual:@"legacy"]) &&
                    (![_candidateBasis isEqual:basis] || ![_candidateSource isEqual:source])))
                { _candidate = key; _candidateCount = 0; _candidateAt = captured; }
                _candidateBasis=basis; _candidateSource=source;
                _candidateCount += 1; _sameCount = 0;
                if(_candidateCount >= 2 && captured - _candidateAt >= 0.5)
                {
                    if(event[@"identity"]!=nil) _episode[@"confirmation_identity_basis"]=basis;
                    [self finish:@"recovered" reason:@"confirmed_observed_exit" at:now];
                }
            }
            else
            {
                _candidate = nil; _candidateCount = 0;
                _sameCount = ordinary && knownOrigin && comparable && [key isEqual:_episode[@"origin_key"]] ? _sameCount + 1 : 0;
                if(_sameCount >= 4 && captured - _returned >= 1)
                    [self finish:@"not_recovered" reason:@"original_state_persists" at:now];
            }
            if(self.active && _samples >= PGRecoverySampleBudget)
                [self finish:_conditionPersists ? @"not_recovered" : @"unknown" reason:@"observation_sample_budget" at:now];
        }
    }
    else if([type isEqual:@"recovery_verification_wait"] && self.active)
        [self emit:@"verification_wait" extra:nil];
    return [_output copy];
}
@end
