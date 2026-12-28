#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN
// Immutable geometry from one source read, in screen points. The source frame
// identifies the control; the clip limits coordinates, not identity. Neither is
// proof of opacity, occlusion, hit testing, foreground ownership or freshness.
@interface PGElementGeometry : NSObject
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *frame;
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *clip;
+ (nullable instancetype)geometryFromFields:(id)fields;
- (NSDictionary *)fields;
- (nullable NSArray<NSNumber *> *)clippedFrame;
// Match the Stub's rounded rect; keep frame/clip unrounded for execution.
- (BOOL)matchesRect:(PGElementRect)rect;
@end
NS_ASSUME_NONNULL_END
