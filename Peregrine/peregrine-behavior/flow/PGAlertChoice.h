#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Chooses an index without querying or operating UI. A nil choice keeps the prompt protected.
// Preserve the alert gate's second/last-button preference, rejecting known destructive,
// purchase and install labels through the shared multilingual rules.
@interface PGAlertChoice : NSObject
+ (nullable NSNumber *)indexForLabels:(NSArray<NSString *> *)labels
                       dismissLabels:(NSArray<NSString *> *)dismissLabels
                         dismissOnly:(BOOL)dismissOnly;
@end

NS_ASSUME_NONNULL_END
