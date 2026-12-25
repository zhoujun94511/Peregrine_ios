#import <Foundation/Foundation.h>
#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN

// Immutable semantics of a confirmed ordinary transition. This is not an
// executable command: no old geometry, locator, path or gate authority survives.
@interface PGRouteAction : NSObject
@property (nonatomic, copy, readonly) NSString *act;
@property (nonatomic, copy, readonly, nullable) NSString *text;
@property (nonatomic, assign, readonly) BOOL replayable;
- (instancetype)initWithOperate:(PGOperate *)operate;
// Apply only to a freshly selected eligible target. Readiness, final binding,
// foreground and scene ownership must still be checked by the normal caller.
- (void)applyToOperate:(PGOperate *)operate;
@end

NS_ASSUME_NONNULL_END
