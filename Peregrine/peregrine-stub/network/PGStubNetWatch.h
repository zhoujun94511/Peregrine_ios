#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Opt-in (PEREGRINE_STUB_NET_WATCH=1) read-only HTTP error/slowness observer.
// Strictly redacts query strings, headers, cookies, and bodies; keeps only a
// bounded ring buffer of <= 64 {url_path, status, error_code, duration_ms, ts}.
@interface PGStubNetWatch : NSURLProtocol
@property (nonatomic, strong, nullable) NSURLSessionDataTask *dataTask;
@property (nonatomic, assign) double startedAt;
@property (nonatomic, assign) NSInteger statusCode;
@property (atomic, assign) BOOL stopped;
+ (void)installIfEnabled;
+ (void)recordURL:(NSURL *)url status:(NSInteger)status errorCode:(NSInteger)errorCode durationMs:(double)durationMs;
+ (NSArray<NSDictionary *> *)recentErrors;
+ (NSUInteger)inFlightCount;
@end

NS_ASSUME_NONNULL_END
