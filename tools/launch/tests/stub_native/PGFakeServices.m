#import "GCDWebServerDataRequest.h"
#import "GCDWebServerDataResponse.h"
#import "PGStubPerf.h"
#import "PGStubServer.h"

static void UnusedBoundary(void)
{ [NSException raise:@"UnexpectedHostServiceAccess" format:@"Host suite must not start HTTP or performance sampling"]; }
NSString *const GCDWebServerOption_Port = @"port";
NSString *const GCDWebServerOption_BindToLocalhost = @"localhost";
NSString *const GCDWebServerOption_AutomaticallySuspendInBackground = @"suspend";
@implementation GCDWebServerRequest @end
@implementation GCDWebServerResponse @end
@implementation GCDWebServerDataRequest @end
@implementation GCDWebServerDataResponse
+ (instancetype)responseWithJSONObject:(id)object { (void)object; UnusedBoundary(); return nil; }
@end
@implementation GCDWebServer
- (instancetype)init { UnusedBoundary(); return [super init]; }
- (BOOL)isRunning { UnusedBoundary(); return NO; }
+ (void)setLogLevel:(int)level { (void)level; UnusedBoundary(); }
- (void)stop { UnusedBoundary(); }
- (void)addHandlerForMethod:(NSString *)method path:(NSString *)path requestClass:(Class)cls asyncProcessBlock:(GCDWebServerAsyncProcessBlock)block
{ (void)method; (void)path; (void)cls; (void)block; UnusedBoundary(); }
- (BOOL)startWithOptions:(NSDictionary *)options error:(NSError **)error
{ (void)options; (void)error; UnusedBoundary(); return NO; }
@end
@implementation PGStubServer
- (instancetype)init { UnusedBoundary(); return [super init]; }
- (BOOL)isRunning { UnusedBoundary(); return NO; }
- (uint16_t)boundPort { UnusedBoundary(); return 0; }
- (void)setRequestHandler:(PGStubServerRequestHandler)handler { (void)handler; UnusedBoundary(); }
- (BOOL)startOnPort:(NSInteger)port error:(NSError **)error { (void)port; (void)error; UnusedBoundary(); return NO; }
- (void)stop { UnusedBoundary(); }
@end
@implementation PGStubPerf
+ (instancetype)shared { UnusedBoundary(); return nil; }
- (void)startWatch { UnusedBoundary(); }
- (NSDictionary *)sample { UnusedBoundary(); return nil; }
@end
