#import <Foundation/Foundation.h>
#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN
@class PGOverlayDecision;
@class PGTreeIntegrity;

// One instance per run. Only the orchestrator may install a gate decision;
// command JSON cannot grant itself a protected-scene permit.
@interface PGExecutionPolicy : NSObject
@property (nonatomic, assign, readonly) BOOL allowsRestart;
@property (nonatomic, assign, readonly) BOOL protectedScene;
@property (nonatomic, copy, readonly) NSString *scene;
@property (nonatomic, strong, readonly, nullable) PGTreeIntegrity *treeIntegrity;
// Bounded XCTest quiescence wait for ordinary foreground input.
@property (nonatomic, assign) NSTimeInterval ordinaryIdleWaitLimit;
// Separate explicit quiescence wait for protected-scene coordinate exits
// (never weakens protected checks or applies to lifecycle restarts).
@property (nonatomic, assign) NSTimeInterval protectedIdleWaitLimit;
// Per-run counter for empty-operate gate holds (replaces file-static state in PGTestRun).
@property (nonatomic, assign) NSUInteger silentHoldCount;
// beginStep, permits and unreported inputs cannot erase a known bad source.
- (void)observeTreeIntegrity:(nullable PGTreeIntegrity *)integrity;
// Explicit source switch only (e.g. stub lost -> fallback capture mode).
- (void)resetTreeIntegrity;
- (instancetype)initWithAllowsRestart:(BOOL)allowsRestart;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
// Revoke the previous action, retaining protection until gates observe again.
- (void)beginStep;
- (void)holdForScene:(NSString *)scene;
- (void)observeDecision:(PGOverlayDecision *)decision scene:(NSString *)scene;
// AppWatch's covering-sheet dismissal is also an explicit dedicated decision.
- (void)authorizeCoverDismissal:(PGOperate *)operate;
- (nullable NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes foreground:(BOOL)foreground resolveElement:(BOOL)resolveElement;
- (void)finishOperate:(PGOperate *)operate;
@end
NS_ASSUME_NONNULL_END
