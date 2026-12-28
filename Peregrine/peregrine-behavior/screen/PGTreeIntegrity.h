#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Parsing integrity only: valid does not prove complete UIKit visibility,
// foreground ownership or a target's reachability. nil means not reported.
@interface PGTreeIntegrity : NSObject
@property (nonatomic, readonly) BOOL isValid;
+ (instancetype)validIntegrity;
+ (nullable instancetype)integrityFromFields:(id)fields;
- (NSDictionary *)fields;
@end
NS_ASSUME_NONNULL_END
