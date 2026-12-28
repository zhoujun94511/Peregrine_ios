#import "PGModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface PGModel (Execution)
- (BOOL)shouldReplanUnattributedOperate:(PGOperate *)operate;
- (void)notePlanningExecution:(PGOperate *)operate succeeded:(BOOL)succeeded
                   attempted:(BOOL)attempted executionID:(nullable NSString *)executionID;
- (void)notePlanningExecution:(PGOperate *)operate succeeded:(BOOL)succeeded
                   attempted:(BOOL)attempted executionID:(nullable NSString *)executionID
              foregroundOwned:(BOOL)foregroundOwned;
- (void)notePlanningBackVerification:(NSString *)result executionID:(nullable NSString *)executionID;
- (void)interruptPlanning;
- (void)interruptPlanningForExternalExit;
@end

NS_ASSUME_NONNULL_END
