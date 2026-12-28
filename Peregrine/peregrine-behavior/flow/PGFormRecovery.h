#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGFormStep) {
    PGFormStepNone = 0,
    PGFormStepFill,
    PGFormStepClose,
    PGFormStepBack,
    PGFormStepDismiss,
    PGFormStepRestart,
    PGFormStepWait,
};

// One fill and a finite exit ladder per structural form visit. No device APIs.
// Pixel/value changes do not renew the budget. Two readable observations without
// the form's anchors release the gate; execution success alone is not recovery.
@interface PGFormRecovery : NSObject
@property (nonatomic, copy, nullable) void (^eventHandler)(NSDictionary *fields);
@property (nonatomic, assign, readonly, getter=isActive) BOOL active;
@property (nonatomic, copy, readonly, nullable) NSString *endReason;
- (PGFormStep)observeNodes:(NSArray<PGElementNode *> *)nodes
                 activity:(nullable NSString *)activity
               recognized:(BOOL)recognized
                 readable:(BOOL)readable
            hasEmptyEntry:(BOOL)hasEmptyEntry
                 hasClose:(BOOL)hasClose
            allowsRestart:(BOOL)allowsRestart;
// An explicit observation ID prevents re-reading the same frame from satisfying
// both departure observations. The original API retains legacy nil-ID callers.
- (PGFormStep)observeNodes:(NSArray<PGElementNode *> *)nodes
                 activity:(nullable NSString *)activity
               recognized:(BOOL)recognized
                 readable:(BOOL)readable
            hasEmptyEntry:(BOOL)hasEmptyEntry
                 hasClose:(BOOL)hasClose
            allowsRestart:(BOOL)allowsRestart
            observationID:(nullable NSString *)observationID
   preFormContextObserved:(BOOL)preFormContextObserved;
// A covering protected scene or a skipped observation breaks exit confirmation.
- (void)suspendObservation;
// Feedback applies only to the last issued action, once. Failures consume budget.
- (void)noteActionSucceeded:(BOOL)succeeded;
@end

NS_ASSUME_NONNULL_END
