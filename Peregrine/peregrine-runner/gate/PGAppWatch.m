#import "PGAppWatch.h"
#import "PGAppRestart.h"

static const NSInteger PGAppWatchRestartAfter = 3;
// Not the target has to stay this long before a return. One transition frame is not enough.
static const NSTimeInterval PGForeignForegroundSeconds = 3;
// One returned step this long has already blocked the run. The next beat restarts the target.
static const NSTimeInterval PGRunSlowStepSeconds = 60;
// The loop is alive but has not reached exploration. Restart rather than wait out the session.
static const NSTimeInterval PGRunExploreIdleSeconds = 120;
static const NSTimeInterval PGRunPulseStallSeconds = 90;

@interface PGAppWatch ()
@property (atomic, assign) NSInteger misses;
@property (atomic, assign) NSInteger foreignScreens;
@property (atomic, assign) NSInteger coveredTries;
@property (atomic, assign) NSTimeInterval leftSinceUptime;
@property (atomic, assign) NSTimeInterval coveredSinceUptime;
@property (nonatomic, strong, nullable) NSDate *leftSince;
@property (nonatomic, strong, nullable) NSDate *coveredSince;
@property (nonatomic, strong, nullable) NSDate *lastExplore;
@property (atomic, assign, readwrite) PGAppWatchRecovery lastRecovery;
@property (atomic, assign, readwrite) XCUIApplicationState lastState;
@property (atomic, assign, readwrite) NSInteger lastAttempt;
@property (atomic, assign) NSTimeInterval lastBeatUptime;
@property (atomic, assign) NSTimeInterval lastExploreUptime;
@property (nonatomic, assign) NSTimeInterval lastStallLogUptime;
@property (nonatomic, assign) BOOL pulseStarted;
@property (nonatomic, assign) BOOL pulseStopRequested;
@property (nonatomic, assign) NSUInteger pulseGeneration;
@property (nonatomic, assign) BOOL stallLogged;
@property (nonatomic, assign) BOOL stepWasSlow;
@property (nonatomic, strong) PGExecutionPolicy *executionPolicy;
@end

static NSTimeInterval PGAppWatchNow(void)
{
    NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
    return uptime > 0 ? uptime : 1.0;
}

@implementation PGAppWatch
@synthesize leftSince = _leftSince;
@synthesize coveredSince = _coveredSince;
@synthesize lastExplore = _lastExplore;

- (instancetype)initWithPolicy:(PGExecutionPolicy *)policy
{
    self = [super init];
    if(self) _executionPolicy = policy;
    return self;
}

- (NSDate *)leftSince
{
    @synchronized(self)
    {
        if(_leftSince != nil) return _leftSince;
        if(_leftSinceUptime <= 0) return nil;
        return [NSDate dateWithTimeIntervalSinceNow:(_leftSinceUptime - PGAppWatchNow())];
    }
}

- (void)setLeftSince:(NSDate *)leftSince
{
    @synchronized(self)
    {
        _leftSince = leftSince;
        _leftSinceUptime = leftSince != nil ? MAX(0.001, PGAppWatchNow() + [leftSince timeIntervalSinceNow]) : 0;
    }
}

- (NSDate *)coveredSince
{
    @synchronized(self)
    {
        if(_coveredSince != nil) return _coveredSince;
        if(_coveredSinceUptime <= 0) return nil;
        return [NSDate dateWithTimeIntervalSinceNow:(_coveredSinceUptime - PGAppWatchNow())];
    }
}

- (void)setCoveredSince:(NSDate *)coveredSince
{
    @synchronized(self)
    {
        _coveredSince = coveredSince;
        _coveredSinceUptime = coveredSince != nil ? MAX(0.001, PGAppWatchNow() + [coveredSince timeIntervalSinceNow]) : 0;
    }
}

- (NSDate *)lastExplore
{
    @synchronized(self)
    {
        if(_lastExplore != nil) return _lastExplore;
        if(_lastExploreUptime <= 0) return nil;
        return [NSDate dateWithTimeIntervalSinceNow:(_lastExploreUptime - PGAppWatchNow())];
    }
}

- (void)setLastExplore:(NSDate *)lastExplore
{
    @synchronized(self)
    {
        _lastExplore = lastExplore;
        _lastExploreUptime = lastExplore != nil ? MAX(0.001, PGAppWatchNow() + [lastExplore timeIntervalSinceNow]) : 0;
    }
}

