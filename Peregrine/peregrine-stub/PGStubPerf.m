#import "PGStubPerf.h"
#import <mach/mach.h>
#import <os/lock.h>
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <QuartzCore/QuartzCore.h>
#endif

static NSString * const PGStubDidEnterBackground = @"UIApplicationDidEnterBackgroundNotification";
static NSString * const PGStubWillEnterForeground = @"UIApplicationWillEnterForegroundNotification";

static const NSTimeInterval PGStubPerfPingSeconds = 0.1;
static const double PGStubPerfSlowMillis = 250;
static const NSTimeInterval PGStubPerfIdleSeconds = 10;
static const CFTimeInterval PGStubPerfLowFrameDuration = 1.0 / 30.0;
// Value of UIApplicationDidReceiveMemoryWarningNotification; the stub does not link UIKit.
static NSString * const PGStubMemoryWarning = @"UIApplicationDidReceiveMemoryWarningNotification";

#if TARGET_OS_IPHONE
@interface PGStubDisplayLinkProxy : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic, assign) SEL selector;
- (void)handleTick:(CADisplayLink *)link;
@end

@implementation PGStubDisplayLinkProxy
- (void)handleTick:(CADisplayLink *)link
{
    id target = self.target;
    if(target != nil && [target respondsToSelector:self.selector])
    {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [target performSelector:self.selector withObject:link];
#pragma clang diagnostic pop
    }
    else
    {
        [link invalidate];
    }
}
@end
#endif

@implementation PGStubPerf
{
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    double _pingSent;
    double _sampled;
    BOOL _pingPending;
    BOOL _pingCountedSlow;
    BOOL _inBackground;
    uint64_t _pingGeneration;
    double _maxMillis;
    NSInteger _slowCount;
    NSInteger _memoryWarnings;
#if TARGET_OS_IPHONE
    CADisplayLink *_displayLink;
    CFTimeInterval _lastFrameTimestamp;
    os_unfair_lock _fpsLock;
    NSInteger _frameCount;
    CFTimeInterval _frameDurationSum;
    NSInteger _lowFpsFrames;
    BOOL _displayLinkDesired;
    NSUInteger _displayLinkGeneration;
#endif
}

+ (instancetype)shared
{
    static PGStubPerf *perf = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        perf = [[PGStubPerf alloc] init];
    });
    return perf;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _queue = dispatch_queue_create("peregrine.stub.perf", DISPATCH_QUEUE_SERIAL);
#if TARGET_OS_IPHONE
        _fpsLock = OS_UNFAIR_LOCK_INIT;
#endif
        __weak typeof(self) weakSelf = self;
        [[NSNotificationCenter defaultCenter] addObserverForName:PGStubMemoryWarning object:nil queue:nil usingBlock:^(NSNotification *note) {
            PGStubPerf *strongSelf = weakSelf;
            if(strongSelf == nil)
            {
                return;
            }
            dispatch_async(strongSelf->_queue, ^{
                strongSelf->_memoryWarnings += 1;
            });
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:PGStubDidEnterBackground object:nil queue:nil usingBlock:^(NSNotification *note) {
            PGStubPerf *strongSelf = weakSelf;
            if(strongSelf == nil) return;
            dispatch_async(strongSelf->_queue, ^{
                strongSelf->_inBackground = YES;
                strongSelf->_pingPending = NO;
                strongSelf->_pingCountedSlow = NO;
                strongSelf->_pingGeneration += 1;
#if TARGET_OS_IPHONE
                dispatch_async(dispatch_get_main_queue(), ^{
                    PGStubPerf *mainSelf = weakSelf;
                    if(mainSelf != nil && mainSelf->_displayLink != nil) mainSelf->_displayLink.paused = YES;
                });
#endif
            });
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:PGStubWillEnterForeground object:nil queue:nil usingBlock:^(NSNotification *note) {
            PGStubPerf *strongSelf = weakSelf;
            if(strongSelf == nil) return;
            dispatch_async(strongSelf->_queue, ^{
                strongSelf->_inBackground = NO;
                strongSelf->_pingPending = NO;
                strongSelf->_pingCountedSlow = NO;
                strongSelf->_pingGeneration += 1;
#if TARGET_OS_IPHONE
                dispatch_async(dispatch_get_main_queue(), ^{
                    PGStubPerf *mainSelf = weakSelf;
                    if(mainSelf != nil && mainSelf->_displayLink != nil) mainSelf->_displayLink.paused = NO;
                });
#endif
            });
        }];
    }
    return self;
}

