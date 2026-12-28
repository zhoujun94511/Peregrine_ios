#import "PGPerfSampler.h"

static const NSTimeInterval PGPerfIntervalSeconds = 1;
static const NSTimeInterval PGPerfWaitSeconds = 1.25;

static NSInteger PGThermalRank(NSString *state)
{
    NSUInteger rank = [@[@"nominal", @"fair", @"serious", @"critical"] indexOfObject:state ?: @""];
    return rank == NSNotFound ? -1 : (NSInteger)rank;
}

@implementation PGPerfSampler
{
    BOOL _enabled;
    BOOL _inFlight;
    NSUInteger _requestGeneration;
    PGStubClient *_client;
    NSInteger _port;
    PGEventLog *_log;
    NSTimeInterval _lastSampleUptime;
    NSInteger _samples;
    NSInteger _missed;
    uint64_t _peakBytes;
    NSInteger _peakSample;
    NSInteger _mainMaxMillis;
    NSInteger _mainSlow;
    NSInteger _memoryWarnings;
    NSString *_thermalMax;
    NSInteger _fpsSamples;
    double _fpsSum;
    double _fpsMin;
    NSInteger _lowFpsFrames;
}

- (instancetype)initWithEnabled:(BOOL)enabled client:(PGStubClient *)client port:(NSInteger)port log:(PGEventLog *)log
{
    self = [super init];
    if(self != nil)
    {
        _enabled = enabled && port > 0;
        _client = client;
        _port = port;
        _log = log;
        _thermalMax = @"";
        if(_enabled)
        {
            NSLog(@"perf sampling on port %ld", (long)port);
        }
    }
    return self;
}

- (void)sampleWithStubAlive:(BOOL)stubAlive
{
    if(!stubAlive || _port <= 0)
    {
        return;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSUInteger gen = 0;
    @synchronized(self)
    {
        if(!_enabled)
        {
            _enabled = YES;
            NSLog(@"perf sampling activated on port %ld", (long)_port);
        }
        if(_inFlight)
        {
            if(now - _lastSampleUptime >= PGPerfWaitSeconds)
            {
                _missed += 1;
                _inFlight = NO;
            }
            else
            {
                return;
            }
        }
        if(_lastSampleUptime > 0 && (now - _lastSampleUptime) < PGPerfIntervalSeconds)
        {
            return;
        }
        _lastSampleUptime = now;
        _inFlight = YES;
        _requestGeneration += 1;
        gen = _requestGeneration;
    }
    [_client fetchPerfOnPort:_port completion:^(NSDictionary *sample) {
        [self ingestSample:sample generation:gen];
    }];
}

- (void)ingestSample:(NSDictionary *)sample generation:(NSUInteger)generation
{
    @synchronized(self)
    {
        // Ignore stale completions from requests that already timed out in sampleWithStubAlive:.
        if(generation != _requestGeneration)
        {
            return;
        }
        _inFlight = NO;
        if(sample == nil)
        {
            _missed += 1;
            return;
        }
        _samples += 1;
        uint64_t bytes = [sample[@"footprint_bytes"] unsignedLongLongValue];
        if(bytes > _peakBytes)
        {
            _peakBytes = bytes;
            _peakSample = _samples;
        }
        _mainMaxMillis = MAX(_mainMaxMillis, [sample[@"main_max_ms"] integerValue]);
        _mainSlow += [sample[@"main_slow"] integerValue];
        _memoryWarnings += [sample[@"memory_warnings"] integerValue];
        id thermal = sample[@"thermal_state"];
        if([thermal isKindOfClass:[NSString class]] && PGThermalRank(thermal) > PGThermalRank(_thermalMax))
        {
            _thermalMax = thermal;
        }
        NSMutableDictionary *record = [sample mutableCopy];
        id cpu = sample[@"cpu_percent"];
        if([cpu isKindOfClass:[NSNumber class]])
        {
            // The stub sends one decimal, but parsing turns it into a double that serializes as 6.4000000000000004.
            record[@"cpu_percent"] = [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.1f", [cpu doubleValue]]
                                                                        locale:@{NSLocaleDecimalSeparator: @"."}];
        }
        id fps = sample[@"fps"];
        if([fps isKindOfClass:[NSNumber class]])
        {
            double fpsVal = [fps doubleValue];
            if(fpsVal > 0)
            {
                _fpsSamples += 1;
                _fpsSum += fpsVal;
                if(_fpsSamples == 1 || fpsVal < _fpsMin) _fpsMin = fpsVal;
            }
            record[@"fps"] = [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.1f", fpsVal]
                                                               locale:@{NSLocaleDecimalSeparator: @"."}];
        }
        _lowFpsFrames += [sample[@"low_fps_frames"] integerValue];
        [_log recordEventType:@"perf" fields:@{@"perf": record}];
    }
}

- (NSString *)line
{
    @synchronized(self)
    {
        if(!_enabled)
        {
            return nil;
        }
        NSString *base = [NSString stringWithFormat:@"perf samples %ld peak_mb %.1f peak_sample %ld main_max_ms %ld main_slow %ld memory_warnings %ld thermal_max %@ missed %ld",
                (long)_samples, _peakBytes / 1048576.0, (long)_peakSample, (long)_mainMaxMillis, (long)_mainSlow,
                (long)_memoryWarnings, _thermalMax.length > 0 ? _thermalMax : @"none", (long)_missed];
        if(_fpsSamples > 0)
        {
            return [base stringByAppendingFormat:@" fps_avg %.1f fps_min %.1f low_fps_frames %ld",
                    _fpsSum / (double)_fpsSamples, _fpsMin, (long)_lowFpsFrames];
        }
        return base;
    }
}

- (NSDictionary *)fields
{
    @synchronized(self)
    {
        if(!_enabled)
        {
            return @{};
        }
        NSMutableDictionary *perf = [@{
            @"samples": @(_samples),
            @"peak_bytes": @(_peakBytes),
            @"peak_sample": @(_peakSample),
            @"main_max_ms": @(_mainMaxMillis),
            @"main_slow": @(_mainSlow),
            @"memory_warnings": @(_memoryWarnings),
            @"thermal_max": _thermalMax,
            @"missed": @(_missed)
        } mutableCopy];
        if(_fpsSamples > 0)
        {
            perf[@"fps_avg"] = @(round((_fpsSum / (double)_fpsSamples) * 10.0) / 10.0);
            perf[@"fps_min"] = @(round(_fpsMin * 10.0) / 10.0);
            perf[@"low_fps_frames"] = @(_lowFpsFrames);
        }
        return @{@"perf": perf};
    }
}

@end
