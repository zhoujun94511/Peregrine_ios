#import <Foundation/Foundation.h>
@class PGStepScreen;
NS_ASSUME_NONNULL_BEGIN
// Salted observation comparison only; not global page identity, action authority
// or proof of rendered visibility. Never emits the source text.
// Named-control comparison preserves activity/controller and
// shares the planner's narrow value-backed badge semantics; no pixels qualify.
@interface PGRecoveryIdentity : NSObject
+ (NSDictionary *)evidenceForScreen:(PGStepScreen *)screen salt:(NSString *)salt;
@end
NS_ASSUME_NONNULL_END
