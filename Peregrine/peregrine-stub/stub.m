#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "stub.h"
#import <objc/message.h>
#import "PGStubPerf.h"
#import "PGStubServer.h"
#import "PGStubHitTest.h"
#import "PGStubViewExtractor.h"
#import "PGStubNetWatch.h"
#import "PGStubLeakTracker.h"
#import "PGStubTreeBuilder.h"

static NSString * const PGStubKillProcess = @"kill_process";
static NSString * const PGStubGetTree = @"get_ui_tree";
static NSString * const PGStubAppInfo = @"app_info";
static NSString * const PGStubAppPerf = @"app_perf";
static NSString * const PGStubAppState = @"app_state";
static NSString * const PGStubHitTestPoint = @"hit_test_point";
static NSString * const PGStubOpenURL = @"open_url";
static NSString * const PGStubClassKey = @"PGStubClass";
static const NSUInteger PGStubTreeWaiterLimit = 8;
// Strictly below PGStubClient's 4.0s HTTP timeout so the stub replies with -32001
// before the client tears down the socket.
static const NSTimeInterval PGStubTreeMainThreadTimeout = 3.5;
// Waiters arriving within this window of the previous build share its result (bounds main-thread load).
static const double PGStubTreeCacheSeconds = 0.1;
static const NSUInteger PGStubRequestBodyLimit = 1024 * 1024;

@interface PGStub()

@property(nonatomic, strong) PGStubServer *webServer;
// Synchronized via @synchronized(self.treeWaiters). Tree requests that arrive
// while a build is queued share its result, bounded by PGStubTreeWaiterLimit.
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *treeWaiters;
@property(nonatomic, assign) BOOL treeBuildScheduled;
// Main-thread-only short-lived result cache: back-to-back get_ui_tree calls must not each pay a full walk.
@property(nonatomic, copy, nullable) NSArray *cachedTree;
@property(nonatomic, assign) double cachedTreeAt;
@property(nonatomic, assign) BOOL handlersRegistered;
@property(nonatomic, assign) NSUInteger listenGeneration;
@property(nonatomic, copy) NSDictionary<NSString *, id> *lastTreeStats;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *appStateWaiters;
@property(nonatomic, assign) BOOL appStateScheduled;
@property(nonatomic, strong) PGStubTreeBuilder *treeBuilder;

@end

@implementation PGStub

#pragma mark - Start

+(void) load{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        __block id observer = nil;
        observer = [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [PGStub listen];
            if(observer != nil)
            {
                [[NSNotificationCenter defaultCenter] removeObserver:observer];
                observer = nil;
            }
        }];
    });
}

static PGStub* sharedStub = nil;

+(void) listen
{
    NSString *port = [[NSProcessInfo processInfo] environment][@"stubPort"];
    if(port.integerValue <= 0)
    {
        return;
    }
    if([[[NSProcessInfo processInfo] environment][@"stubPerf"] isEqualToString:@"1"])
    {
        [[PGStubPerf shared] startWatch];
    }
    if(sharedStub == nil)
    {
        sharedStub = [[[self stubClass] alloc] init];
    }
    [sharedStub delayListenOnPort:port.integerValue];
}

// A subclass named by the PGStubClass environment variable or Info.plist key
// replaces PGStub, so its shouldExposeView: is the one that runs.
+(Class) stubClass
{
    NSString *name = [[NSProcessInfo processInfo] environment][PGStubClassKey];
    if(name.length == 0)
    {
        id value = [[NSBundle mainBundle] objectForInfoDictionaryKey:PGStubClassKey];
        name = [value isKindOfClass:[NSString class]] ? value : nil;
    }
    Class cls = name.length > 0 ? NSClassFromString(name) : nil;
    if(cls != nil && [cls isSubclassOfClass:[PGStub class]])
    {
        return cls;
    }
    if(name.length > 0)
    {
        NSLog(@"peregrine stub class %@ is not a PGStub subclass, using PGStub", name);
    }
    return [PGStub class];
}

-(instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _treeWaiters = [NSMutableArray array];
#if TARGET_OS_IPHONE
        [PGStubNetWatch installIfEnabled];
#endif
    }
    return self;
}

#pragma mark - JSON-RPC

