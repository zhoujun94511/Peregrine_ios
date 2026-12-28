#import "PGPaywallExit.h"
#import <math.h>

@implementation PGPaywallExit
{
    NSUInteger _stage, _closes, _backs, _restarts, _absent;
    NSMutableSet<NSString *> *_issuedExits;
    NSString *_lastObservation;
    NSTimeInterval _lastCapture, _returnedAt;
    BOOL _returned;
    NSUInteger _settlementSamples, _persistentSamples;
    BOOL _skipIssuingObservation;
    NSString *_settlementObservation;
    NSTimeInterval _settlementCapture, _finalRequestCapture;
    BOOL _returnedWithoutExit;
}
- (instancetype)init { if((self=[super init])) [self reset]; return self; }
- (void)reset
{
    BOOL returnedWithoutExit=_returnedWithoutExit;
    _stage=_closes=_backs=_restarts=_absent=0; _active=NO;
    _issuedExits=[NSMutableSet new]; _lastObservation=nil;
    _lastCapture=_returnedAt=0; _returned=NO; _fields=@{};
    _requestedExit=nil;
    _settlementSamples=_persistentSamples=0; _skipIssuingObservation=NO;
    _settlementObservation=nil; _settlementCapture=_finalRequestCapture=0; _endReason=nil;
    _returnedWithoutExit=returnedWithoutExit;
}
- (void)noteRestartIssuedWithoutExit {_returnedWithoutExit=YES;}
- (BOOL)returnedWithoutExitAfterRestart {return _returnedWithoutExit;}
- (void)clearReturnedWithoutExit {_returnedWithoutExit=NO;}
- (void)exhaustReturnedVisit
{
    _active=YES; _stage=3; _returnedWithoutExit=NO;
    _endReason=@"paywall_exit_exhausted";
    _fields=@{@"phase":@"exhausted",@"basis":@"returned_without_exit_after_restart",
        @"budget_unit":@"issued_request",@"end_reason":_endReason,
        @"close_requests":@(_closes),@"back_requests":@(_backs),@"restart_requests":@(_restarts)};
}
- (void)suspend { _returned=NO; _absent=0; _persistentSamples=0; }
- (void)noteCommandReturnedAt:(NSTimeInterval)returnedAt
{
    if(isfinite(returnedAt) && returnedAt>=_lastCapture)
    { _returned=YES; _returnedAt=MAX(_returnedAt,returnedAt); }
}
- (void)observeSettlementScene:(NSString *)scene observationID:(NSString *)identifier
                     captured:(NSTimeInterval)captured readable:(BOOL)readable
{
    if(!_active || _stage<3 || _endReason) return;
    if(_skipIssuingObservation) {_skipIssuingObservation=NO; return;}
    _settlementSamples++;
    // Valid capture metadata advances the barrier even when content is unreadable.
    // Readability is required separately before interpreting page semantics.
    BOOL newer=identifier.length && isfinite(captured) && captured>0 &&
        ![identifier isEqual:_settlementObservation] && captured>MAX(_settlementCapture,MAX(_finalRequestCapture,_returnedAt));
    BOOL fresh=readable && newer;
    if(newer) {_settlementObservation=[identifier copy]; _settlementCapture=captured;}
    _persistentSamples=fresh && [scene isEqual:@"paywall"] ? _persistentSamples+1 : 0;
    if(_persistentSamples>=2 && captured-MAX(_finalRequestCapture,_returnedAt)>=1.0)
        _endReason=@"paywall_exit_exhausted";
    else if(_settlementSamples>=12) _endReason=@"paywall_exit_unverified";
    NSMutableDictionary *fields=[_fields mutableCopy];
    fields[@"settlement_samples"]=@(_settlementSamples);
    fields[@"persistent_samples"]=@(_persistentSamples);
    if(_endReason) fields[@"end_reason"]=_endReason;
    _fields=fields;
}
- (void)stopBeforeCompetingRestart
{
    if(!_active || _stage<3 || _endReason) return;
    _endReason=@"paywall_exit_unverified";
    NSMutableDictionary *fields=[_fields mutableCopy];
    fields[@"end_reason"]=_endReason;fields[@"settlement_end_basis"]=@"competing_restart_after_final_request";
    _fields=fields;
}
- (BOOL)acceptObservation:(NSString *)identifier captured:(NSTimeInterval)captured readable:(BOOL)readable
{
    if(!readable) return NO;
    // Legacy observations cannot prove freshness. Preserve only the old
    // finite BACK/restart behavior for those callers.
    if(!identifier.length || !isfinite(captured) || captured<=0) return YES;
    if([identifier isEqual:_lastObservation] || [identifier isEqual:_settlementObservation] ||
       captured<=MAX(_settlementCapture,MAX(_lastCapture,_returnedAt))) return NO;
    _lastObservation=[identifier copy]; _lastCapture=captured; return YES;
}
- (BOOL)observeAbsence:(NSString *)identifier captured:(NSTimeInterval)captured readable:(BOOL)readable
{
    _returned=NO;
    if(!identifier.length || !isfinite(captured) || captured<=0) return NO;
    if(![self acceptObservation:identifier captured:captured readable:readable]) return NO;
    _absent++; return _absent>=2;
}
- (NSString *)actionForExit:(PGElementNode *)exit observationID:(NSString *)identifier
                  captured:(NSTimeInterval)captured readable:(BOOL)readable allowsRestart:(BOOL)allowsRestart
{
    return [self actionForExit:exit navigationExit:nil observationID:identifier captured:captured readable:readable allowsRestart:allowsRestart];
}
- (NSString *)exitKey:(PGElementNode *)exit
{
    if(!exit) return nil;
    NSString *(^normalized)(NSString *)=^NSString *(NSString *s) {
        return [[s ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    };
    NSArray *identity=@[normalized(exit.type),normalized(exit.identifier),normalized(exit.label)];
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:identity options:0 error:NULL] encoding:NSUTF8StringEncoding];
}
- (BOOL)hasAttemptedExit:(PGElementNode *)exit {return [_issuedExits containsObject:[self exitKey:exit]];}
- (NSString *)actionForExit:(PGElementNode *)exit navigationExit:(PGElementNode *)navigationExit
             observationID:(NSString *)identifier captured:(NSTimeInterval)captured
                  readable:(BOOL)readable allowsRestart:(BOOL)allowsRestart
{
    NSInteger priorAbsent=_absent;
    _active=YES; _absent=0; _requestedExit=nil;
    BOOL fresh=[self acceptObservation:identifier captured:captured readable:readable];
    BOOL bonus=fresh && identifier.length && isfinite(captured) && captured>0 && _returned;
    NSString *key=[self exitKey:exit];
    NSString *action=@"",*phase=@"wait",*basis=@"stale_or_unread_observation";
    NSString *navigationMethod=@"none";
    if(fresh && _stage>=3 && priorAbsent>=1 && exit && _closes==0 && ![_issuedExits containsObject:key])
    {
        // Restart visibly reached a non-paywall screen before a new promo/paywall with an explicit close button
        // appeared: allow one bounded explicit close attempt before terminating the run.
        action=@"CLICK"; phase=@"close_requested"; basis=@"post_restart_explicit_exit";
        _requestedExit=exit;
        _closes++; [_issuedExits addObject:key];
        _returned=NO;
        _finalRequestCapture=captured; _settlementObservation=identifier; _settlementCapture=captured;
        _skipIssuingObservation=YES; _persistentSamples=0;
    }
    else if(fresh && _stage<3)
    {
        if(exit && (_stage==0 || (bonus && _closes<2 && ![_issuedExits containsObject:key])))
        {
            action=@"CLICK"; phase=@"close_requested"; basis=_stage==0 ? @"initial_exit" : @"fresh_exit_after_return";
            _requestedExit=exit;
            _closes++; [_issuedExits addObject:key]; if(_stage==0) _stage=1;
        }
        else if(_stage<2)
        {
            BOOL control=bonus && navigationExit && ![self hasAttemptedExit:navigationExit];
            action=control ? @"CLICK" : @"BACK"; phase=@"back_requested";
            basis=control ? @"fresh_back_after_return" : @"finite_ladder";
            navigationMethod=control ? @"control" : @"gesture";
            if(control) {_requestedExit=navigationExit;key=[self exitKey:navigationExit];[_issuedExits addObject:key];}
            _backs++; _stage++;
        }
        else
        {
            _stage=3;
            _finalRequestCapture=isfinite(captured) ? captured : 0;
            _settlementObservation=[identifier copy]; _settlementCapture=_finalRequestCapture;
            _skipIssuingObservation=YES;
            if(allowsRestart) {action=@"RESTART"; phase=@"restart_requested"; basis=@"finite_ladder"; _restarts++;}
            else {phase=@"exhausted"; basis=@"restart_disabled";}
        }
        if(action.length) _returned=NO;
    }
    else if(fresh) {phase=@"exhausted"; basis=@"request_budget_exhausted";}
    _fields=@{@"phase":phase,@"basis":basis,@"budget_unit":@"issued_request",
        @"navigation_method":navigationMethod,
        @"close_requests":@(_closes),@"back_requests":@(_backs),@"restart_requests":@(_restarts),
        @"fresh_after_return":@(bonus),@"observation_id":identifier ?: @"",@"capture_started_at":@(isfinite(captured)?captured:0),
        @"exit_key":key ?: @""};
    return action;
}
@end
