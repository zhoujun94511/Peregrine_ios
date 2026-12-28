#import <XCTest/XCTest.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

// One named target's public snapshot evidence. This does not prove visibility
// or whole-page ownership, and never asks XCTest for an activation point.
@interface PGTargetBinding : NSObject
@property (nonatomic, strong, readonly, nullable) XCUIElement *element;
// Fresh frame restricted by an explicit source clip, after raw uniqueness.
@property (nonatomic, assign, readonly) CGRect frame;
@property (nonatomic, copy, readonly) NSString *reason;
@property (nonatomic, assign, readonly) NSUInteger candidateCount;
// YES only when one bounded fresh-query retry still ended in a known XCTest
// snapshot transport miss. The Player may consider this fact for its separate,
// guarded source-coordinate recovery; the binding object never authorizes input.
@property (nonatomic, assign, readonly) BOOL retryableSnapshotFailure;
// A unique exact-identity target whose fresh frame moved beyond normal IoU,
// but stayed within the bounded spatial recovery window. This is evidence for
// the Player's separate guarded coordinate recovery, never input authority.
@property (nonatomic, assign, readonly) BOOL coordinateRecoveryAvailable;
@property (nonatomic, assign, readonly) CGRect coordinateRecoveryFrame;
@property (nonatomic, copy, readonly) NSString *coordinateRecoveryReason;
// JSON-safe diagnostics only; never evidence of visibility or execution authority.
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *diagnosticFields;
+ (BOOL)supportsType:(NSString *)type;
+ (BOOL)supportsNode:(nullable PGElementNode *)node;
+ (instancetype)bindNode:(nullable PGElementNode *)node inApplication:(XCUIApplication *)application;
// The caller's pure, monotonic preparation-budget check. Called around public
// synchronous queries; it cannot cancel an already entered XCTest call.
+ (instancetype)bindNode:(nullable PGElementNode *)node inApplication:(XCUIApplication *)application
           withinBudget:(BOOL (^)(void))withinBudget;
@end

NS_ASSUME_NONNULL_END
