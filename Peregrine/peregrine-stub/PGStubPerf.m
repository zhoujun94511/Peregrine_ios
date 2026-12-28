#import "PGStubPerf.h"
#import <dlfcn.h>
#import <mach/mach.h>
#import <os/lock.h>
#import <pthread.h>
#if defined(__arm64__) && __has_include(<ptrauth.h>)
#include <ptrauth.h>
#endif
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
    NSMutableArray<id> *_observers;
    mach_port_t _mainMachThread;
    NSMutableArray<NSDictionary *> *_recentHangs;
#if TARGET_OS_IPHONE
    CADisplayLink *_displayLink;
    CFTimeInterval _lastFrameTimestamp;
    CFTimeInterval _lastExpectedDuration;
    os_unfair_lock _fpsLock;
    NSInteger _frameCount;
    CFTimeInterval _frameDurationSum;
    NSInteger _lowFpsFrames;
    BOOL _displayLinkDesired;
    BOOL _displayLinkPaused;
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
        _observers = [NSMutableArray arrayWithCapacity:3];
        _recentHangs = [NSMutableArray arrayWithCapacity:8];
        __weak typeof(self) initWeak = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            PGStubPerf *s = initWeak;
            if(s != nil) s->_mainMachThread = pthread_mach_thread_np(pthread_self());
        });
#if TARGET_OS_IPHONE
        _fpsLock = OS_UNFAIR_LOCK_INIT;
#endif
        __weak typeof(self) weakSelf = self;
        id obs1 = [[NSNotificationCenter defaultCenter] addObserverForName:PGStubMemoryWarning object:nil queue:nil usingBlock:^(NSNotification *note) {
            PGStubPerf *strongSelf = weakSelf;
            if(strongSelf == nil) return;
            dispatch_async(strongSelf->_queue, ^{
                strongSelf->_memoryWarnings += 1;
            });
        }];
        id obs2 = [[NSNotificationCenter defaultCenter] addObserverForName:PGStubDidEnterBackground object:nil queue:nil usingBlock:^(NSNotification *note) {
            PGStubPerf *strongSelf = weakSelf;
            if(strongSelf == nil) return;
            dispatch_async(strongSelf->_queue, ^{
                strongSelf->_inBackground = YES;
                strongSelf->_pingPending = NO;
                strongSelf->_pingCountedSlow = NO;
                strongSelf->_pingGeneration += 1;
#if TARGET_OS_IPHONE
                os_unfair_lock_lock(&strongSelf->_fpsLock);
                strongSelf->_displayLinkPaused = YES;
                os_unfair_lock_unlock(&strongSelf->_fpsLock);
                dispatch_async(dispatch_get_main_queue(), ^{
                    PGStubPerf *mainSelf = weakSelf;
                    if(mainSelf != nil && mainSelf->_displayLink != nil) mainSelf->_displayLink.paused = YES;
                });
#endif
            });
        }];
        id obs3 = [[NSNotificationCenter defaultCenter] addObserverForName:PGStubWillEnterForeground object:nil queue:nil usingBlock:^(NSNotification *note) {
            PGStubPerf *strongSelf = weakSelf;
            if(strongSelf == nil) return;
            dispatch_async(strongSelf->_queue, ^{
                strongSelf->_inBackground = NO;
                strongSelf->_pingPending = NO;
                strongSelf->_pingCountedSlow = NO;
                strongSelf->_pingGeneration += 1;
#if TARGET_OS_IPHONE
                os_unfair_lock_lock(&strongSelf->_fpsLock);
                strongSelf->_displayLinkPaused = NO;
                os_unfair_lock_unlock(&strongSelf->_fpsLock);
                dispatch_async(dispatch_get_main_queue(), ^{
                    PGStubPerf *mainSelf = weakSelf;
                    if(mainSelf != nil && mainSelf->_displayLink != nil) {
                        mainSelf->_lastFrameTimestamp = 0;
                        mainSelf->_lastExpectedDuration = 0;
                        mainSelf->_displayLink.paused = NO;
                    }
                });
#endif
            });
        }];
        if(obs1) [_observers addObject:obs1];
        if(obs2) [_observers addObject:obs2];
        if(obs3) [_observers addObject:obs3];
    }
    return self;
}

