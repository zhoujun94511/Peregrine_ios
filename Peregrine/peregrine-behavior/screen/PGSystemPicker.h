#import <Foundation/Foundation.h>
@class PGElementNode;

NS_ASSUME_NONNULL_BEGIN
// Platform-owned surface evidence. Ordinary app labels such as "Photos" or
// "Choose photo" are not ownership evidence, regardless of their language.
@interface PGSystemPicker : NSObject
// activity must be controller metadata or an already isolated canonical page,
// never an XCUI navigation label/identifier. Snapshot callers pass nil.
+ (BOOL)photosPickerInNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
// Shared ownership classification. Snapshot navigation titles are untrusted;
// typed, visible platform identifiers may establish ownership before pruning.
+ (nullable NSString *)canonicalActivityForPickerInNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
@end
NS_ASSUME_NONNULL_END
