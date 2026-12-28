#import "PGStubNetWatch.h"

#if TARGET_OS_IPHONE

static NSString *const kPGStubNetWatchHandledKey = @"PGStubNetWatchHandled";

@interface PGStubNetWatchSessionDelegate : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, PGStubNetWatch *> *activeTasks;
+ (instancetype)shared;
- (NSURLSession *)sharedSession;
- (void)registerProtocol:(PGStubNetWatch *)proto forTask:(NSURLSessionTask *)task;
- (void)unregisterTask:(NSURLSessionTask *)task;
- (NSUInteger)inFlightCount;
@end

@implementation PGStubNetWatchSessionDelegate
{
    NSURLSession *_session;
}

+ (instancetype)shared
{
    static PGStubNetWatchSessionDelegate *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[PGStubNetWatchSessionDelegate alloc] init]; });
    return inst;
}

- (instancetype)init
{
    if((self = [super init]))
    {
        _activeTasks = [NSMutableDictionary dictionary];
        // Shared default session preserves host cookies, credentials, and HTTP/2 connection pooling.
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
    }
    return self;
}

- (NSURLSession *)sharedSession { return _session; }

- (void)registerProtocol:(PGStubNetWatch *)proto forTask:(NSURLSessionTask *)task
{
    if(proto == nil || task == nil) return;
    @synchronized(self) { _activeTasks[@(task.taskIdentifier)] = proto; }
}

- (void)unregisterTask:(NSURLSessionTask *)task
{
    if(task == nil) return;
    @synchronized(self) { [_activeTasks removeObjectForKey:@(task.taskIdentifier)]; }
}

- (PGStubNetWatch *)protocolForTask:(NSURLSessionTask *)task
{
    if(task == nil) return nil;
    @synchronized(self) { return _activeTasks[@(task.taskIdentifier)]; }
}

- (NSUInteger)inFlightCount
{
    @synchronized(self) { return _activeTasks.count; }
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    PGStubNetWatch *proto = [self protocolForTask:task];
    if(proto == nil) { completionHandler(NSURLSessionResponseCancel); return; }
    id<NSURLProtocolClient> client = nil;
    BOOL stopped = NO;
    @synchronized(proto) {
        stopped = proto.stopped;
        if(!stopped) {
            if([response isKindOfClass:[NSHTTPURLResponse class]])
                proto.statusCode = ((NSHTTPURLResponse *)response).statusCode;
            client = proto.client;
        }
    }
    if(stopped || client == nil) { completionHandler(NSURLSessionResponseCancel); return; }
    [client URLProtocol:proto didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    PGStubNetWatch *proto = [self protocolForTask:task];
    if(proto == nil) return;
    id<NSURLProtocolClient> client = nil;
    @synchronized(proto) {
        if(!proto.stopped) client = proto.client;
    }
    if(client != nil) [client URLProtocol:proto didLoadData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    PGStubNetWatch *proto = [self protocolForTask:task];
    [self unregisterTask:task];
    if(proto == nil) return;
    id<NSURLProtocolClient> client = nil;
    double startedAt = 0;
    NSInteger statusCode = 0;
    NSURL *url = nil;
    @synchronized(proto) {
        if(proto.stopped) return;
        client = proto.client;
        startedAt = proto.startedAt;
        statusCode = proto.statusCode;
        url = proto.request.URL;
        proto.dataTask = nil;
    }
    double ms = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0;
    [PGStubNetWatch recordURL:url status:statusCode errorCode:error ? error.code : 0 durationMs:ms];
    if(client != nil) {
        if(error != nil) [client URLProtocol:proto didFailWithError:error];
        else [client URLProtocolDidFinishLoading:proto];
    }
}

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

+ (NSUInteger)inFlightCount
{
    return [[PGStubNetWatchSessionDelegate shared] inFlightCount];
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
    PGStubNetWatchSessionDelegate *hub = [PGStubNetWatchSessionDelegate shared];
    NSURLSessionDataTask *task = nil;
    @synchronized(self) {
        if(self.stopped) return;
        task = [[hub sharedSession] dataTaskWithRequest:req];
        [hub registerProtocol:self forTask:task];
        self.dataTask = task;
    }
    [task resume];
}

- (void)stopLoading
{
    NSURLSessionDataTask *task = nil;
    @synchronized(self) {
        self.stopped = YES;
        task = self.dataTask;
        self.dataTask = nil;
    }
    [[PGStubNetWatchSessionDelegate shared] unregisterTask:task];
    [task cancel];
}

@end

#else

@implementation PGStubNetWatch
+ (void)installIfEnabled {}
+ (void)recordURL:(NSURL *)url status:(NSInteger)status errorCode:(NSInteger)errorCode durationMs:(double)durationMs {}
+ (NSArray<NSDictionary *> *)recentErrors { return @[]; }
+ (NSUInteger)inFlightCount { return 0; }
@end

#endif
