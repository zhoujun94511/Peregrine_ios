#import "PGActionTiming.h"

@implementation PGActionTiming
{
    NSTimeInterval (^_clock)(void);
    NSTimeInterval _started;
    NSTimeInterval _phaseStarted;
    NSTimeInterval _diagnosticSeconds;
    NSMutableDictionary<NSString *, NSNumber *> *_seconds;
    BOOL _finished;
    NSTimeInterval _finishedAt;
}

- (instancetype)init
{
    return [self initWithClock:^NSTimeInterval { return NSProcessInfo.processInfo.systemUptime; }];
}

- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock
{
    self = [super init];
    if(self != nil)
    {
        _clock = [clock copy];
        _started = _clock();
        _seconds = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)closePhaseAt:(NSTimeInterval)now
{
    if(_currentPhase.length > 0)
    {
        _seconds[_currentPhase] = @([_seconds[_currentPhase] doubleValue] + MAX(0, now - _phaseStarted));
    }
}

- (void)beginPhase:(NSString *)phase
{
    if(_finished || phase.length == 0) return;
    NSTimeInterval now = _clock();
    [self closePhaseAt:now];
    _currentPhase = [phase copy];
    // Keep synchronous diagnostic writes out of the next phase's duration.
    @try
    {
        if(self.willBeginPhase != nil) self.willBeginPhase(phase);
    }
    @finally
    {
        // A failed diagnostic never entered the transport either. Keep its
        // elapsed time out of injection even when the callback throws.
        _phaseStarted = _clock();
        _diagnosticSeconds += MAX(0, _phaseStarted - now);
    }
}

- (void)finish
{
    if(_finished) return;
    NSTimeInterval now = _clock();
    _finishedAt = now;
    [self closePhaseAt:now];
    _durationMillis = (NSInteger)llround(MAX(0, now - _started - _diagnosticSeconds) * 1000.0);
    _finished = YES;
}

- (NSInteger)wallElapsedMillis
{
    return (NSInteger)floor(MAX(0, (_finished ? _finishedAt : _clock()) - _started) * 1000.0);
}

- (void)resumePhaseWithoutDiagnostic:(NSString *)phase
{
    if(_finished || phase.length == 0) return;
    NSTimeInterval now = _clock();
    [self closePhaseAt:now];
    _currentPhase = [phase copy];
    _phaseStarted = now;
}

- (NSDictionary *)fields
{
    NSMutableDictionary *phases = [NSMutableDictionary dictionary];
    NSString *slowest = @"";
    NSTimeInterval longest = -1;
    for(NSString *phase in [_seconds.allKeys sortedArrayUsingSelector:@selector(compare:)])
    {
        NSTimeInterval seconds = [_seconds[phase] doubleValue];
        phases[phase] = @((NSInteger)llround(seconds * 1000.0));
        if(seconds > longest)
        {
            longest = seconds;
            slowest = phase;
        }
    }
    NSMutableDictionary *fields = [@{@"phases_ms": phases, @"slowest_phase": slowest,
                                     @"diagnostic_overhead_ms": @((NSInteger)llround(_diagnosticSeconds * 1000.0))} mutableCopy];
    if(self.failurePhase.length > 0) fields[@"failure_phase"] = self.failurePhase;
    return fields;
}

@end
