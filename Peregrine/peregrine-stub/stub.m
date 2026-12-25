#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "stub.h"
#import "PGStubPerf.h"
#import "PGStubServer.h"
#import "PGStubHitTest.h"
#import "PGStubViewExtractor.h"

static NSString * const PGStubKillProcess = @"kill_process";
static NSString * const PGStubGetTree = @"get_ui_tree";
static NSString * const PGStubAppInfo = @"app_info";
static NSString * const PGStubAppPerf = @"app_perf";
static NSString * const PGStubAppState = @"app_state";
static NSString * const PGStubClassKey = @"PGStubClass";
enum {
    PGStubCoverSiblingLimit = 64,
};
static const NSUInteger PGStubTreeWaiterLimit = 8;
// Strictly below PGStubClient's 4.0s HTTP timeout so the stub replies with -32001
// before the client tears down the socket.
static const NSTimeInterval PGStubTreeMainThreadTimeout = 3.5;
// Hard main-thread budget for elementTree traversal to prevent iOS watchdog (0x8badf00d).
static const NSTimeInterval PGStubTreeWalkBudget = 1.8;
// Waiters arriving within this window of the previous build share its result (bounds main-thread load).
static const double PGStubTreeCacheSeconds = 0.1;
static const NSUInteger PGStubTreeMaxNodes = 1500;
static const NSUInteger PGStubTreeMaxNodesCeiling = 3000;
static const NSUInteger PGStubRequestBodyLimit = 1024 * 1024;

// Each recursion frame holds ~4.5 KB of cover-rect scratch space and the walk runs on the 1 MB main-thread
// stack of the app under test: an unbounded depth would be an uncatchable stack-overflow crash there.
static const NSUInteger PGStubTreeMaxDepth = 64;

typedef struct {
    double deadline;
    NSUInteger visitedNodes;
    NSUInteger maxNodes;
    NSUInteger depth;
    BOOL truncated;
    BOOL depthLimited;
} PGStubTreeBudget;

static const CGFloat PGStubMaxCoordBound = 1e9;

static BOOL PGStubClipValid(CGRect clip)
{
    if(CGRectIsNull(clip) || CGRectIsInfinite(clip)) return NO;
    CGRect std = CGRectStandardize(clip);
    return isfinite(std.origin.x) && isfinite(std.origin.y) &&
           isfinite(std.size.width) && isfinite(std.size.height) &&
           fabs(std.origin.x) <= PGStubMaxCoordBound && fabs(std.origin.y) <= PGStubMaxCoordBound &&
           std.size.width > 0.0 && std.size.height > 0.0 &&
           std.size.width <= PGStubMaxCoordBound && std.size.height <= PGStubMaxCoordBound;
}

