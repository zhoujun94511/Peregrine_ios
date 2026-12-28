#import <XCTest/XCTest.h>
@class PGOperate, PGElementNode, PGInjectionGuard, PGActionTiming, PGEventLog;

NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, PGInputReadinessResult) {
    PGInputReadinessReady,
    PGInputReadinessUnavailable,
    PGInputReadinessCancelled,
};

// Keyboard presence is not proof of editability or focus. Only a missing
// keyboard gets a bounded wait, without repeating the preceding focus tap.
@interface PGInputReadiness : NSObject
+ (nullable NSString *)denialForFocusPoint:(CGPoint)point operate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes;
- (instancetype)initWithClock:(NSTimeInterval (^)(void))clock;
// Read again after the final injection guard/phase diagnostics. No callbacks.
- (BOOL)hasExpired;
- (PGInputReadinessResult)prepareInApplication:(XCUIApplication *)application
                                     operate:(PGOperate *)operate
                                       nodes:(NSArray<PGElementNode *> *)nodes
                              resolveElement:(BOOL)resolveElement
                                   injection:(PGInjectionGuard *)injection
                                      timing:(PGActionTiming *)timing
                                         log:(PGEventLog *)log
                                 executionID:(nullable NSString *)executionID;
@end
NS_ASSUME_NONNULL_END
