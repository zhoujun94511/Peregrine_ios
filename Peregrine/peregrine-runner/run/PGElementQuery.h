#import <XCTest/XCTest.h>
#import "PGBehavior.h"

NS_ASSUME_NONNULL_BEGIN

// Finds the live XCTest element behind a node through the public element query.
@interface PGElementQuery : NSObject
+ (nullable PGElementNode *)nodeForOperate:(PGOperate *)operate inNodes:(NSArray<PGElementNode *> *)nodes;
+ (BOOL)requiresBindingForOperate:(PGOperate *)operate inNodes:(NSArray<PGElementNode *> *)nodes;
// Compatibility facade for verified binding; frame is zero for rejected targets.
+ (nullable XCUIElement *)elementMatchingNode:(nullable PGElementNode *)node inApplication:(XCUIApplication *)application frame:(CGRect *)frame;
@end

NS_ASSUME_NONNULL_END
