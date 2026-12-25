#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A run-local, bounded correlation token, never an exploration permission.
// The origin is an immutable ordinary-action snapshot owned by outcome memory.
@interface PGProtectedExcursion : NSObject
@property (nonatomic, copy, readonly, nullable) NSDictionary *origin;
@property (nonatomic, copy, readonly, nullable) NSString *scene;
// Only explicitly recognized, continuous scenes can carry an origin. Unknown,
// different scenes and the 33rd protected observation clear it, never restart it.
- (BOOL)observeScene:(nullable NSString *)scene origin:(nullable NSDictionary *)origin;
// Explicit process evidence, not a scene-name match. Caller must establish a
// known background target and continuous lifecycle; this grants no UI permission.
- (BOOL)observeExternalOrigin:(nullable NSDictionary *)origin;
- (void)clear;
@end

NS_ASSUME_NONNULL_END
