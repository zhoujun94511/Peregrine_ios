#import "PGStubWatch.h"
#import <CoreFoundation/CoreFoundation.h>

static const NSInteger PGStubEmptyTreeLimit = 5;
static const NSTimeInterval PGStubReprobeSeconds = 4;
static const NSTimeInterval PGStubRestartWarmupSeconds = 2.5;
static const NSTimeInterval PGStubDefaultReconnectCooldownSeconds = 30.0;
static const NSTimeInterval PGStubReconnectProbeSeconds = 1.2;

@implementation PGStubWatch
{
    PGStubClient *_client;
    NSInteger _port;
    NSString *_bundleID;
    NSInteger _emptyTrees;
    NSString *_selectionReason;
    NSDictionary *_capabilities;
    NSDictionary *_features;
    NSInteger _protocolVersion;
    BOOL _everVerified;
    NSTimeInterval _lastReconnectAttempt;
    NSString *_targetVersion;
}
@synthesize targetVersion = _targetVersion;

- (instancetype)initWithClient:(PGStubClient *)client port:(NSInteger)port bundleID:(NSString *)bundleID
{
    self = [super init];
    if(self != nil)
    {
        _client = client;
        _port = port;
        _bundleID = [bundleID copy];
        _reconnectCooldownSeconds = PGStubDefaultReconnectCooldownSeconds;
    }
    return self;
}

- (BOOL)probeAtLaunch
{
    _capabilities = nil;
    _features = nil;
    _protocolVersion = 1;
    _selectionReason = _port > 0 ? @"probe_failed" : @"port_disabled";
    _alive = _port > 0 && [self probeWithin:6] && [self ownedByTarget];
    if(_alive)
    {
        _everVerified = YES;
    }
    _emptyTrees = 0;
    return _alive;
}

- (BOOL)reprobeAfterRestart
{
    if(_port <= 0 || (!_alive && !_everVerified))
    {
        return _alive;
    }
    _emptyTrees = 0;
    BOOL ok = [self probeWithin:PGStubRestartWarmupSeconds] && [self ownedByTarget];
    _alive = ok;
    if(ok)
    {
        _everVerified = YES;
        _selectionReason = @"reprobed_after_restart";
    }
    else
    {
        _selectionReason = @"restart_reprobe_failed";
        _lastReconnectAttempt = NSProcessInfo.processInfo.systemUptime;
    }
    return _alive;
}

- (BOOL)attemptReconnectIfEligible
{
    if(_alive || !_everVerified || _port <= 0)
    {
        return NO;
    }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if(_lastReconnectAttempt > 0 && (now - _lastReconnectAttempt) < _reconnectCooldownSeconds)
    {
        return NO;
    }
    _lastReconnectAttempt = now;
    if([self probeWithin:PGStubReconnectProbeSeconds] && [self ownedByTarget])
    {
        _alive = YES;
        _emptyTrees = 0;
        _selectionReason = @"reconnected";
        NSLog(@"stub reconnected on port %ld", (long)_port);
        return YES;
    }
    return NO;
}

- (NSDictionary *)diagnostics
{
    NSMutableDictionary *fields=[@{@"diagnostics_version":@1, @"stub_alive":@(_alive),
        @"port_enabled":_port > 0 ? @YES : @NO, @"selection_reason":_selectionReason ?: @"not_probed"} mutableCopy];
    if(_capabilities.count) fields[@"capabilities"]=_capabilities;
    if(_protocolVersion > 1) fields[@"protocol_version"]=@(_protocolVersion);
    if(_features.count) fields[@"features"]=_features;
    return fields;
}

