#import "PGOperate.h"
NS_ASSUME_NONNULL_BEGIN
@interface PGActionSafety : NSObject
+ (BOOL)nodeIsDestructive:(PGElementNode *)node;
+ (BOOL)nodeIsPurchase:(PGElementNode *)node;
+ (BOOL)nodeIsMembershipEntry:(PGElementNode *)node;
// Non-nil when an ordinary (non-gate) operate would tap a purchase / price / membership control.
+ (nullable NSString *)purchaseDenialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes;
+ (BOOL)textIsExternalRisk:(NSString *)text;
+ (BOOL)nodeIsExternalRisk:(PGElementNode *)node;
+ (nullable NSString *)denialForInjectionPoint:(CGPoint)point nodes:(NSArray<PGElementNode *> *)nodes;
+ (nullable NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes foreground:(BOOL)foreground;
+ (NSNumber *)isPermanentSafetyDenialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes;
@end
NS_ASSUME_NONNULL_END