- (PGForegroundWatch)considerProcess:(XCUIApplication *)application allowsRestart:(BOOL)allowsRestart
{
    XCUIApplicationState state = application.state;
    @synchronized(self)
    {
        self.lastState = state;
        self.lastRecovery = PGAppWatchRecoveryNone;
        if(state == XCUIApplicationStateRunningForeground)
        {
            self.misses = 0;
            _leftSince = nil;
            self.leftSinceUptime = 0;
            return PGForegroundWatchTarget;
        }
        // Unknown is not evidence either way, and must not clear a hold already running.
        if(state == XCUIApplicationStateUnknown && self.leftSinceUptime <= 0)
        {
            return PGForegroundWatchTarget;
        }
    }
    NSString *reason = @"background";
    if(state == XCUIApplicationStateUnknown)
    {
        reason = @"unknown";
    }
    else if(state == XCUIApplicationStateNotRunning)
    {
        reason = @"not_running";
    }
    if([self holdLeft:reason] == PGForegroundWatchWait)
    {
        return PGForegroundWatchWait;
    }
    return [self returnProcess:application allowsRestart:allowsRestart];
}

- (PGForegroundWatch)holdLeft:(NSString *)reason
{
    NSTimeInterval elapsed = 0;
    NSTimeInterval now = PGAppWatchNow();
    @synchronized(self)
    {
        if(self.leftSinceUptime <= 0)
        {
            self.leftSinceUptime = now;
        }
        elapsed = MAX(0.0, now - self.leftSinceUptime);
    }
    NSLog(@"foreground not target %@ %.0fs", reason, elapsed);
    return elapsed < PGForeignForegroundSeconds ? PGForegroundWatchWait : PGForegroundWatchReturn;
}

- (PGForegroundWatch)returnProcess:(XCUIApplication *)application allowsRestart:(BOOL)allowsRestart
{
    [self noteOutsideObservation];
    NSInteger currentMisses = 0;
    @synchronized(self)
    {
        self.misses += 1;
        currentMisses = self.misses;
        self.lastAttempt = currentMisses;
    }
    if(currentMisses >= PGAppWatchRestartAfter && allowsRestart && [self restartApplication:application source:@"foreground_process"])
    {
        return PGForegroundWatchReturn;
    }
    [self activateApplication:application source:@"foreground_process"];
    @synchronized(self)
    {
        self.lastRecovery = PGAppWatchRecoveryRelaunch;
    }
    return PGForegroundWatchReturn;
}

- (PGForegroundWatch)considerCovered:(BOOL)covered application:(XCUIApplication *)application allowsRestart:(BOOL)allowsRestart
{
    NSTimeInterval elapsed = 0;
    NSTimeInterval now = PGAppWatchNow();
    @synchronized(self)
    {
        if(!covered)
        {
            _coveredSince = nil;
            self.coveredSinceUptime = 0;
            self.coveredTries = 0;
            return PGForegroundWatchTarget;
        }
        if(self.coveredSinceUptime <= 0)
        {
            self.coveredSinceUptime = now;
        }
        elapsed = MAX(0.0, now - self.coveredSinceUptime);
    }
    NSLog(@"foreground covered %.0fs", elapsed);
    if(elapsed < PGForeignForegroundSeconds)
    {
        return PGForegroundWatchWait;
    }
    NSInteger tries = 0;
    @synchronized(self)
    {
        self.coveredTries += 1;
        tries = self.coveredTries;
        self.lastAttempt = tries;
    }
    if(tries >= PGAppWatchRestartAfter && allowsRestart && [self restartApplication:application source:@"covering_screen"])
    {
        @synchronized(self)
        {
            _coveredSince = nil;
            self.coveredSinceUptime = 0;
            self.coveredTries = 0;
        }
        return PGForegroundWatchReturn;
    }
    @synchronized(self)
    {
        self.lastRecovery = PGAppWatchRecoveryRelaunch;
    }
    return PGForegroundWatchReturn;
}

- (BOOL)coverHoldActive
{
    @synchronized(self)
    {
        return self.coveredSinceUptime > 0;
    }
}

- (void)noteInApplication
{
    self.foreignScreens = 0;
    @synchronized(self)
    {
        _lastExplore = nil;
        self.lastExploreUptime = PGAppWatchNow();
    }
}

- (void)startPulse
{
    NSUInteger generation = 0;
    @synchronized(self)
    {
        // A pending stop request means the old thread is about to exit: start a new generation instead of
        // returning early, otherwise the new run would have no watchdog at all.
        if(self.pulseStarted && !self.pulseStopRequested)
        {
            return;
        }
        self.pulseGeneration += 1;
        generation = self.pulseGeneration;
        self.pulseStarted = YES;
        self.pulseStopRequested = NO;
    }
    [self beat];
    [self noteInApplication];
    NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(pulseLoop:) object:@(generation)];
    thread.name = @"peregrine-pulse";
    [thread start];
}