// Behavior this process must keep:
//   kill_process: result is true, answered off the main thread. Do not exit.
//   app_info: result is {bundle_id, name, version} of the host app, answered off the main
//     thread. The runner uses it to reject a stub that belongs to another app.
//   app_perf: result is the PGStubPerf sample, answered off the main thread.
//   get_ui_tree: result is the elem_info tree, built on the main thread. Requests that
//     queue up while the main thread is busy are answered from one build.
//   anything else: JSON-RPC error -32601 and no tree walk.
- (NSDictionary *)rpcResponseWithResult:(id)result requestId:(id)requestId
{
    return @{
        @"jsonrpc": @"2.0",
        @"id": requestId ?: @0,
        @"result": result ?: @[]
    };
}

- (NSDictionary *)appInfo
{
    NSBundle *bundle = [NSBundle mainBundle];
    NSString *name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [bundle objectForInfoDictionaryKey:@"CFBundleName"];
    return @{
        @"bundle_id": bundle.bundleIdentifier ?: @"",
        @"name": [name isKindOfClass:[NSString class]] ? name : @"",
        @"version": [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"",
        @"build_version": [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
        @"protocol_version": @2,
        // Protocol capability only; the runner must separately verify ownership
        // and actual observations before treating a source as loaded/readable.
        @"source_capabilities": @{@"hit_test_version": @1, @"diagnostics_version": @1},
        @"features": @{
            @"zero_dependency_http": @YES,
            @"canonical_roles": @YES,
            @"native_values": @YES,
            @"swiftui_elements": @YES,
            @"keyboard_state": @YES,
            @"app_state": @YES,
            @"fps_perf": @YES,
            @"promotion_aware_fps": @YES,
            @"hang_backtrace": @YES,
            @"vc_leak_detector": @YES,
            @"in_flight_requests": @YES,
            @"hit_test_point": @YES,
            @"open_url": @YES,
            @"webview_dom_opt_in": @YES,
            @"net_watch_opt_in": @YES
        }
    };
}

- (NSDictionary *)appStateSnapshot
{
    NSArray<UIWindow *> *allWindows = [self applicationWindows];
    CGRect screen = [UIScreen mainScreen].bounds;
    NSDictionary *controllers = [PGStubViewExtractor controllerStateFromWindows:allWindows];
    NSDictionary *keyboard = [PGStubViewExtractor keyboardStateFromWindows:allWindows screenBounds:screen];
    NSDictionary *treeStats = nil;
    @synchronized(self)
    {
        treeStats = self.lastTreeStats ?: @{};
    }
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:controllers];
    state[@"keyboard_visible"] = keyboard[@"visible"] ?: @NO;
    state[@"keyboard_top_y"] = keyboard[@"top_y"] ?: @0;
    state[@"keyboard_has_submit"] = keyboard[@"has_submit"] ?: @NO;
    state[@"last_tree_stats"] = treeStats;
#if TARGET_OS_IPHONE
    state[@"in_flight_requests"] = @([PGStubNetWatch inFlightCount]);
    NSArray<NSDictionary *> *leakedVCs = [PGStubLeakTracker trackAndCollectFromWindows:allWindows];
    if(leakedVCs.count > 0) state[@"leaked_view_controllers"] = leakedVCs;
    NSArray<NSDictionary *> *netErrors = [PGStubNetWatch recentErrors];
    if(netErrors.count > 0) state[@"net_errors"] = netErrors;
    id appDelegate = [UIApplication sharedApplication].delegate;
    SEL diagSel = NSSelectorFromString(@"peregrineStubDiagnostics");
    if(appDelegate != nil && [appDelegate respondsToSelector:diagSel])
    {
        @try {
            id diag = ((id (*)(id, SEL))objc_msgSend)(appDelegate, diagSel);
            if([diag isKindOfClass:[NSDictionary class]] && [NSJSONSerialization isValidJSONObject:diag])
                state[@"app_diagnostics"] = diag;
        } @catch (NSException *ignored) {}
    }
#endif
    return state;
}

- (void)replyHitTestPoint:(NSDictionary *)params reply:(PGStubServerReplyBlock)reply requestId:(id)requestId
{
    id xVal = [params isKindOfClass:[NSDictionary class]] ? params[@"x"] : nil;
    id yVal = [params isKindOfClass:[NSDictionary class]] ? params[@"y"] : nil;
    if(![xVal isKindOfClass:[NSNumber class]] || ![yVal isKindOfClass:[NSNumber class]])
    {
        reply(200, [self rpcErrorWithCode:-32602 message:@"x and y numbers required" requestId:requestId]);
        return;
    }
    CGPoint pt = CGPointMake([xVal doubleValue], [yVal doubleValue]);
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    __block NSDictionary *result = nil;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if(strongSelf != nil)
        {
            @try {
                UIView *hit = nil;
                for(UIWindow *win in [PGStubTreeBuilder sortedWindowsFromWindows:[strongSelf applicationWindows]])
                {
                    if(win.hidden || win.alpha <= 0.01) continue;
                    CGPoint local = [win convertPoint:pt fromCoordinateSpace:[UIScreen mainScreen].coordinateSpace];
                    hit = [win hitTest:local withEvent:nil];
                    if(hit != nil) break;
                }
                if(hit != nil)
                {
                    NSString *rawType = NSStringFromClass([hit class]) ?: @"";
                    NSString *canonical = [PGStubViewExtractor canonicalTypeForView:hit];
                    CGRect r = [PGStubTreeBuilder screenRectOfView:hit];
                    result = @{
                        @"hit": @YES,
                        @"raw_type": rawType,
                        @"type": canonical,
                        @"identifier": [PGStubTreeBuilder nonullNSString:hit.accessibilityIdentifier],
                        @"label": [PGStubViewExtractor extractLabelForView:hit],
                        @"clickable": @([PGStubTreeBuilder uiViewClickable:hit]),
                        @"rect": [PGStubTreeBuilder rectDictionary:r]
                    };
                }
                else
                {
                    result = @{@"hit": @NO};
                }
            } @catch (NSException *ignored) { result = @{@"hit": @NO}; }
        }
        dispatch_semaphore_signal(gate);
    });
    if(dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC))) != 0)
    {
        reply(503, [self rpcErrorWithCode:-32000 message:@"hit_test_point timed out" requestId:requestId]);
        return;
    }
    reply(200, [self rpcResponseWithResult:result ?: @{@"hit": @NO} requestId:requestId]);
}