static CGRect PGStubSanitizeFrame(CGRect frame)
{
    if(CGRectIsNull(frame) || CGRectIsInfinite(frame) ||
       !isfinite(frame.origin.x) || !isfinite(frame.origin.y) ||
       !isfinite(frame.size.width) || !isfinite(frame.size.height))
    {
        return CGRectZero;
    }
    CGRect std = CGRectStandardize(frame);
    double x1 = MIN(MAX((double)std.origin.x, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    double y1 = MIN(MAX((double)std.origin.y, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    double x2 = MIN(MAX((double)std.origin.x + (double)std.size.width, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    double y2 = MIN(MAX((double)std.origin.y + (double)std.size.height, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    return CGRectMake((CGFloat)x1, (CGFloat)y1, (CGFloat)MAX(0.0, x2 - x1), (CGFloat)MAX(0.0, y2 - y1));
}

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
@property(nonatomic, copy, nullable) NSSet<NSString *> *frameExcludedClasses;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *appStateWaiters;
@property(nonatomic, assign) BOOL appStateScheduled;

@end

#if TARGET_OS_IPHONE
// Opt-in (PEREGRINE_STUB_NET_WATCH=1) read-only HTTP error/slowness observer.
// Strictly redacts query strings, headers, cookies, and bodies; keeps only a
// bounded ring buffer of <= 64 {url_path, status, error_code, duration_ms, ts}.
static NSString *const kPGStubNetWatchHandledKey = @"PGStubNetWatchHandled";

@interface PGStubNetWatch : NSURLProtocol <NSURLSessionDataDelegate>
@property (nonatomic, strong) NSURLSession *forwardSession;
@property (nonatomic, strong) NSURLSessionDataTask *dataTask;
@property (nonatomic, assign) double startedAt;
@property (nonatomic, assign) NSInteger statusCode;
// Set by stopLoading: after that the NSURLProtocolClient must not be messaged any more.
@property (atomic, assign) BOOL stopped;
+ (void)installIfEnabled;
+ (NSArray<NSDictionary *> *)recentErrors;
@end

@implementation PGStubNetWatch

+ (NSMutableArray<NSDictionary *> *)sharedRing
{
    static NSMutableArray<NSDictionary *> *ring = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ ring = [NSMutableArray arrayWithCapacity:64]; });
    return ring;
}

+ (void)recordURL:(NSURL *)url status:(NSInteger)status errorCode:(NSInteger)errorCode durationMs:(double)durationMs
{
    if(status < 400 && errorCode == 0 && durationMs < 3000.0) return;
    NSString *host = url.host ?: @"";
    if([host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"]) return;
    NSString *redacted = [NSString stringWithFormat:@"%@://%@%@",
                          url.scheme ?: @"https", host, url.path ?: @"/"];
    NSDictionary *entry = @{
        @"url_path": redacted,
        @"status": @(status),
        @"error_code": @(errorCode),
        @"duration_ms": @(round(durationMs)),
        @"ts": @(round(CFAbsoluteTimeGetCurrent()))
    };
    NSMutableArray *ring = [self sharedRing];
    @synchronized(ring)
    {
        if(ring.count >= 64) [ring removeObjectAtIndex:0];
        [ring addObject:entry];
    }
}

+ (void)installIfEnabled
{
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *flag = [[NSProcessInfo processInfo] environment][@"PEREGRINE_STUB_NET_WATCH"];
        if([flag isEqualToString:@"1"] || [[flag lowercaseString] isEqualToString:@"true"])
        {
            [NSURLProtocol registerClass:[PGStubNetWatch class]];
        }
    });
}

+ (NSArray<NSDictionary *> *)recentErrors
{
    NSMutableArray *ring = [self sharedRing];
    @synchronized(ring) { return [ring copy]; }
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)request
{
    if([NSURLProtocol propertyForKey:kPGStubNetWatchHandledKey inRequest:request] != nil) return NO;
    NSString *scheme = request.URL.scheme.lowercaseString;
    if(![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    NSString *host = request.URL.host ?: @"";
    return ![host isEqualToString:@"127.0.0.1"] && ![host isEqualToString:@"localhost"];
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }

- (void)startLoading
{
    NSMutableURLRequest *req = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kPGStubNetWatchHandledKey inRequest:req];
    self.startedAt = CFAbsoluteTimeGetCurrent();
    self.statusCode = 0;
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    self.forwardSession = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
    self.dataTask = [self.forwardSession dataTaskWithRequest:req];
    [self.dataTask resume];
}

- (void)stopLoading
{
    self.stopped = YES;
    [self.dataTask cancel];
    [self.forwardSession invalidateAndCancel];
    self.dataTask = nil;
    self.forwardSession = nil;
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    if(self.stopped)
    {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    if([response isKindOfClass:[NSHTTPURLResponse class]])
        self.statusCode = ((NSHTTPURLResponse *)response).statusCode;
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    if(self.stopped) return;
    [self.client URLProtocol:self didLoadData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    if(self.stopped) return;
    double ms = (CFAbsoluteTimeGetCurrent() - self.startedAt) * 1000.0;
    [PGStubNetWatch recordURL:self.request.URL status:self.statusCode errorCode:error ? error.code : 0 durationMs:ms];
    if(error != nil)
        [self.client URLProtocol:self didFailWithError:error];
    else
        [self.client URLProtocolDidFinishLoading:self];
    [self.forwardSession finishTasksAndInvalidate];
}

@end
#endif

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
    NSArray<NSDictionary *> *netErrors = [PGStubNetWatch recentErrors];
    if(netErrors.count > 0) state[@"net_errors"] = netErrors;
#endif
    return state;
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

#pragma mark - Element tree

- (BOOL)shouldExposeView:(UIView *)view
{
    if(view == nil) return NO;
    NSSet<NSString *> *excluded = self.frameExcludedClasses ?: [PGStubViewExtractor configuredExcludedClasses];
    if(excluded.count > 0)
    {
        NSString *name = NSStringFromClass([view class]);
        if([excluded containsObject:name]) return NO;
    }
    return YES;
}

- (NSArray *)elementTree
{
    double startedAt = PGStubPerfNow();
    NSMutableArray *result = [[NSMutableArray alloc] init];
    CGRect screen = [UIScreen mainScreen].bounds;
    NSArray<UIWindow *> *allWindows = [self applicationWindows];
    NSArray<UIWindow *> *hitTestWindows = [PGStubViewExtractor businessWindowsFromWindows:allWindows];
    NSDictionary<NSString *, id> *keyboardState = [PGStubViewExtractor keyboardStateFromWindows:allWindows screenBounds:screen];
    CGRect contentClip = screen;
    if([keyboardState[@"visible"] boolValue])
    {
        CGFloat kbTop = [keyboardState[@"top_y"] doubleValue];
        if(kbTop > 0 && kbTop < screen.origin.y + screen.size.height)
        {
            contentClip.size.height = MAX(0.0, kbTop - screen.origin.y);
        }
    }
    PGStubHitTest *hits = [[PGStubHitTest alloc] initWithWindows:hitTestWindows limit:128];
    NSUInteger maxNodes = [PGStubViewExtractor configuredMaxNodesWithDefault:PGStubTreeMaxNodes ceiling:PGStubTreeMaxNodesCeiling];
    PGStubTreeBudget budget = {
        .deadline = startedAt + PGStubTreeWalkBudget,
        .visitedNodes = 0,
        .maxNodes = maxNodes,
        .truncated = NO
    };
    self.frameExcludedClasses = [PGStubViewExtractor configuredExcludedClasses];
    @try
    {
        for(UIView *view in [self contentWindows])
        {
            if(budget.truncated)
            {
                break;
            }
            NSDictionary *node = [self elementNodeForView:view clip:contentClip interactionAllowed:YES ancestorDisabled:NO hitTest:hits legacyBlocked:NO budget:&budget];
            if(node != nil)
            {
                [result addObject:node];
            }
        }
    }
    @finally
    {
        self.frameExcludedClasses = nil;
    }
    NSDictionary *hitDiag = nil;
    if(result.count > 0)
    {
        // Keep the legacy array and elem_info schema. This belongs to the whole
        // completed build, including probes under later roots and children.
        @try
        {
            NSMutableDictionary *root = [result.firstObject mutableCopy];
            hitDiag = [hits diagnostics];
            NSMutableDictionary *diag = [hitDiag mutableCopy] ?: [NSMutableDictionary dictionary];
            diag[@"truncated"] = @(budget.truncated);
            diag[@"visited_nodes"] = @(budget.visitedNodes);
            root[@"source_diagnostics"] = diag;
            if([keyboardState[@"visible"] boolValue])
            {
                root[@"keyboard_state"] = keyboardState;
            }
            result[0] = root;
        }
        @catch(NSException *exception) { /* Optional diagnostics cannot discard the tree. */ }
    }
    double buildMs = MAX(0.0, (PGStubPerfNow() - startedAt) * 1000.0);
    NSUInteger hitKnown = [hitDiag[@"target"] unsignedIntegerValue] + [hitDiag[@"blocked"] unsignedIntegerValue];
    NSUInteger hitRequests = [hitDiag[@"requests"] unsignedIntegerValue];
    @synchronized(self)
    {
        self.lastTreeStats = @{
            @"truncated": @(budget.truncated),
            @"visited_nodes": @(budget.visitedNodes),
            @"max_nodes": @(budget.maxNodes),
            @"build_ms": @(round(buildMs * 10.0) / 10.0),
            @"hit_test_known": @(hitKnown),
            @"hit_test_requests": @(hitRequests)
        };
    }
    return result;
}

// Hidden or transparent views take their subtree with them. A view that clips to
// its bounds limits what its subtree can show, so the subtree is dropped when that
// limit is empty. rect is reported clipped to what is on screen; clickable also
// needs every ancestor to accept touches.
- (NSDictionary *)elementNodeForView:(UIView *)view clip:(CGRect)clip interactionAllowed:(BOOL)interactionAllowed
{
    PGStubHitTest *hits = [[PGStubHitTest alloc] initWithWindows:[self applicationWindows] limit:128];
    PGStubTreeBudget budget = {
        .deadline = PGStubPerfNow() + PGStubTreeWalkBudget,
        .visitedNodes = 0,
        .maxNodes = PGStubTreeMaxNodes,
        .truncated = NO
    };
    BOOL inheritedDisabled = NO;
    for(UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview)
    {
        if([self viewDisablesSubtree:ancestor])
        {
            inheritedDisabled = YES;
            break;
        }
    }
    self.frameExcludedClasses = [PGStubViewExtractor configuredExcludedClasses];
    @try
    {
        return [self elementNodeForView:view clip:clip interactionAllowed:interactionAllowed ancestorDisabled:inheritedDisabled hitTest:hits legacyBlocked:NO budget:&budget];
    }
    @finally
    {
        self.frameExcludedClasses = nil;
    }
}

- (BOOL)viewDisablesSubtree:(UIView *)view
{
    BOOL control = [view isKindOfClass:UIControl.class];
    BOOL semanticControl = (view.accessibilityTraits & (UIAccessibilityTraitButton | UIAccessibilityTraitLink)) != 0;
    return (control && !((UIControl *)view).enabled) ||
           ((control || semanticControl) && (view.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0);
}

- (NSDictionary *)elementNodeForView:(UIView *)view clip:(CGRect)clip interactionAllowed:(BOOL)interactionAllowed
                    ancestorDisabled:(BOOL)ancestorDisabled hitTest:(PGStubHitTest *)hits
                       legacyBlocked:(BOOL)legacyBlocked budget:(PGStubTreeBudget *)budget
{
    if(budget != NULL)
    {
        if(budget->truncated || budget->visitedNodes >= budget->maxNodes ||
           ((budget->visitedNodes & 0x07) == 0 && PGStubPerfNow() >= budget->deadline))
        {
            budget->truncated = YES;
            return nil;
        }
        budget->visitedNodes += 1;
    }
    if(![self shouldExposeView:view] || view.hidden || view.alpha <= 0.01)
    {
        return nil;
    }
    if(!PGStubClipValid(clip))
    {
        return nil;
    }
    CGRect safeClip = CGRectStandardize(clip);
    CGRect safeFrame = PGStubSanitizeFrame([self screenRectOfView:view]);
    CGRect shown = CGRectIntersection(safeFrame, safeClip);
    BOOL onScreen = !CGRectIsNull(shown) && shown.size.width >= 1 && shown.size.height >= 1;
    CGRect childClip = safeClip;
    if(view.clipsToBounds)
    {
        if(!onScreen)
        {
            return nil;
        }
        childClip = shown;
    }
    BOOL childInteraction = interactionAllowed && view.userInteractionEnabled;
    BOOL subtreeDisabled = ancestorDisabled || [self viewDisablesSubtree:view];
    NSMutableDictionary *info = [self propertiesForView:view frame:safeFrame shown:onScreen ? shown : CGRectZero ancestorDisabled:ancestorDisabled];
    info[@"geometry"] = @{
        @"frame": @[@(safeFrame.origin.x), @(safeFrame.origin.y), @(safeFrame.size.width), @(safeFrame.size.height)],
        @"clip": @[@(safeClip.origin.x), @(safeClip.origin.y), @(safeClip.size.width), @(safeClip.size.height)]};
    info[@"visible"] = @(onScreen);
    // Hierarchy presence cannot prove occlusion, even when hitTest is positive.
    info[@"visibility"] = @{@"version":@1,@"basis":@"uikit_hierarchy",@"state":onScreen?@"unknown":@"not_present"};
    NSDictionary *hit = nil;
    if(onScreen && childInteraction && ([info[@"clickable"] boolValue] || [info[@"interactive"] boolValue] || [info[@"scrollable"] boolValue]))
    {
        if(budget != NULL && PGStubPerfNow() >= budget->deadline)
        {
            budget->truncated = YES;
            return nil;
        }
        hit = [hits evidenceForView:view shownFrame:shown];
    }
    if(hit != nil) info[@"hit_test"] = hit;
    // Preserve the old sibling heuristic only when the public point probe is
    // unknown. A parent's blocked center cannot decide every child's center.
    // Known point denial stays separate from semantic interaction flags.
    if(!onScreen || !childInteraction || (legacyBlocked && hit == nil))
    {
        info[@"clickable"] = @NO;
        info[@"interactive"] = @NO;
    }
    NSMutableArray *children = [[NSMutableArray alloc] init];
    NSArray<UIView *> *subviews = view.subviews;
    NSUInteger subCount = subviews.count;
    // Single reverse pass collects opaque covering rects from later siblings in O(N)
    // using a stack CGRect buffer (zero ObjC allocation, portable across iOS and host tests).
    BOOL coveredFlags[PGStubCoverSiblingLimit];
    BOOL hasCoveredFlags = NO;
    if(!legacyBlocked && subCount > 1 && subCount <= PGStubCoverSiblingLimit)
    {
        memset(coveredFlags, 0, sizeof(BOOL) * subCount);
        hasCoveredFlags = YES;
        CGRect coverRects[PGStubCoverSiblingLimit * 2];
        NSUInteger coverCount = 0;
        NSUInteger coverCap = sizeof(coverRects) / sizeof(coverRects[0]);
        NSUInteger coverVisited = 0;
        for(NSInteger idx = (NSInteger)subCount - 1; idx >= 0; idx--)
        {
            if(budget != NULL && (budget->truncated || PGStubPerfNow() >= budget->deadline))
            {
                budget->truncated = YES;
                break;
            }
            UIView *sub = subviews[(NSUInteger)idx];
            if(coverCount > 0 && !sub.hidden && sub.alpha > 0.01)
            {
                CGRect target = [self screenRectOfView:sub];
                if(target.size.width >= 1 && target.size.height >= 1)
                {
                    for(NSUInteger c = 0; c < coverCount; c++)
                    {
                        if(CGRectContainsRect(coverRects[c], target))
                        {
                            coveredFlags[idx] = YES;
                            break;
                        }
                    }
                }
            }
            [self collectCoveringRectsFromView:sub depth:2 into:coverRects count:&coverCount capacity:coverCap visited:&coverVisited budget:budget];
        }
    }
    for(NSUInteger index = 0; index < subCount; index++)
    {
        if(budget != NULL && budget->truncated)
        {
            break;
        }
        UIView *subview = subviews[index];
        BOOL covered = hasCoveredFlags ? coveredFlags[index] : NO;
        if(budget != NULL && budget->depth >= PGStubTreeMaxDepth)
        {
            budget->depthLimited = YES;
            continue;
        }
        if(budget != NULL) budget->depth += 1;
        NSDictionary *child = [self elementNodeForView:subview clip:childClip interactionAllowed:childInteraction
            ancestorDisabled:subtreeDisabled hitTest:hits legacyBlocked:legacyBlocked || covered budget:budget];
        if(budget != NULL) budget->depth -= 1;
        if(child != nil)
        {
            [children addObject:child];
        }
    }
    if(budget == NULL || !budget->truncated)
    {
        NSArray<NSDictionary *> *axChildren = [PGStubViewExtractor syntheticAccessibilityChildrenForView:view
            clip:childClip
            interactionAllowed:childInteraction
            deadline:budget != NULL ? budget->deadline : (PGStubPerfNow() + PGStubTreeWalkBudget)
            visitedNodes:budget != NULL ? &budget->visitedNodes : NULL
            maxNodes:budget != NULL ? budget->maxNodes : PGStubTreeMaxNodes
            truncated:budget != NULL ? &budget->truncated : NULL];
        if(axChildren.count > 0)
        {
            [children addObjectsFromArray:axChildren];
        }
        if(budget == NULL || !budget->truncated)
        {
            NSArray<NSDictionary *> *domChildren = [PGStubViewExtractor syntheticWebViewDOMChildrenForView:view
                screenOrigin:[self screenRectOfView:view].origin
                clip:childClip
                interactionAllowed:childInteraction
                visitedNodes:budget != NULL ? &budget->visitedNodes : NULL
                maxNodes:budget != NULL ? budget->maxNodes : PGStubTreeMaxNodes
                truncated:budget != NULL ? &budget->truncated : NULL];
            if(domChildren.count > 0)
            {
                [children addObjectsFromArray:domChildren];
            }
        }
    }
    if(!onScreen && children.count == 0)
    {
        return nil;
    }
    return @{@"elem_info": info, @"children": children};
}

- (void)collectCoveringRectsFromView:(UIView *)cover depth:(NSInteger)depth into:(CGRect *)rects count:(NSUInteger *)count capacity:(NSUInteger)capacity visited:(NSUInteger *)visited budget:(PGStubTreeBudget *)budget
{
    if(*count >= capacity || *visited >= 512 || cover.hidden || cover.alpha <= 0.01 || !cover.userInteractionEnabled)
    {
        return;
    }
    *visited += 1;
    if(budget != NULL && ((*visited & 0x0F) == 0) && PGStubPerfNow() >= budget->deadline)
    {
        budget->truncated = YES;
        return;
    }
    BOOL drawn = [NSStringFromClass([cover class]) containsString:@"Dimming"];
    if(!drawn)
    {
        CGFloat red = 0, green = 0, blue = 0, alpha = 0;
        drawn = [cover.backgroundColor getRed:&red green:&green blue:&blue alpha:&alpha] && alpha > 0.01;
    }
    if(drawn)
    {
        CGRect coverRect = [self screenRectOfView:cover];
        if(coverRect.size.width >= 1 && coverRect.size.height >= 1)
        {
            rects[*count] = coverRect;
            *count += 1;
            if(*count >= capacity) return;
        }
    }
    if(depth <= 0 || cover.subviews.count > PGStubCoverSiblingLimit)
    {
        return;
    }
    for(UIView *inner in cover.subviews)
    {
        [self collectCoveringRectsFromView:inner depth:depth - 1 into:rects count:count capacity:capacity visited:visited budget:budget];
        if(*count >= capacity || *visited >= 512 || (budget != NULL && budget->truncated)) return;
    }
}

- (NSMutableDictionary *)propertiesForView:(UIView *)view frame:(CGRect)frame shown:(CGRect)shown ancestorDisabled:(BOOL)ancestorDisabled
{
    BOOL clickable = [self uiViewClickable:view];
    BOOL textEntry = [view isKindOfClass:[UITextField class]] || [view isKindOfClass:[UITextView class]];
    BOOL sensitive = [PGStubViewExtractor isSensitiveTextInput:view];
    NSString *rawType = NSStringFromClass([view class]);
    NSString *canonicalType = [PGStubViewExtractor canonicalTypeForView:view];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:@{
        @"rect":        [self rectDictionary:shown],
        @"type":        canonicalType,
        @"role":        canonicalType,
        @"raw_type":    rawType,
        @"identifier":  [self nonullNSString:[view accessibilityIdentifier]],
        @"visible":     @(!view.hidden && view.alpha > 0.01),
        @"interactive": @(clickable || textEntry),
        @"value":       [PGStubViewExtractor extractValueForView:view sensitive:sensitive],
        @"label":       [PGStubViewExtractor extractLabelForView:view],
        @"scrollable":  @([self uiViewScrollable:view]),
        @"clickable":   @(clickable)
    }];
    if(sensitive)
    {
        info[@"sensitive"] = @YES;
    }
#if TARGET_OS_IPHONE
    if([view isKindOfClass:[UIScrollView class]])
    {
        UIScrollView *sv = (UIScrollView *)view;
        if(sv.scrollEnabled)
        {
            CGFloat maxOffsetY = MAX(0.0, sv.contentSize.height - sv.bounds.size.height);
            CGFloat maxOffsetX = MAX(0.0, sv.contentSize.width - sv.bounds.size.width);
            BOOL atBottom = sv.contentSize.height <= sv.bounds.size.height + 2.0 || sv.contentOffset.y >= maxOffsetY - 4.0;
            BOOL atRight = sv.contentSize.width <= sv.bounds.size.width + 2.0 || sv.contentOffset.x >= maxOffsetX - 4.0;
            info[@"scroll_at_bottom"] = @(atBottom);
            info[@"scroll_at_right"] = @(atRight);
            info[@"scroll_decelerating"] = @(sv.decelerating);
        }
    }
#endif
    // Absence stays unknown for non-controls; accepting touches is not a proof
    // that a control is enabled. A disabled semantic control blocks its subtree.
    if([view isKindOfClass:UIControl.class]) info[@"enabled"] = @(((UIControl *)view).enabled);
    if((view.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0 || ancestorDisabled) info[@"enabled"] = @NO;
    NSString *controller = [self uiViewViewControllerStr:view];
    if(controller.length != 0)
    {
        info[@"controller"] = controller;
    }
    if([self viewIsTallSheet:view frame:frame])
    {
        info[@"sheet"] = @YES;
    }
    return info;
}

// Same height rule as the XCTest sheet check. Only the view controller's own view is marked,
// so a normal full-screen page does not look covered.
- (BOOL)viewIsTallSheet:(UIView *)view frame:(CGRect)frame
{
    UIViewController *controller = [self uiViewViewController:view];
    if(controller == nil || controller.presentingViewController == nil)
    {
        return NO;
    }
    BOOL sheet = controller.modalPresentationStyle == UIModalPresentationPageSheet || controller.modalPresentationStyle == UIModalPresentationFormSheet;
    if(@available(iOS 15.0, *))
    {
        sheet = sheet || [controller.presentationController isKindOfClass:[UISheetPresentationController class]];
    }
    if(!sheet)
    {
        return NO;
    }
    CGFloat height = [UIScreen mainScreen].bounds.size.height;
    return height > 0 && frame.size.height >= height * 0.55;
}

#pragma mark - View facts

- (NSArray<UIWindow *> *)applicationWindows
{
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for(UIScene *scene in app.connectedScenes)
        {
            if([scene isKindOfClass:[UIWindowScene class]] && scene.activationState != UISceneActivationStateUnattached)
            {
                [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
            }
        }
    } else {
        [windows addObjectsFromArray:app.windows];
    }
    return windows;
}

- (NSArray<UIWindow *> *)contentWindows
{
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for(UIWindow *window in [self sortedWindows])
    {
        if([self windowCarriesAppContent:window])
        {
            [windows addObject:window];
        }
    }
    return windows;
}

- (BOOL)windowCarriesAppContent:(UIWindow *)window
{
    if(window.hidden || window.alpha <= 0.01)
    {
        return NO;
    }
    return ![PGStubViewExtractor isSystemAuxiliaryWindow:window];
}

- (NSArray<UIWindow *> *)sortedWindows
{
    return [[self applicationWindows] sortedArrayUsingComparator:^NSComparisonResult(UIWindow *w1, UIWindow *w2) {
        if([w1 windowLevel] == [w2 windowLevel])
        {
            if([w1 isKeyWindow] && ![w2 isKeyWindow]){
                return NSOrderedAscending;
            }
            if([w2 isKeyWindow] && ![w1 isKeyWindow]){
                return NSOrderedDescending;
            }
            return NSOrderedSame;
        }
        return [w1 windowLevel] < [w2 windowLevel] ? NSOrderedDescending : NSOrderedAscending;
    }];
}

- (CGRect)screenRectOfView:(UIView *)view
{
    return [view convertRect:view.bounds toCoordinateSpace:[UIScreen mainScreen].coordinateSpace];
}

- (NSDictionary *)rectDictionary:(CGRect)rect
{
    return @{
        @"left": @(round(rect.origin.x)),
        @"top": @(round(rect.origin.y)),
        @"width": @(round(rect.size.width)),
        @"height": @(round(rect.size.height)),
    };
}

-(BOOL) uiViewScrollable:(UIView *)view
{
    if([view isKindOfClass:[UIScrollView class]])
    {
        return ((UIScrollView *)view).scrollEnabled;
    }
    return NO;
}

-(BOOL) uiViewClickable:(UIView *)view
{
    if(view.hidden || view.alpha <= 0.01)
    {
        return NO;
    }
    if([view isKindOfClass:[UIControl class]])
    {
        UIControl *control = (UIControl *)view;
        return control.enabled && control.userInteractionEnabled;
    }
    UIAccessibilityTraits traits = view.accessibilityTraits;
    if((traits & UIAccessibilityTraitButton) != 0 || (traits & UIAccessibilityTraitLink) != 0)
    {
        return YES;
    }
    if([view isKindOfClass:[UITableViewCell class]] || [view isKindOfClass:[UICollectionViewCell class]])
    {
        return view.userInteractionEnabled;
    }
    for(UIGestureRecognizer *recognizer in view.gestureRecognizers)
    {
        if([recognizer isKindOfClass:[UITapGestureRecognizer class]] && recognizer.enabled)
        {
            return YES;
        }
    }
    return NO;
}

-(NSString *) uiViewViewControllerStr:(UIView *)view
{
    id viewController = [self uiViewViewController:view];
    return viewController ? NSStringFromClass([viewController class]) : @"";
}

-(id) uiViewViewController:(UIView *)view
{
    id responder = [view nextResponder];
    if ([responder isKindOfClass:[UIViewController class]] &&
        ((UIViewController *)responder).isViewLoaded &&
        ((UIViewController *)responder).view.window) {
        return responder;
    }
    return nil;
}

-(NSString *) nonullNSString:(nullable NSString *)str
{
    return str ? str : @"";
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