- (void)startWatch
{
    dispatch_async(_queue, ^{
        self->_sampled = PGStubPerfNow();
        [self startWatchIfNeeded];
    });
}

#if TARGET_OS_IPHONE
- (void)startDisplayLinkIfNeededLocked
{
    os_unfair_lock_lock(&_fpsLock);
    if(_displayLinkDesired)
    {
        os_unfair_lock_unlock(&_fpsLock);
        return;
    }
    _displayLinkDesired = YES;
    NSUInteger generation = ++_displayLinkGeneration;
    os_unfair_lock_unlock(&_fpsLock);

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        PGStubPerf *strongSelf = weakSelf;
        if(strongSelf == nil) return;
        os_unfair_lock_lock(&strongSelf->_fpsLock);
        BOOL stillValid = strongSelf->_displayLinkDesired && strongSelf->_displayLinkGeneration == generation;
        os_unfair_lock_unlock(&strongSelf->_fpsLock);
        if(!stillValid || strongSelf->_displayLink != nil) return;
        PGStubDisplayLinkProxy *proxy = [[PGStubDisplayLinkProxy alloc] init];
        proxy.target = strongSelf;
        proxy.selector = @selector(onDisplayLinkTick:);
        CADisplayLink *link = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleTick:)];
        [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        strongSelf->_displayLink = link;
        strongSelf->_lastFrameTimestamp = 0;
    });
}

- (void)stopDisplayLinkLocked
{
    os_unfair_lock_lock(&_fpsLock);
    _displayLinkDesired = NO;
    _displayLinkGeneration += 1;
    _frameCount = 0;
    _frameDurationSum = 0;
    _lowFpsFrames = 0;
    os_unfair_lock_unlock(&_fpsLock);

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        PGStubPerf *strongSelf = weakSelf;
        if(strongSelf == nil) return;
        os_unfair_lock_lock(&strongSelf->_fpsLock);
        BOOL shouldStop = !strongSelf->_displayLinkDesired;
        os_unfair_lock_unlock(&strongSelf->_fpsLock);
        if(!shouldStop) return;
        if(strongSelf->_displayLink != nil)
        {
            [strongSelf->_displayLink invalidate];
            strongSelf->_displayLink = nil;
        }
        strongSelf->_lastFrameTimestamp = 0;
    });
}

- (void)onDisplayLinkTick:(CADisplayLink *)link
{
    CFTimeInterval ts = link.timestamp;
    if(_lastFrameTimestamp <= 0)
    {
        _lastFrameTimestamp = ts;
        return;
    }
    CFTimeInterval dt = ts - _lastFrameTimestamp;
    _lastFrameTimestamp = ts;
    if(dt <= 0 || dt > 5.0) return;
    os_unfair_lock_lock(&_fpsLock);
    _frameCount += 1;
    _frameDurationSum += dt;
    if(dt > PGStubPerfLowFrameDuration)
    {
        _lowFpsFrames += 1;
    }
    os_unfair_lock_unlock(&_fpsLock);
}
#endif

- (NSDictionary *)sample
{
    __block double maxMillis = 0;
    __block NSInteger slowCount = 0;
    __block NSInteger memoryWarnings = 0;
    __block double fps = 0;
    __block NSInteger lowFpsFrames = 0;
    dispatch_sync(_queue, ^{
        [self startWatchIfNeeded];
        double now = PGStubPerfNow();
        self->_sampled = now;
        double pending = (!self->_inBackground && self->_pingPending) ? MAX(0.0, (now - self->_pingSent) * 1000.0) : 0;
        if(pending >= PGStubPerfSlowMillis && !self->_pingCountedSlow)
        {
            self->_slowCount += 1;
            self->_pingCountedSlow = YES;
        }
        maxMillis = MAX(self->_maxMillis, pending);
        slowCount = self->_slowCount;
        memoryWarnings = self->_memoryWarnings;
        self->_maxMillis = 0;
        self->_slowCount = 0;
        self->_memoryWarnings = 0;
#if TARGET_OS_IPHONE
        os_unfair_lock_lock(&self->_fpsLock);
        NSInteger frames = self->_frameCount;
        CFTimeInterval duration = self->_frameDurationSum;
        lowFpsFrames = self->_lowFpsFrames;
        self->_frameCount = 0;
        self->_frameDurationSum = 0;
        self->_lowFpsFrames = 0;
        os_unfair_lock_unlock(&self->_fpsLock);
        if(frames > 0 && duration > 0.001)
        {
            fps = MIN(120.0, (double)frames / duration);
        }
#endif
    });
    NSInteger threads = 0;
    double cpu = [self cpuPercentThreads:&threads];
    return @{
        @"footprint_bytes": @([self footprintBytes]),
        @"cpu_percent": [NSDecimalNumber decimalNumberWithMantissa:(unsigned long long)llround(MAX(0.0, cpu) * 10) exponent:-1 isNegative:NO],
        @"threads": @(threads),
        @"main_max_ms": @((NSInteger)round(maxMillis)),
        @"main_slow": @(slowCount),
        @"memory_warnings": @(memoryWarnings),
        @"thermal_state": [self thermalStateName],
        @"fps": [NSDecimalNumber decimalNumberWithMantissa:(unsigned long long)llround(fps * 10) exponent:-1 isNegative:NO],
        @"low_fps_frames": @(lowFpsFrames)
    };
}

