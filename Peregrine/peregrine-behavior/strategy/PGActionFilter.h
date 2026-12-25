#import "PGBehavior.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGActionFilterKind) {
    PGActionFilterAll = 0,
    PGActionFilterValid,
    PGActionFilterEnabled,
    PGActionFilterUnvisited,
    // Legacy semantic shape for scene classification, not execution permission.
    PGActionFilterSceneEvidence,
};

// Decides whether a node can be chosen, and which type is preferred.
// Enabled also rejects source-known disabled nodes; missing remains unknown.
// SceneEvidence preserves pre-enabled classification on the complete semantic tree.
// A purchase, price, or membership control is left out, so exploration does not
// subscribe, buy, start a trial, or open a VIP entry. Membership uses the
// identifier and a short label, not the control's value.
// After the share sheet has been seen once, a share control is left out. The sheet itself is not explored.
// Unvisited also requires a visit count below 1.
@interface PGActionFilter : NSObject
+ (void)noteShareSheetSeen;
+ (void)resetShareSheetState;
+ (BOOL)includeNode:(PGElementNode *)node kind:(PGActionFilterKind)kind visits:(NSInteger)visits;
+ (BOOL)includeNode:(PGElementNode *)node
               kind:(PGActionFilterKind)kind
             visits:(NSInteger)visits
             target:(nullable NSString *)target;
+ (NSInteger)priorityForNode:(PGElementNode *)node;
@end

NS_ASSUME_NONNULL_END
