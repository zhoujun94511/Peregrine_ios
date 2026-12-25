#import <Foundation/Foundation.h>
#import "PGOperate.h"

NS_ASSUME_NONNULL_BEGIN
// Run-local, current-page preparation backoff. No actionID, execution authority,
// persistent learning, or protected-scene decisions live here.
@interface PGPreparationBudget : NSObject
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock;
@property (nonatomic, copy, nullable) void (^eventHandler)(NSDictionary *fields);
@property (nonatomic, readonly) BOOL hasFailures;
@property (nonatomic, readonly) BOOL exhaustionIssued;
// Returns YES when the previous ordinary source/page must not carry a plan.
- (BOOL)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity
              source:(NSString *)source readable:(BOOL)readable;
// Internal preparation policy only. The caller has admitted an ordinary fresh
// inspected point-source snapshot whose named Button will require binding.
// This only preserves a wait; it never grants readiness or input authority.
- (BOOL)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity
              source:(NSString *)source readable:(BOOL)readable allowsBoundCenter:(BOOL)allowsBoundCenter;
// An ordinary gate-admitted observation without semantic candidates. Retains
// only continuous failure accounting, never a page/target identity or plan.
- (BOOL)observeUnknownSource:(NSString *)source;
- (void)beginOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes;
- (void)cancelOperate:(PGOperate *)operate reason:(NSString *)reason;
- (BOOL)shouldAvoidNode:(PGElementNode *)node;
- (BOOL)shouldHoldFallback:(PGOperate *)operate;
// Enumerate eligible choices separately from the full observation context.
- (BOOL)shouldHoldFallback:(PGOperate *)operate candidateNodes:(NSArray<PGElementNode *> *)nodes;
- (BOOL)consumeExhaustion;
// Shares the existing single new-page grace. Geometry changes cannot renew it.
- (BOOL)consumeExhaustionWithPreparationOpportunity:(BOOL)opportunity;
- (void)noteExecutionSucceeded:(BOOL)succeeded;
// A returned escape is an attempt, not evidence that this page was left.
- (void)noteRecoveryReturned;
- (void)noteConfirmedProgress;
- (void)interrupt;
@end
NS_ASSUME_NONNULL_END
