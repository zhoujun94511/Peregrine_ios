#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^PGStubServerReplyBlock)(NSInteger statusCode, NSDictionary *jsonObject);
typedef void (^PGStubServerRequestHandler)(NSString *path, NSData *body, PGStubServerReplyBlock reply);

// Zero-dependency loopback-only (127.0.0.1) HTTP/1.1 JSON server for peregrine-stub.
// Uses POSIX sockets + GCD dispatch sources; never binds non-loopback interfaces.
@interface PGStubServer : NSObject

@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly) uint16_t boundPort;
@property (atomic, assign) NSUInteger maxBodyBytes;
@property (atomic, assign) NSUInteger maxConcurrentClients;

- (void)setRequestHandler:(nullable PGStubServerRequestHandler)handler;
- (BOOL)startOnPort:(NSInteger)port error:(NSError * _Nullable * _Nullable)error;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