- (BOOL)ownedByTarget
{
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    NSLock *replyLock = [[NSLock alloc] init];
    __block NSDictionary *receivedInfo = nil;
    __block BOOL finished = NO;
    [_client fetchAppInfoOnPort:_port completion:^(NSDictionary *result) {
        [replyLock lock];
        if(!finished)
        {
            receivedInfo = result;
        }
        [replyLock unlock];
        dispatch_semaphore_signal(gate);
    }];
    BOOL received = dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC))) == 0;
    [replyLock lock];
    finished = YES;
    NSDictionary *info = received ? receivedInfo : nil;
    [replyLock unlock];
    NSString *owner = [info[@"bundle_id"] isKindOfClass:[NSString class]] ? info[@"bundle_id"] : @"";
    if(owner.length == 0)
    {
        _selectionReason = @"ownership_unavailable";
        NSLog(@"stub app_info unavailable on port %ld, stub not verified", (long)_port);
        return NO;
    }
    if(_bundleID.length > 0 && ![owner isEqualToString:_bundleID])
    {
        _selectionReason = @"ownership_mismatch";
        NSLog(@"stub port %ld belongs to %@, not %@; stub not used", (long)_port, owner, _bundleID);
        return NO;
    }
    _selectionReason = @"verified";
    id buildVer = info[@"build_version"];
    id shortVer = info[@"version"];
    if([buildVer isKindOfClass:NSString.class] && [buildVer length] > 0 &&
       [shortVer isKindOfClass:NSString.class] && [shortVer length] > 0)
    {
        _targetVersion = [NSString stringWithFormat:@"%@ (%@)", shortVer, buildVer];
    }
    else if([shortVer isKindOfClass:NSString.class] && [shortVer length] > 0)
    {
        _targetVersion = [shortVer copy];
    }
    else if([buildVer isKindOfClass:NSString.class] && [buildVer length] > 0)
    {
        _targetVersion = [buildVer copy];
    }
    id declared=info[@"source_capabilities"];
    if([declared isKindOfClass:NSDictionary.class])
    {
        NSMutableDictionary *supported=[NSMutableDictionary dictionary];
        for(NSString *key in @[@"hit_test_version",@"diagnostics_version"])
        {
            id version=declared[key];
            if([version isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)version)!=CFBooleanGetTypeID() &&
               [version doubleValue]==1.0) supported[key]=@1;
        }
        _capabilities=[supported copy];
    }
    id proto = info[@"protocol_version"];
    if([proto isKindOfClass:NSNumber.class] && [proto integerValue] >= 2)
    {
        _protocolVersion = [proto integerValue];
    }
    id features = info[@"features"];
    if([features isKindOfClass:NSDictionary.class])
    {
        _features = [features copy];
    }
    NSLog(@"stub app_info success %@", owner);
    return YES;
}

- (PGStubTreeVerdict)noteTree:(NSArray *)tree
{
    return [self noteTree:tree busy:NO];
}

- (PGStubTreeVerdict)noteTree:(NSArray *)tree busy:(BOOL)busy
{
    if(!_alive)
    {
        return PGStubTreeKeep;
    }
    if(busy && tree.count == 0)
    {
        NSLog(@"stub temporarily busy on port %ld, keeping stub", (long)_port);
        return PGStubTreeKeep;
    }
    if(tree.count > 0)
    {
        _emptyTrees = 0;
        return PGStubTreeKeep;
    }
    _emptyTrees += 1;
    if(_emptyTrees == 1)
    {
        if([self probeWithin:PGStubReprobeSeconds])
        {
            NSLog(@"stub empty tree, probe alive, fetch again");
            return PGStubTreeRetry;
        }
        return PGStubTreeKeep;
    }
    if(_emptyTrees < PGStubEmptyTreeLimit)
    {
        return PGStubTreeKeep;
    }
    _emptyTrees = 0;
    if([self probeWithin:PGStubReprobeSeconds])
    {
        NSLog(@"stub empty tree x%ld, probe alive, keep stub", (long)PGStubEmptyTreeLimit);
        return PGStubTreeKeep;
    }
    _alive = NO;
    _selectionReason = @"tree_probe_lost";
    _lastReconnectAttempt = NSProcessInfo.processInfo.systemUptime;
    NSLog(@"stub lost on port %ld", (long)_port);
    return PGStubTreeLost;
}

- (BOOL)probeWithin:(NSTimeInterval)seconds
{
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    NSLock *replyLock = [[NSLock alloc] init];
    __block BOOL receivedAlive = NO;
    __block BOOL finished = NO;
    [_client probeOnPort:_port within:seconds completion:^(BOOL ok) {
        [replyLock lock];
        if(!finished)
        {
            receivedAlive = ok;
        }
        [replyLock unlock];
        dispatch_semaphore_signal(gate);
    }];
    BOOL received = dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((seconds + 4) * NSEC_PER_SEC))) == 0;
    [replyLock lock];
    finished = YES;
    BOOL alive = received && receivedAlive;
    [replyLock unlock];
    return alive;
}

@end
