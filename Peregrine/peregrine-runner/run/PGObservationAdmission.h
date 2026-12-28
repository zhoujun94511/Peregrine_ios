#import <Foundation/Foundation.h>
@class PGStepScreen, PGExecutionPolicy;
NS_ASSUME_NONNULL_BEGIN
@interface PGObservationAdmission : NSObject
// Call before any gate/model on each new capture; nil legacy evidence cannot
// release a known invalid frame. A new explicit valid read releases the hold.
+ (BOOL)admitScreen:(PGStepScreen *)screen policy:(PGExecutionPolicy *)policy;
@end
NS_ASSUME_NONNULL_END