- (NSString *)thermalStateName
{
    switch([NSProcessInfo processInfo].thermalState)
    {
        case NSProcessInfoThermalStateFair:
            return @"fair";
        case NSProcessInfoThermalStateSerious:
            return @"serious";
        case NSProcessInfoThermalStateCritical:
            return @"critical";
        default:
            return @"nominal";
    }
}

- (void)startWatchIfNeeded
{
#if TARGET_OS_IPHONE
    [self startDisplayLinkIfNeededLocked];
#endif
    if(_timer != nil)
    {
        return;
    }
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    uint64_t interval = (uint64_t)(PGStubPerfPingSeconds * NSEC_PER_SEC);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)interval), interval, interval / 10);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf ping];
    });
    dispatch_resume(_timer);
}

// One ping is in flight at a time, so a stuck main thread does not pile up blocks.
- (void)ping
{
    if(PGStubPerfNow() - _sampled > PGStubPerfIdleSeconds)
    {
        dispatch_source_cancel(_timer);
        _timer = nil;
        _pingPending = NO;
        _pingCountedSlow = NO;
        _pingGeneration += 1;
        _maxMillis = 0;
        _slowCount = 0;
#if TARGET_OS_IPHONE
        [self stopDisplayLinkLocked];
#endif
        return;
    }
    if(_inBackground || _pingPending)
    {
        return;
    }
    _pingPending = YES;
    _pingCountedSlow = NO;
    _pingSent = PGStubPerfNow();
    uint64_t gen = _pingGeneration;
    dispatch_queue_t queue = _queue;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        double answered = PGStubPerfNow();
        dispatch_async(queue, ^{
            [weakSelf notePingAnsweredAt:answered generation:gen];
        });
    });
}

- (void)notePingAnsweredAt:(double)answered generation:(uint64_t)generation
{
    if(!_pingPending || _inBackground || generation != _pingGeneration)
    {
        return;
    }
    double millis = MAX(0.0, (answered - _pingSent) * 1000.0);
    BOOL alreadyCounted = _pingCountedSlow;
    _pingPending = NO;
    _pingCountedSlow = NO;
    _maxMillis = MAX(_maxMillis, millis);
    if(millis >= PGStubPerfSlowMillis && !alreadyCounted)
    {
        _slowCount += 1;
    }
}

- (uint64_t)footprintBytes
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS)
    {
        return 0;
    }
    return info.phys_footprint;
}

- (double)cpuPercentThreads:(NSInteger *)threads
{
    thread_act_array_t list = NULL;
    mach_msg_type_number_t count = 0;
    if(task_threads(mach_task_self(), &list, &count) != KERN_SUCCESS)
    {
        return 0;
    }
    double total = 0;
    for(mach_msg_type_number_t index = 0; index < count; index++)
    {
        thread_basic_info_data_t info;
        mach_msg_type_number_t infoCount = THREAD_BASIC_INFO_COUNT;
        if(thread_info(list[index], THREAD_BASIC_INFO, (thread_info_t)&info, &infoCount) == KERN_SUCCESS && !(info.flags & TH_FLAGS_IDLE))
        {
            total += info.cpu_usage / (double)TH_USAGE_SCALE * 100.0;
        }
        mach_port_deallocate(mach_task_self(), list[index]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)list, count * sizeof(thread_act_t));
    *threads = count;
    return total;
}

@end
