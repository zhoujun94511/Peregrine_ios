#import "PGStubClient.h"

// The runner's main thread blocks on these replies; a lower QoS reply queue is a priority inversion.
static NSURLSession *PGStubSession(void)
{
    static NSURLSession *session = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSOperationQueue *queue = [[NSOperationQueue alloc] init];
        queue.qualityOfService = NSQualityOfServiceUserInteractive;
        session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                delegate:nil
                                           delegateQueue:queue];
    });
    return session;
}

NSString * const PGStubClientErrorDomain = @"PGStubClient";
NSString * const PGStubClientRPCErrorCodeKey = @"rpcCode";
NSString * const PGStubClientRPCErrorMessageKey = @"rpcMessage";

@implementation PGStubClient

+ (nullable NSError *)parseResponseData:(nullable NSData *)data
                                   json:(NSDictionary * _Nullable * _Nullable)outJSON
{
    if(data.length < 10)
    {
        return [NSError errorWithDomain:PGStubClientErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: @"empty or short stub response"}];
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if(![json isKindOfClass:[NSDictionary class]])
    {
        return [NSError errorWithDomain:PGStubClientErrorDomain code:2 userInfo:@{NSLocalizedDescriptionKey: @"invalid json-rpc payload"}];
    }
    NSDictionary *dict = (NSDictionary *)json;
    id rpcError = dict[@"error"];
    if([rpcError isKindOfClass:[NSDictionary class]])
    {
        NSDictionary *errDict = (NSDictionary *)rpcError;
        NSInteger rpcCode = [errDict[@"code"] isKindOfClass:[NSNumber class]] ? [errDict[@"code"] integerValue] : 2;
        NSString *message = [errDict[@"message"] isKindOfClass:[NSString class]] ? errDict[@"message"] : @"json-rpc error";
        NSDictionary *userInfo = @{
            PGStubClientRPCErrorCodeKey: @(rpcCode),
            PGStubClientRPCErrorMessageKey: message,
            NSLocalizedDescriptionKey: message
        };
        return [NSError errorWithDomain:PGStubClientErrorDomain code:rpcCode userInfo:userInfo];
    }
    if(dict[@"result"] == nil)
    {
        return [NSError errorWithDomain:PGStubClientErrorDomain code:2 userInfo:@{NSLocalizedDescriptionKey: @"missing json-rpc result"}];
    }
    if(outJSON != NULL)
    {
        *outJSON = dict;
    }
    return nil;
}

- (void)postMethod:(NSString *)method
            params:(NSDictionary *)params
              port:(NSInteger)port
           timeout:(NSTimeInterval)timeout
        completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion
{
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld/", (long)port]];
    NSDictionary *body = @{
        @"jsonrpc": @"2.0",
        @"id": @0,
        @"method": method ?: @"",
        @"params": params ?: @{}
    };
    if(url == nil || ![NSJSONSerialization isValidJSONObject:body])
    {
        completion(nil, [NSError errorWithDomain:@"PGStubClient" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"invalid_request"}]);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = timeout;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    // Avoid NSURLSession keep-alive half-close (-1005) races on non-idempotent loopback POSTs.
    [request setValue:@"close" forHTTPHeaderField:@"Connection"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[PGStubSession() dataTaskWithRequest:request
                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if(error != nil)
        {
            completion(nil, error);
            return;
        }
        NSDictionary *json = nil;
        NSError *parseError = [PGStubClient parseResponseData:data json:&json];
        if(parseError != nil)
        {
            completion(nil, parseError);
            return;
        }
        completion(json, nil);
    }] resume];
}

- (void)postMethod:(NSString *)method
            params:(NSDictionary *)params
              port:(NSInteger)port
        completion:(void (^)(NSDictionary * _Nullable, NSError * _Nullable))completion
{
    [self postMethod:method params:params port:port timeout:10 completion:completion];
}

- (void)fetchTreeOnPort:(NSInteger)port
             completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion
{
    [self postMethod:@"get_ui_tree" params:@{@"root_id": @""} port:port timeout:4 completion:^(NSDictionary *response, NSError *error) {
        id result = response[@"result"];
        completion([result isKindOfClass:[NSArray class]] ? result : nil, error);
    }];
}

- (void)fetchAppInfoOnPort:(NSInteger)port completion:(void (^)(NSDictionary * _Nullable))completion
{
    [self postMethod:@"app_info" params:@{} port:port timeout:2 completion:^(NSDictionary *response, NSError *error) {
        id result = response[@"result"];
        completion([result isKindOfClass:[NSDictionary class]] ? result : nil);
    }];
}

- (void)fetchPerfOnPort:(NSInteger)port completion:(void (^)(NSDictionary * _Nullable))completion
{
    [self postMethod:@"app_perf" params:@{} port:port timeout:1 completion:^(NSDictionary *response, NSError *error) {
        id result = response[@"result"];
        completion([result isKindOfClass:[NSDictionary class]] ? result : nil);
    }];
}

- (void)fetchAppStateOnPort:(NSInteger)port completion:(void (^)(NSDictionary * _Nullable))completion
{
    [self postMethod:@"app_state" params:@{} port:port timeout:2 completion:^(NSDictionary *response, NSError *error) {
        id result = response[@"result"];
        completion([result isKindOfClass:[NSDictionary class]] ? result : nil);
    }];
}

- (void)probeOnPort:(NSInteger)port completion:(void (^)(BOOL))completion
{
    [self probeOnPort:port within:6 completion:completion];
}

- (void)probeOnPort:(NSInteger)port within:(NSTimeInterval)seconds completion:(void (^)(BOOL))completion
{
    [self probeOnPort:port deadline:[NSDate dateWithTimeIntervalSinceNow:seconds] completion:completion];
}

- (void)probeOnPort:(NSInteger)port deadline:(NSDate *)deadline completion:(void (^)(BOOL))completion
{
    [self postMethod:@"kill_process" params:@{} port:port timeout:1 completion:^(NSDictionary *response, NSError *error) {
        if(error == nil && response[@"result"] != nil)
        {
            completion(YES);
            return;
        }
        if([deadline timeIntervalSinceNow] <= 0)
        {
            completion(NO);
            return;
        }
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
            PGStubClient *strongSelf = weakSelf;
            if(strongSelf == nil)
            {
                completion(NO);
                return;
            }
            [strongSelf probeOnPort:port deadline:deadline completion:completion];
        });
    }];
}

@end