- (void)dealloc
{
    for(id obs in _observers) [[NSNotificationCenter defaultCenter] removeObserver:obs];
    [_observers removeAllObjects];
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
        BOOL startPaused = strongSelf->_displayLinkPaused;
        os_unfair_lock_unlock(&strongSelf->_fpsLock);
        if(!stillValid || strongSelf->_displayLink != nil) return;
        PGStubDisplayLinkProxy *proxy = [[PGStubDisplayLinkProxy alloc] init];
        proxy.target = strongSelf;
        proxy.selector = @selector(onDisplayLinkTick:);
        CADisplayLink *link = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleTick:)];
        link.paused = startPaused;
        [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        strongSelf->_displayLink = link;
        strongSelf->_lastFrameTimestamp = 0;
        strongSelf->_lastExpectedDuration = 0;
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
    CFTimeInterval nextExpected = link.targetTimestamp - ts;
    if(nextExpected < (1.0 / 120.0) || nextExpected > 0.5) nextExpected = (1.0 / 60.0);
    if(_lastFrameTimestamp <= 0)
    {
        _lastFrameTimestamp = ts;
        _lastExpectedDuration = nextExpected;
        return;
    }
    CFTimeInterval dt = ts - _lastFrameTimestamp;
    CFTimeInterval expected = _lastExpectedDuration > 0 ? _lastExpectedDuration : (1.0 / 60.0);
    _lastFrameTimestamp = ts;
    _lastExpectedDuration = nextExpected;
    if(dt <= 0 || dt > 5.0) return;
    // Compare elapsed dt against the *previous* tick's scheduled duration so ProMotion transitions
    // (10Hz idle <-> 120Hz active) neither cause false positives nor mask hitches.
    CFTimeInterval hitchThreshold = MAX(PGStubPerfLowFrameDuration, expected * 1.5);
    os_unfair_lock_lock(&_fpsLock);
    _frameCount += 1;
    _frameDurationSum += dt;
    if(dt > hitchThreshold)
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
    __block NSArray<NSDictionary *> *hangs = nil;
    dispatch_sync(_queue, ^{
        [self startWatchIfNeeded];
        double now = PGStubPerfNow();
        self->_sampled = now;
        double pending = (!self->_inBackground && self->_pingPending) ? MAX(0.0, (now - self->_pingSent) * 1000.0) : 0;
        if(pending >= PGStubPerfSlowMillis && !self->_pingCountedSlow)
        {
            self->_slowCount += 1;
            self->_pingCountedSlow = YES;
            [self captureMainThreadHangBacktraceWithElapsedMs:pending];
        }
        maxMillis = MAX(self->_maxMillis, pending);
        slowCount = self->_slowCount;
        memoryWarnings = self->_memoryWarnings;
        if(self->_recentHangs.count > 0)
        {
            hangs = [self->_recentHangs copy];
            [self->_recentHangs removeAllObjects];
        }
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
    NSMutableDictionary *res = [@{
        @"footprint_bytes": @([self footprintBytes]),
        @"cpu_percent": [NSDecimalNumber decimalNumberWithMantissa:(unsigned long long)llround(MAX(0.0, cpu) * 10) exponent:-1 isNegative:NO],
        @"threads": @(threads),
        @"main_max_ms": @((NSInteger)round(maxMillis)),
        @"main_slow": @(slowCount),
        @"memory_warnings": @(memoryWarnings),
        @"thermal_state": [self thermalStateName],
        @"fps": [NSDecimalNumber decimalNumberWithMantissa:(unsigned long long)llround(fps * 10) exponent:-1 isNegative:NO],
        @"low_fps_frames": @(lowFpsFrames)
    } mutableCopy];
    if(hangs.count > 0) res[@"recent_hangs"] = hangs;
    return res;
}

- (void)captureMainThreadHangBacktraceWithElapsedMs:(double)elapsedMs
{
    mach_port_t mainThread = _mainMachThread;
    if(mainThread == MACH_PORT_NULL || mainThread == pthread_mach_thread_np(pthread_self())) return;
    uintptr_t pcs[24];
    NSUInteger count = 0;
    if(thread_suspend(mainThread) == KERN_SUCCESS)
    {
        uintptr_t pc = 0, lr = 0, fp = 0;
#if defined(__arm64__) || defined(__aarch64__)
        arm_thread_state64_t state;
        mach_msg_type_number_t stateCount = ARM_THREAD_STATE64_COUNT;
        if(thread_get_state(mainThread, ARM_THREAD_STATE64, (thread_state_t)&state, &stateCount) == KERN_SUCCESS)
        {
            pc = (uintptr_t)arm_thread_state64_get_pc(state);
            lr = (uintptr_t)arm_thread_state64_get_lr(state);
            fp = (uintptr_t)arm_thread_state64_get_fp(state);
        }
#elif defined(__x86_64__)
        x86_thread_state64_t state;
        mach_msg_type_number_t stateCount = x86_THREAD_STATE64_COUNT;
        if(thread_get_state(mainThread, x86_THREAD_STATE64, (thread_state_t)&state, &stateCount) == KERN_SUCCESS)
        {
            pc = (uintptr_t)state.__rip;
            fp = (uintptr_t)state.__rbp;
        }
#endif
        if(pc != 0) pcs[count++] = pc;
        if(lr != 0 && lr != pc && count < 24) pcs[count++] = lr;
        uintptr_t prevFp = 0;
        while(fp != 0 && (fp & 0x7) == 0 && fp > prevFp && count < 24)
        {
            uintptr_t frame[2] = {0, 0};
            vm_size_t outSize = 0;
            if(vm_read_overwrite(mach_task_self(), (vm_address_t)fp, sizeof(frame), (vm_address_t)frame, &outSize) != KERN_SUCCESS || outSize != sizeof(frame))
                break;
            prevFp = fp;
            fp = frame[0];
            uintptr_t retAddr = frame[1];
#if defined(__arm64__) && __has_feature(ptrauth_calls)
            retAddr = (uintptr_t)ptrauth_strip((void *)retAddr, ptrauth_key_return_address);
#endif
            if(retAddr == 0) break;
            pcs[count++] = retAddr;
        }
        thread_resume(mainThread);
    }
    if(count == 0) return;
    NSMutableArray<NSDictionary *> *frames = [NSMutableArray arrayWithCapacity:count];
    for(NSUInteger i = 0; i < count; i++)
    {
        Dl_info info;
        if(dladdr((const void *)pcs[i], &info) != 0)
        {
            NSString *sym = info.dli_sname ? [NSString stringWithUTF8String:info.dli_sname] : @"<unknown>";
            NSString *img = info.dli_fname ? [[NSString stringWithUTF8String:info.dli_fname] lastPathComponent] : @"";
            uintptr_t offset = info.dli_saddr ? (pcs[i] - (uintptr_t)info.dli_saddr) : 0;
            [frames addObject:@{@"image": img ?: @"", @"symbol": sym ?: @"<unknown>", @"offset": @(offset)}];
        }
        else
        {
            [frames addObject:@{@"addr": [NSString stringWithFormat:@"0x%lx", (unsigned long)pcs[i]]}];
        }
    }
    if(_recentHangs.count >= 8) [_recentHangs removeObjectAtIndex:0];
    [_recentHangs addObject:@{
        @"elapsed_ms": @((NSInteger)round(elapsedMs)),
        @"ts": @(round(CFAbsoluteTimeGetCurrent())),
        @"frames": frames
    }];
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
        if(!_inBackground && _pingPending && !_pingCountedSlow)
        {
            double pendingMs = MAX(0.0, (PGStubPerfNow() - _pingSent) * 1000.0);
            if(pendingMs >= PGStubPerfSlowMillis)
            {
                _slowCount += 1;
                _pingCountedSlow = YES;
                [self captureMainThreadHangBacktraceWithElapsedMs:pendingMs];
            }
        }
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
