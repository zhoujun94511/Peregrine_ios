#import "PGElementTree.h"
NS_ASSUME_NONNULL_BEGIN
// Reject entry-local clear/visibility/cancel controls as page exits. Geometry
// comes from the current tree; no asset-name or target-app exceptions.
@interface PGFormExit : NSObject
+ (BOOL)isEntryAccessory:(PGElementNode *)candidate inNodes:(NSArray<PGElementNode *> *)nodes;
@end
NS_ASSUME_NONNULL_END
