#import <Foundation/Foundation.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

@interface PGNavigationCycleVerdict : NSObject
@property (nonatomic, assign) BOOL detected;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, assign) NSUInteger period;
@property (nonatomic, assign) NSUInteger repetitions;
@property (nonatomic, copy) NSSet<NSString *> *blockedPhysicalEdges;
@property (nonatomic, copy) NSSet<NSString *> *blockedSemanticEdges;
@end

// Three-tier navigation loop guard (exact / content-semantic / coarse loop key).
// Maintains a progress-resetting 64-step transition window, detects periodic
// cycles of length 1..8 (3 consecutive repeats) and interrupted repetitions
// (4th occurrence within one progress window), and circuit-breaks all physical
// and semantic edges participating in the confirmed cycle.
@interface PGNavigationCycleGuard : NSObject
@property (nonatomic, assign, readonly) NSUInteger cycleDetections;
@property (nonatomic, assign, readonly) NSUInteger blockedEdgeCount;
@property (nonatomic, copy, readonly) NSSet<NSString *> *blockedPhysicalEdges;
@property (nonatomic, copy, readonly) NSSet<NSString *> *blockedSemanticEdges;
@property (nonatomic, copy, readonly, nullable) NSDictionary *lastCycle;

+ (NSString *)navigationLoopKeyForNodes:(nullable NSArray<PGElementNode *> *)nodes
                               activity:(nullable NSString *)activity;

+ (NSString *)semanticEdgeKeyFromLoop:(NSString *)fromLoop
                               toLoop:(NSString *)toLoop
                            actionTag:(nullable NSString *)actionTag;

- (PGNavigationCycleVerdict *)recordTransitionFromLoop:(NSString *)fromLoop
                                                toLoop:(NSString *)toLoop
                                          physicalEdge:(nullable NSString *)physicalEdge
                                          semanticEdge:(nullable NSString *)semanticEdge;

- (BOOL)isPhysicalEdgeBlocked:(nullable NSString *)physicalEdge
                 semanticEdge:(nullable NSString *)semanticEdge;

// Advances the TTL step clock on every exploration decision/outcome so blocked
// edges still expire even while cross-loop transitions are suppressed.
- (void)tickStep;
- (void)decayBlocksOnRestart;
- (void)reset;
@end

NS_ASSUME_NONNULL_END
