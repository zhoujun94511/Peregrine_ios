#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGTargetReadinessStatus) {
    PGTargetReadinessWait,
    PGTargetReadinessReady,
    PGTargetReadinessCancelled,
};

// Point-space ordinary targets only. Each call represents a new, gate-checked
// observation; no device calls or sleeps occur here. Pixel-only guesses stay
// on the existing correction path until a semantic target is available.
@interface PGTargetReadiness : NSObject
@property (nonatomic, strong, readonly, nullable) PGOperate *pendingOperate;
@property (nonatomic, copy, nullable) void (^eventHandler)(NSDictionary *fields);
+ (BOOL)supportsOperate:(PGOperate *)operate;
// Geometry-only alternative for ordinary CLICK. A clear point is not evidence
// of foreground ownership or of the actual recipient of a touch.
+ (nullable NSArray<NSNumber *> *)interiorOffsetForTarget:(PGElementNode *)target
                                                  frame:(CGRect)frame
                                                  nodes:(NSArray<PGElementNode *> *)nodes;
// Use a separate instance per gate-admitted observation for previews. Each
// candidate gets an isolated plan; only immutable current-node eligibility is
// shared. Nil is no immediate rejection, never readiness/execution authority.
- (nullable NSString *)preparationRejectionForNode:(PGElementNode *)node
                                          nodes:(NSArray<PGElementNode *> *)nodes
                                       activity:(nullable NSString *)activity;
// Same preview, with bounded scalar diagnostics. Geometry describes the actual
// refusal branch, never the frontmost view or the recipient of a real touch.
- (nullable NSDictionary *)preparationRejectionDetailsForNode:(PGElementNode *)node
                                                       nodes:(NSArray<PGElementNode *> *)nodes
                                                    activity:(nullable NSString *)activity;
- (PGTargetReadinessStatus)prepareOperate:(PGOperate *)operate
                             sourceNodes:(NSArray<PGElementNode *> *)sourceNodes
                           observedNodes:(NSArray<PGElementNode *> *)observedNodes
                                activity:(nullable NSString *)activity
                                readable:(BOOL)readable
                                     now:(NSTimeInterval)now;
// A higher-priority scene/action cancels the unexecuted plan. It must be
// selected afresh after the dedicated gate finishes.
- (void)interrupt;
@end

NS_ASSUME_NONNULL_END
