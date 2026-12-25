#import "GCDWebServer.h"
@interface GCDWebServerResponse : NSObject @end
@interface GCDWebServerDataResponse : GCDWebServerResponse
+ (instancetype)responseWithJSONObject:(id)object;
@end