- (void)replyOpenURL:(NSDictionary *)params reply:(PGStubServerReplyBlock)reply requestId:(id)requestId
{
    NSString *raw = [params isKindOfClass:[NSDictionary class]] && [params[@"url"] isKindOfClass:[NSString class]] ? params[@"url"] : @"";
    NSURL *url = raw.length > 0 ? [NSURL URLWithString:raw] : nil;
    NSString *scheme = url.scheme.lowercaseString ?: @"";
    static NSSet<NSString *> *sBlockedSchemes = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sBlockedSchemes = [NSSet setWithArray:@[@"tel", @"sms", @"mailto", @"facetime", @"facetime-audio", @"itms-apps", @"itms-appss", @"prefs", @"app-settings"]]; });
    if(url == nil || scheme.length == 0 || [sBlockedSchemes containsObject:scheme])
    {
        reply(200, [self rpcErrorWithCode:-32602 message:@"unsupported or blocked url scheme" requestId:requestId]);
        return;
    }
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    __block BOOL opened = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        id app = [UIApplication sharedApplication];
        SEL openSel = NSSelectorFromString(@"openURL:options:completionHandler:");
        if(app != nil && [app respondsToSelector:openSel])
        {
            void (^done)(BOOL) = ^(BOOL success) {
                opened = success;
                dispatch_semaphore_signal(gate);
            };
            ((void (*)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)))objc_msgSend)(app, openSel, url, @{}, done);
        }
        else
        {
            dispatch_semaphore_signal(gate);
        }
    });
    if(dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC))) != 0)
    {
        reply(503, [self rpcErrorWithCode:-32000 message:@"open_url timed out" requestId:requestId]);
        return;
    }
    reply(200, [self rpcResponseWithResult:@{@"opened": @(opened), @"url": raw} requestId:requestId]);
}

