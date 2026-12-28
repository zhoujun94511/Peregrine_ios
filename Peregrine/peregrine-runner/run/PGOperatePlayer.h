#import <XCTest/XCTest.h>
#import "PGBehavior.h"
#import "PGCaseSchedule.h"
#import "PGEventLog.h"
#import "PGExecutionPolicy.h"
#import "PGExecutionReceipt.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGOperateResult) {
    PGOperateResultSuccess = 0,
    PGOperateResultTargetNotFound,
    PGOperateResultExecutionFailed,
    PGOperateResultSkipped,
};

// Performs one operate and writes its action events.
@interface PGOperatePlayer : NSObject
+ (PGOperateResult)traceOperate:(PGOperate *)operate
               nodes:(NSArray<PGElementNode *> *)nodes
               inApp:(XCUIApplication *)application
               cases:(PGCaseSchedule *)cases
                 log:(PGEventLog *)log
       timeoutMillis:(NSInteger)timeoutMillis
     resolveElement:(BOOL)resolveElement
              screen:(CGSize)screen
              policy:(PGExecutionPolicy *)policy;
+ (PGOperateResult)traceOperate:(PGOperate *)operate
               nodes:(NSArray<PGElementNode *> *)nodes
               inApp:(XCUIApplication *)application
               cases:(PGCaseSchedule *)cases
                 log:(PGEventLog *)log
       timeoutMillis:(NSInteger)timeoutMillis
     resolveElement:(BOOL)resolveElement
              screen:(CGSize)screen
              policy:(PGExecutionPolicy *)policy
             receipt:(PGExecutionReceipt * _Nullable __autoreleasing * _Nullable)receipt;
@end

NS_ASSUME_NONNULL_END
