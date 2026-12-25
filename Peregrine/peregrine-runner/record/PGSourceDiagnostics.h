#import <Foundation/Foundation.h>
@class PGElementNode;
NS_ASSUME_NONNULL_BEGIN
// Diagnostic only: never edits source nodes or authorizes an action. Probe
// requests and post-filter node observations have different denominators.
@interface PGSourceDiagnostics : NSObject
+ (NSDictionary *)observationFieldsForSource:(NSString *)source rawTree:(nullable id)tree
    nodes:(nullable NSArray<PGElementNode *> *)nodes failed:(BOOL)failed durationMillis:(double)duration;
@end
NS_ASSUME_NONNULL_END