- (void)replyAppState:(PGStubServerReplyBlock)reply requestId:(id)requestId
{
    double queuedAt = PGStubPerfNow();
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    __block NSDictionary *snapshot = nil;
    __block double lagMs = 0.0;
    BOOL shouldSchedule = NO;
    BOOL saturated = NO;
    void (^waiterBlock)(NSDictionary * _Nullable, double) = ^(NSDictionary *snap, double lag) {
        snapshot = snap;
        lagMs = lag;
        dispatch_semaphore_signal(gate);
    };
    NSDictionary *waiterEntry = @{@"cb": [waiterBlock copy]};
    @synchronized(self)
    {
        if(self.appStateWaiters == nil) self.appStateWaiters = [NSMutableArray array];
        if(self.appStateWaiters.count >= 16)
        {
            saturated = YES;
        }
        else
        {
            [self.appStateWaiters addObject:waiterEntry];
            if(!self.appStateScheduled)
            {
                self.appStateScheduled = YES;
                shouldSchedule = YES;
            }
        }
    }
    if(saturated)
    {
        reply(503, [self rpcErrorWithCode:-32000 message:@"too many app_state waiters" requestId:requestId]);
        return;
    }
    if(shouldSchedule)
    {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            double measuredLag = MAX(0.0, (PGStubPerfNow() - queuedAt) * 1000.0);
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if(strongSelf == nil) return;
            NSDictionary *snap = nil;
            @try { snap = [strongSelf appStateSnapshot]; }
            @catch(NSException *e) { snap = @{}; }
            NSArray<NSDictionary *> *waiters = nil;
            @synchronized(strongSelf)
            {
                waiters = [strongSelf.appStateWaiters copy];
                [strongSelf.appStateWaiters removeAllObjects];
                strongSelf.appStateScheduled = NO;
            }
            for(NSDictionary *entry in waiters)
            {
                void (^cb)(NSDictionary * _Nullable, double) = entry[@"cb"];
                if(cb != nil) cb(snap, measuredLag);
            }
        });
    }
    long timedOut = dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
    if(timedOut != 0)
    {
        NSDictionary *treeStats = nil;
        @synchronized(self)
        {
            [self.appStateWaiters removeObjectIdenticalTo:waiterEntry];
            treeStats = self.lastTreeStats ?: @{};
        }
        reply(200, [self rpcResponseWithResult:@{
            @"top_view_controller": @"",
            @"view_controller_stack": @[],
            @"active_transition": @YES,
            @"main_queue_lag_ms": @1500.0,
            @"main_queue_timed_out": @YES,
            @"last_tree_stats": treeStats
        } requestId:requestId]);
        return;
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:snapshot ?: @{}];
    result[@"main_queue_lag_ms"] = @(round(lagMs * 10.0) / 10.0);
    result[@"main_queue_timed_out"] = @NO;
    reply(200, [self rpcResponseWithResult:result requestId:requestId]);
}

- (NSDictionary *)rpcErrorWithCode:(NSInteger)code message:(NSString *)message requestId:(id)requestId
{
    return @{
        @"jsonrpc": @"2.0",
        @"id": requestId ?: @0,
        @"error": @{@"code": @(code), @"message": message}
    };
}

#pragma mark - Element tree (delegated to PGStubTreeBuilder)

- (NSArray<UIWindow *> *)applicationWindows
{
    return [PGStubTreeBuilder applicationWindows];
}

- (PGStubTreeBuilder *)activeTreeBuilder
{
    if(self.treeBuilder == nil)
    {
        self.treeBuilder = [[PGStubTreeBuilder alloc] init];
        __weak typeof(self) weakSelf = self;
        self.treeBuilder.shouldExposeViewBlock = ^BOOL(UIView *view) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            return strongSelf != nil ? [strongSelf shouldExposeView:view] : YES;
        };
    }
    return self.treeBuilder;
}

- (BOOL)shouldExposeView:(UIView *)view
{
    return [[self activeTreeBuilder] shouldExposeView:view];
}

- (NSArray *)elementTree
{
    NSDictionary<NSString *, id> *stats = nil;
    NSArray *result = [[self activeTreeBuilder] buildElementTreeFromWindows:[self applicationWindows] stats:&stats];
    if(stats != nil)
    {
        @synchronized(self)
        {
            self.lastTreeStats = stats;
        }
    }
    return result;
}