- (void)stopPulse
{
    @synchronized(self)
    {
        self.pulseStopRequested = YES;
    }
}

- (void)beat
{
    NSTimeInterval nowUptime = PGAppWatchNow();
    @synchronized(self)
    {
        if(self.lastBeatUptime > 0 && (nowUptime - self.lastBeatUptime) >= PGRunSlowStepSeconds)
        {
            self.stepWasSlow = YES;
            NSLog(@"run step slow %.0fs", nowUptime - self.lastBeatUptime);
        }
        self.lastBeatUptime = nowUptime;
        self.stallLogged = NO;
        self.lastStallLogUptime = 0;
    }
}

- (BOOL)consumeSlowStep
{
    @synchronized(self)
    {
        BOOL slow = self.stepWasSlow;
        self.stepWasSlow = NO;
        return slow;
    }
}

- (BOOL)exploreIdle
{
    @synchronized(self)
    {
        if(self.lastExploreUptime <= 0)
        {
            return NO;
        }
        return MAX(0.0, PGAppWatchNow() - self.lastExploreUptime) >= PGRunExploreIdleSeconds;
    }
}

- (void)pulseLoop:(NSNumber *)generationNumber
{
    NSUInteger generation = generationNumber.unsignedIntegerValue;
    while(YES)
    {
        @autoreleasepool
        {
            [NSThread sleepForTimeInterval:0.25];
            @synchronized(self)
            {
                if(generation != self.pulseGeneration)
                {
                    return; // superseded by a newer pulse thread; leave its state untouched
                }
                if(self.pulseStopRequested)
                {
                    self.pulseStarted = NO;
                    return;
                }
            }
            NSTimeInterval now = PGAppWatchNow();
            NSTimeInterval beat = 0;
            BOOL alreadyLogged = NO;
            NSTimeInterval lastLog = 0;
            @synchronized(self)
            {
                beat = self.lastBeatUptime;
                alreadyLogged = self.stallLogged;
                lastLog = self.lastStallLogUptime;
            }
            NSTimeInterval idle = beat <= 0 ? 0 : MAX(0.0, now - beat);
            if(idle < PGRunPulseStallSeconds || (alreadyLogged && (now - lastLog) < 15.0))
            {
                continue;
            }
            @synchronized(self)
            {
                self.stallLogged = YES;
                self.lastStallLogUptime = now;
            }
            NSLog(@"run pulse stalled %.0fs", idle);
        }
    }
}

- (BOOL)returnFromForeignScreen:(XCUIApplication *)application allowsRestart:(BOOL)allowsRestart
{
    [self noteOutsideObservation];
    XCUIApplicationState state = application.state;
    NSInteger foreignCount = 0;
    @synchronized(self)
    {
        self.lastState = state;
        self.foreignScreens += 1;
        foreignCount = self.foreignScreens;
        self.lastAttempt = foreignCount;
    }
    if(foreignCount >= PGAppWatchRestartAfter && allowsRestart && [self restartApplication:application source:@"foreign_screen"])
    {
        @synchronized(self)
        {
            self.foreignScreens = 0;
        }
        return YES;
    }
    [self activateApplication:application source:@"foreign_screen"];
    @synchronized(self)
    {
        self.lastRecovery = PGAppWatchRecoveryRelaunch;
    }
    return YES;
}

- (void)noteOutsideObservation
{
    [self.eventLog recordEventType:@"recovery_observation" fields:@{@"scene": @"outside", @"foreground": @NO,
        @"readable": @NO, @"fresh": @NO, @"key": @"", @"observation_id": NSUUID.UUID.UUIDString,
        @"capture_started_uptime": @(NSProcessInfo.processInfo.systemUptime)}];
}

- (void)activateApplication:(XCUIApplication *)application source:(NSString *)source
{
    [self.eventLog recordEventType:@"recovery_attempt" fields:@{@"source": source, @"phase": @"attempt"}];
    @try
    {
        [application activate];
        [self.eventLog recordEventType:@"recovery_attempt" fields:@{@"source": source, @"phase": @"commands_returned"}];
    }
    @catch(NSException *exception)
    {
        [self.eventLog recordEventType:@"recovery_attempt" fields:@{@"source": source, @"phase": @"execution_failed"}];
        @throw;
    }
}

- (BOOL)restartApplication:(XCUIApplication *)application source:(NSString *)source
{
    if([PGAppRestart restartApplication:application source:source policy:self.executionPolicy log:self.eventLog].length == 0) return NO;
    @synchronized(self)
    {
        self.misses = 0;
        _leftSince = nil;
        self.leftSinceUptime = 0;
        self.lastRecovery = PGAppWatchRecoveryRestart;
    }
    return YES;
}

@end
