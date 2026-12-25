// Compile/link boundary only. Invoking server operations fails the host test.
#import <Foundation/Foundation.h>
@class GCDWebServerResponse;
@interface GCDWebServerRequest : NSObject @end
typedef void (^GCDWebServerCompletionBlock)(GCDWebServerResponse *response);
typedef void (^GCDWebServerAsyncProcessBlock)(__kindof GCDWebServerRequest *request, GCDWebServerCompletionBlock completion);
@interface GCDWebServer : NSObject
@property (nonatomic, readonly) BOOL isRunning;
+ (void)setLogLevel:(int)level;
- (void)stop;
- (void)addHandlerForMethod:(NSString *)method path:(NSString *)path requestClass:(Class)cls asyncProcessBlock:(GCDWebServerAsyncProcessBlock)block;
- (BOOL)startWithOptions:(NSDictionary *)options error:(NSError **)error;
@end
FOUNDATION_EXPORT NSString *const GCDWebServerOption_Port;
FOUNDATION_EXPORT NSString *const GCDWebServerOption_BindToLocalhost;
FOUNDATION_EXPORT NSString *const GCDWebServerOption_AutomaticallySuspendInBackground;