- (NSDictionary *)elementNodeForView:(UIView *)view clip:(CGRect)clip interactionAllowed:(BOOL)interactionAllowed
{
    return [[self activeTreeBuilder] elementNodeForView:view windows:[self applicationWindows] clip:clip interactionAllowed:interactionAllowed];
}

#pragma mark - HTTP

- (void)queueTreeReply:(PGStubServerReplyBlock)completionBlock requestId:(id)requestId
{
    id safeRequestId = requestId ?: @0;
    NSMutableDictionary *entry = [@{
        @"completion": [completionBlock copy],
        @"requestId": safeRequestId,
        @"answered": @NO
    } mutableCopy];
    BOOL rejected = NO;
    BOOL shouldSchedule = NO;
    @synchronized(self.treeWaiters)
    {
        if(self.treeWaiters.count >= PGStubTreeWaiterLimit)
        {
            rejected = YES;
        }
        else
        {
            [self.treeWaiters addObject:entry];
            if(!self.treeBuildScheduled)
            {
                self.treeBuildScheduled = YES;
                shouldSchedule = YES;
            }
        }
    }
    if(rejected)
    {
        NSDictionary *error = [self rpcErrorWithCode:-32000 message:@"tree queue full" requestId:safeRequestId];
        completionBlock(200, error);
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PGStubTreeMainThreadTimeout * NSEC_PER_SEC));
    dispatch_after(deadline, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if(strongSelf == nil)
        {
            return;
        }
        PGStubServerReplyBlock timedOutCompletion = nil;
        @synchronized(strongSelf.treeWaiters)
        {
            if(![entry[@"answered"] boolValue])
            {
                entry[@"answered"] = @YES;
                [strongSelf.treeWaiters removeObjectIdenticalTo:entry];
                timedOutCompletion = entry[@"completion"];
            }
        }
        if(timedOutCompletion != nil)
        {
            NSDictionary *error = [strongSelf rpcErrorWithCode:-32001 message:@"main thread timeout" requestId:safeRequestId];
            timedOutCompletion(200, error);
        }
    });
    if(shouldSchedule)
    {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf answerTreeWaiters];
        });
    }
}

- (void)answerTreeWaiters
{
    NSMutableArray<NSMutableDictionary *> *waiters = nil;
    @synchronized(self.treeWaiters)
    {
        waiters = [NSMutableArray arrayWithCapacity:self.treeWaiters.count];
        for(NSMutableDictionary *entry in self.treeWaiters)
        {
            if(![entry[@"answered"] boolValue])
            {
                [waiters addObject:entry];
            }
        }
        [self.treeWaiters removeAllObjects];
        if(waiters.count == 0)
        {
            self.treeBuildScheduled = NO;
            return;
        }
    }

    NSArray *tree = nil;
    double now = PGStubPerfNow();
    if(self.cachedTree != nil && now - self.cachedTreeAt >= 0.0 && now - self.cachedTreeAt < PGStubTreeCacheSeconds)
    {
        tree = self.cachedTree;
    }
    else
    {
        @try {
            tree = [self elementTree];
        }
        @catch(NSException *exception)
        {
            NSLog(@"peregrine stub tree failed: %@", exception.reason);
            tree = @[];
        }
        self.cachedTree = tree;
        self.cachedTreeAt = PGStubPerfNow();
    }

    NSMutableArray<PGStubServerReplyBlock> *completions = [NSMutableArray arrayWithCapacity:waiters.count];
    NSMutableArray<NSDictionary *> *payloads = [NSMutableArray arrayWithCapacity:waiters.count];
    BOOL scheduleNext = NO;
    @synchronized(self.treeWaiters)
    {
        for(NSMutableDictionary *waiter in waiters)
        {
            if(![waiter[@"answered"] boolValue])
            {
                waiter[@"answered"] = @YES;
                [completions addObject:waiter[@"completion"]];
                [payloads addObject:[self rpcResponseWithResult:tree requestId:waiter[@"requestId"]]];
            }
        }
        if(self.treeWaiters.count > 0)
        {
            scheduleNext = YES;
        }
        else
        {
            self.treeBuildScheduled = NO;
        }
    }
    if(completions.count > 0)
    {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            for(NSUInteger index = 0; index < completions.count; index++)
            {
                completions[index](200, payloads[index]);
            }
        });
    }
    if(scheduleNext)
    {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf answerTreeWaiters];
        });
    }
}

