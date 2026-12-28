#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGEntryWallKind) {
    PGEntryWallKindNone = 0,
    PGEntryWallKindConsent,
    PGEntryWallKindUpdatePrompt,
    PGEntryWallKindAuthWall,
    PGEntryWallKindOnboarding,
    PGEntryWallKindLoadRetry,
};

typedef NS_ENUM(NSInteger, PGEntryWallAction) {
    PGEntryWallActionNone = 0,
    PGEntryWallActionClickNode,
    PGEntryWallActionBack,
};

@interface PGEntryWallDecision : NSObject
@property (nonatomic, assign) PGEntryWallKind kind;
@property (nonatomic, assign) PGEntryWallAction action;
@property (nonatomic, strong, nullable) PGElementNode *targetNode;
@property (nonatomic, copy, nullable) NSString *reason;
@end

// Pure behavior classifier for un-adapted third-party entry blockers
// (privacy consent, update dismiss, auth walls, onboarding, load-retry).
// Strictly yields to paywalls, ads, purchase/price controls, and destructive targets.
@interface PGEntryWallRules : NSObject
+ (PGEntryWallDecision *)decisionForNodes:(NSArray<PGElementNode *> *)nodes
                               screenSize:(CGSize)screenSize;
+ (NSString *)nameForKind:(PGEntryWallKind)kind;
@end

NS_ASSUME_NONNULL_END