- (void)attemptStartServerOnPort:(NSInteger)port generation:(NSUInteger)generation attempt:(NSUInteger)attempt
{
    static const NSTimeInterval kRetryDelays[] = {0.15, 0.35, 0.75};
    if(self.listenGeneration != generation)
    {
        return;
    }
    NSError *err = nil;
    if([self.webServer startOnPort:port error:&err])
    {
        NSLog(@"start peregrine stub listen success on 127.0.0.1:%ld", (long)port);
        return;
    }
    if(attempt < (sizeof(kRetryDelays) / sizeof(kRetryDelays[0])))
    {
        NSTimeInterval retryDelay = kRetryDelays[attempt];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(retryDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if(strongSelf == nil) return;
            [strongSelf attemptStartServerOnPort:port generation:generation attempt:attempt + 1];
        });
    }
    else
    {
        NSLog(@"start peregrine stub listen failed on 127.0.0.1:%ld: %@", (long)port, err);
    }
}

-(void) delayListenOnPort:(NSInteger)port
{
    if(self.webServer == nil)
    {
        _webServer = [[PGStubServer alloc] init];
        _webServer.maxBodyBytes = PGStubRequestBodyLimit;
        self.handlersRegistered = NO;
    }
    if(self.webServer.isRunning)
    {
        [self.webServer stop];
    }
    __weak typeof(self) weakSelf = self;
    if(!self.handlersRegistered)
    {
        [self.webServer setRequestHandler:^(NSString * _Nonnull path, NSData * _Nonnull body, PGStubServerReplyBlock _Nonnull reply) {
            (void)path;
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if(strongSelf == nil)
            {
                reply(503, @{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32000), @"message": @"stub unavailable"}});
                return;
            }
            if(body.length > PGStubRequestBodyLimit)
            {
                reply(413, [strongSelf rpcErrorWithCode:-32600 message:@"request too large" requestId:@0]);
                return;
            }
            NSError *parseError = nil;
            id json = body.length > 0 ? [NSJSONSerialization JSONObjectWithData:body options:0 error:&parseError] : @{};
            if(parseError != nil || ![json isKindOfClass:[NSDictionary class]])
            {
                reply(200, [strongSelf rpcErrorWithCode:-32700 message:@"parse error" requestId:@0]);
                return;
            }
            NSDictionary *data = (NSDictionary *)json;
            NSString *method = [data[@"method"] isKindOfClass:[NSString class]] ? data[@"method"] : @"";
            id requestId = data[@"id"];
            if([method isEqualToString:PGStubKillProcess])
            {
                reply(200, [strongSelf rpcResponseWithResult:@YES requestId:requestId]);
                return;
            }
            if([method isEqualToString:PGStubAppInfo])
            {
                reply(200, [strongSelf rpcResponseWithResult:[strongSelf appInfo] requestId:requestId]);
                return;
            }
            if([method isEqualToString:PGStubAppPerf])
            {
                reply(200, [strongSelf rpcResponseWithResult:[[PGStubPerf shared] sample] requestId:requestId]);
                return;
            }
            if([method isEqualToString:PGStubAppState])
            {
                [strongSelf replyAppState:reply requestId:requestId];
                return;
            }
            if([method isEqualToString:PGStubHitTestPoint])
            {
                [strongSelf replyHitTestPoint:data[@"params"] reply:reply requestId:requestId];
                return;
            }
            if([method isEqualToString:PGStubOpenURL])
            {
                [strongSelf replyOpenURL:data[@"params"] reply:reply requestId:requestId];
                return;
            }
            if(![method isEqualToString:PGStubGetTree])
            {
                reply(200, [strongSelf rpcErrorWithCode:-32601 message:@"method not found" requestId:requestId]);
                return;
            }
            [strongSelf queueTreeReply:reply requestId:requestId];
        }];
        self.handlersRegistered = YES;
    }

    self.listenGeneration += 1;
    NSUInteger generation = self.listenGeneration;
    dispatch_time_t delayTime = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC));
    dispatch_after(delayTime, dispatch_get_main_queue(), ^(void){
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if(strongSelf == nil) return;
        [strongSelf attemptStartServerOnPort:port generation:generation attempt:0];
    });
}

@end
